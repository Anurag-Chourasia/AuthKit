import SwiftUI
import AuthKit
import DesignTokensKit
import LocalizationKit
import UIComponentsKit

public typealias AuthBackendFactory = @Sendable (AppAuthConfiguration) -> any AuthBackend

/// Keep this gate at the app root so observation survives login-view dismissal.
@MainActor
public struct AppAuthGate<Content: View>: View {
    private let configuration: AppAuthConfiguration?
    private var configurationProvider: (any AuthConfigurationProviding)?
    private let backendFactory: AuthBackendFactory?
    private let ssoBroker: (any CrossAppSSOBroking)?
    @State private var dynamicConfiguration: AppAuthConfiguration?
    @State private var checkedReadiness = false
    private let brand: AuthBrand
    private let localizer: any AuthLocalizing
    private let onSignedOut: () -> Void
    private let pendingCallbackURL: Binding<URL?>
    private let pendingSSORequestURL: Binding<URL?>
    private let content: (AuthUser, SessionManager) -> Content

    public init(brand: AuthBrand,
                configuration: AppAuthConfiguration? = .fromBundle(),
                backendFactory: AuthBackendFactory? = nil,
                localizer: (any AuthLocalizing)? = nil,
                ssoBroker: (any CrossAppSSOBroking)? = nil,
                pendingCallbackURL: Binding<URL?> = .constant(nil),
                pendingSSORequestURL: Binding<URL?> = .constant(nil),
                onSignedOut: @escaping () -> Void = {},
                @ViewBuilder content: @escaping (AuthUser, SessionManager) -> Content) {
        self.configuration = configuration
        self.backendFactory = backendFactory
        self.brand = brand
        self.localizer = localizer ?? DefaultAuthLocalizer()
        self.ssoBroker = ssoBroker
        self.pendingCallbackURL = pendingCallbackURL
        self.pendingSSORequestURL = pendingSSORequestURL
        self.onSignedOut = onSignedOut
        self.content = content
    }

    public init(brand: AuthBrand,
                configurationProvider: any AuthConfigurationProviding,
                backendFactory: AuthBackendFactory? = nil,
                localizer: (any AuthLocalizing)? = nil,
                ssoBroker: (any CrossAppSSOBroking)? = nil,
                pendingCallbackURL: Binding<URL?> = .constant(nil),
                pendingSSORequestURL: Binding<URL?> = .constant(nil),
                onSignedOut: @escaping () -> Void = {},
                @ViewBuilder content: @escaping (AuthUser, SessionManager) -> Content) {
        self.init(brand: brand, configuration: nil, backendFactory: backendFactory, localizer: localizer,
                  ssoBroker: ssoBroker, pendingCallbackURL: pendingCallbackURL,
                  pendingSSORequestURL: pendingSSORequestURL, onSignedOut: onSignedOut, content: content)
        self.configurationProvider = configurationProvider
    }

    public var body: some View {
        Group {
            if configurationProvider != nil && !checkedReadiness {
                ProgressView(localizer.string("auth.status.please_wait"))
            } else { configuredBody }
        }
        .task {
            guard let configurationProvider else { return }
            let resolved = try? await configurationProvider.configuration()
            guard !Task.isCancelled else { return }
            dynamicConfiguration = resolved
            checkedReadiness = true
        }
    }

    @ViewBuilder private var configuredBody: some View {
        if let configuration = configurationProvider == nil ? configuration : dynamicConfiguration,
           let backendFactory {
            ConfiguredAuthGate(brand: brand, configuration: configuration,
                               backendFactory: backendFactory,
                               localizer: localizer,
                               ssoBroker: ssoBroker,
                               pendingCallbackURL: pendingCallbackURL,
                               pendingSSORequestURL: pendingSSORequestURL,
                               onSignedOut: onSignedOut, content: content)
        } else {
            VStack(spacing: \.sixteen) {
                Image(systemName: \.personCropCircleBadgeExclamationmark).font(.largeTitle)
                Text(localizer.string("auth.unavailable.title")).font(.headline)
                Text(localizer.string("auth.unavailable.message")).foregroundStyle(.secondary)
                #if DEBUG
                Text(localizer.string("auth.unavailable.debug_configuration"))
                    .font(.caption).multilineTextAlignment(.center)
                #endif
            }.padding()
            .environment(\.layoutDirection, localizer.isRightToLeft ? .rightToLeft : .leftToRight)
        }
    }
}

@MainActor
private struct ConfiguredAuthGate<Content: View>: View {
    let brand: AuthBrand
    let configuration: AppAuthConfiguration
    let localizer: any AuthLocalizing
    let onSignedOut: () -> Void
    let content: (AuthUser, SessionManager) -> Content
    @Binding var pendingCallbackURL: URL?
    @Binding var pendingSSORequestURL: URL?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var session: SessionManager
    @State private var activeSSORequest: SSOAuthorizationRequest?
    @State private var isAuthorizingSSO = false

    init(brand: AuthBrand, configuration: AppAuthConfiguration,
         backendFactory: AuthBackendFactory,
         localizer: any AuthLocalizing,
         ssoBroker: (any CrossAppSSOBroking)?,
         pendingCallbackURL: Binding<URL?>,
         pendingSSORequestURL: Binding<URL?>,
         onSignedOut: @escaping () -> Void, content: @escaping (AuthUser, SessionManager) -> Content) {
        self.brand = brand; self.configuration = configuration
        self.localizer = localizer
        self._pendingCallbackURL = pendingCallbackURL
        self._pendingSSORequestURL = pendingSSORequestURL
        self.onSignedOut = onSignedOut; self.content = content
        let resolvedBroker: (any CrossAppSSOBroking)?
        if let ssoBroker {
            resolvedBroker = ssoBroker
        } else if let accessGroup = configuration.ssoAccessGroup, !accessGroup.isEmpty {
            let store = KeychainCrossAppSSOStore(accessGroup: accessGroup)
            resolvedBroker = store.isAvailable ? store : nil
        } else {
            resolvedBroker = nil
        }
        let backend = backendFactory(configuration)
        let manager = SessionManager(
            authService: AuthService(backend: backend),
            storageKey: configuration.storageKey,
            appID: configuration.appID,
            ssoBroker: resolvedBroker
        )
        _session = StateObject(wrappedValue: manager)
    }
    var body: some View {
        Group {
            if session.isPasswordRecovery {
                authView
            } else {
                switch session.state {
                case .loading: ProgressView(localizer.string("auth.status.please_wait"))
                case .unauthenticated: authView
                case .authenticated(let user):
                    content(user, session).id(user.id)
                        .toolbar {
                            #if os(iOS)
                            AccountToolbarItem(session: session, placement: .topBarTrailing, localizer: localizer)
                            #else
                            AccountToolbarItem(session: session, placement: .automatic, localizer: localizer)
                            #endif
                        }
                        .sheet(isPresented: $session.isAccountPresented) {
                            AccountSheetView(
                                user: user,
                                session: session,
                                brand: brand,
                                configuration: configuration,
                                localizer: localizer,
                                onSignedOut: onSignedOut,
                                isPresented: $session.isAccountPresented
                            )
                        }
                }
            }
        }
        .environment(\.layoutDirection, localizer.isRightToLeft ? .rightToLeft : .leftToRight)
        .task {
            async let observe: Void = session.observeAuthChanges()
            async let validate: Void = session.refreshAndValidateSession()
            _ = await (observe, validate)
        }
        .task(id: pendingCallbackURL) {
            guard let url = pendingCallbackURL else { return }
            pendingCallbackURL = nil
            await routeCallbackURL(url)
        }
        .task(id: pendingSSORequestURL) {
            guard let url = pendingSSORequestURL else { return }
            pendingSSORequestURL = nil
            await handleIncomingSSORequest(url)
        }
        .onAuthValueChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                Task { await session.refreshAndValidateSession() }
            }
        }
        .onAuthValueChange(of: session.state) { state in
            if state == .unauthenticated { session.isAccountPresented = false; onSignedOut() }
        }
        .onAuthValueChange(of: session.isPasswordRecovery) { recovering in
            if recovering { session.isAccountPresented = false }
        }
        .onOpenURL { url in
            if session.parseIncomingSSORequest(url) != nil {
                Task { await handleIncomingSSORequest(url) }
            } else {
                Task { await routeCallbackURL(url) }
            }
        }
        .sheet(item: $activeSSORequest) { request in
            SSOAuthorizeSheet(
                request: request,
                sourceAppName: brand.title,
                userEmail: currentEmail ?? localizer.string(\CommonStrings.accountSignedIn),
                localizer: localizer,
                palette: brand.palette,
                isSubmitting: isAuthorizingSSO,
                onContinue: {
                    guard !isAuthorizingSSO else { return }
                    isAuthorizingSSO = true
                    Task {
                        let callback = await session.approveIncomingSSORequest(request)
                        isAuthorizingSSO = false
                        activeSSORequest = nil
                        if let callback { openURL(callback) }
                    }
                },
                onCancel: {
                    let callback = session.declineIncomingSSORequest(request)
                    activeSSORequest = nil
                    if let callback { openURL(callback) }
                }
            )
        }
        .overlay(alignment: .top) {
            if case .authenticated = session.state, let notice = session.semanticNotice {
                AuthNoticeBanner(localizer.string(notice.localizationKey)) {
                    session.clearNotice()
                }
                .padding(.horizontal, \.sixteen)
                .padding(.top, \.eight)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: session.semanticNotice)
    }
    private var currentEmail: String? {
        if case .authenticated(let user) = session.state { return user.email }
        return nil
    }
    private var authView: some View {
        AuthView(session: session, brand: brand, redirectTo: configuration.callbackURL,
                 providers: configuration.providers, localizer: localizer)
    }
    private func routeCallbackURL(_ url: URL) async {
        let isSSOCallback = url.scheme?.lowercased() == configuration.callbackURL.scheme?.lowercased()
            && url.host?.lowercased() == "sso"
            && url.path == "/callback"
        guard configuration.accepts(url) || isSSOCallback else { return }
        await session.handleCallback(url)
    }
    private func handleIncomingSSORequest(_ url: URL) async {
        guard let request = session.parseIncomingSSORequest(url) else { return }
        if session.state == .loading {
            await session.ensureValidatedForSSO()
        } else {
            await session.refreshAndValidateSession()
        }
        if case .authenticated = session.state {
            activeSSORequest = request
        } else if let unavailableURL = session.unavailableSSOCallbackURL(for: request) {
            openURL(unavailableURL)
        }
    }
}

/// Top navigation bar toolbar item for displaying and presenting the account sheet.
public struct AccountToolbarItem: ToolbarContent {
    @ObservedObject private var session: SessionManager
    private let localizer: any AuthLocalizing
    private let placement: ToolbarItemPlacement
    private let action: (() -> Void)?

    #if os(iOS)
    public init(session: SessionManager,
                placement: ToolbarItemPlacement = .topBarTrailing,
                localizer: (any AuthLocalizing)? = nil,
                action: (() -> Void)? = nil) {
        self.session = session
        self.placement = placement
        self.localizer = localizer ?? DefaultAuthLocalizer()
        self.action = action
    }
    #else
    public init(session: SessionManager,
                placement: ToolbarItemPlacement = .automatic,
                localizer: (any AuthLocalizing)? = nil,
                action: (() -> Void)? = nil) {
        self.session = session
        self.placement = placement
        self.localizer = localizer ?? DefaultAuthLocalizer()
        self.action = action
    }
    #endif

    public var body: some ToolbarContent {
        ToolbarItem(placement: placement) {
            Button {
                if let action {
                    action()
                } else {
                    session.showAccount()
                }
            } label: {
                Image(systemName: \.personCropCircle)
            }
            .accessibilityLabel(localizer.string("account.title"))
            .accessibilityIdentifier(.authAccount)
        }
    }
}

/// Standalone account button view with accessibility identifier .authAccount.
public struct AccountButton: View {
    @ObservedObject private var session: SessionManager
    private let localizer: any AuthLocalizing
    private let action: (() -> Void)?

    public init(session: SessionManager,
                localizer: (any AuthLocalizing)? = nil,
                action: (() -> Void)? = nil) {
        self.session = session
        self.localizer = localizer ?? DefaultAuthLocalizer()
        self.action = action
    }

    public var body: some View {
        Button {
            if let action {
                action()
            } else {
                session.showAccount()
            }
        } label: {
            Image(systemName: \.personCropCircle)
        }
        .accessibilityLabel(localizer.string("account.title"))
        .accessibilityIdentifier(.authAccount)
    }
}

/// Account profile and settings sheet presented upon account trigger.
public struct AccountSheetView: View {
    let user: AuthUser
    @ObservedObject var session: SessionManager
    let brand: AuthBrand
    let configuration: AppAuthConfiguration
    let localizer: any AuthLocalizing
    let onSignedOut: () -> Void
    @Binding var isPresented: Bool
    @State private var showingDeleteConfirmation = false

    public init(user: AuthUser,
                session: SessionManager,
                brand: AuthBrand,
                configuration: AppAuthConfiguration,
                localizer: (any AuthLocalizing)? = nil,
                onSignedOut: @escaping () -> Void = {},
                isPresented: Binding<Bool>) {
        self.user = user
        self.session = session
        self.brand = brand
        self.configuration = configuration
        self.localizer = localizer ?? DefaultAuthLocalizer()
        self.onSignedOut = onSignedOut
        self._isPresented = isPresented
    }

    public var body: some View {
        NavigationStack {
            Form {
                Text(user.email ?? localizer.string("account.signed_in"))
                    .accessibilityIdentifier(.authAccountEmail)
                NavigationLink(localizer.string("auth.title.reset_password")) {
                    AuthView(session: session, brand: brand, redirectTo: configuration.callbackURL,
                             initialScreen: .passwordReset, initialEmail: user.email ?? "",
                             localizer: localizer)
                        .navigationTitle(localizer.string("auth.title.reset_password"))
                }
                .accessibilityIdentifier(.authAccountResetPassword)
                .disabled(session.isLoading)
                if let errorKey = session.semanticError?.localizationKey ?? session.errorMessage {
                    Text(localizer.string(errorKey)).foregroundStyle(.red)
                }
                Button(localizer.string("auth.button.sign_out"), role: .destructive) {
                    Task {
                        await session.signOut()
                        if session.state == .unauthenticated {
                            isPresented = false
                            onSignedOut()
                        }
                    }
                }.disabled(session.isLoading)
                .accessibilityIdentifier(.authSignOut)

                Section {
                    Button(localizer.string("auth.button.delete_account"), role: .destructive) {
                        showingDeleteConfirmation = true
                    }
                    .disabled(session.isLoading)
                    .accessibilityIdentifier(.authDeleteAccount)
                } footer: {
                    Text(localizer.string("account.delete_footer_notice"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(localizer.string("account.title"))
            .toolbar { Button(localizer.string("account.done")) { isPresented = false } }
            .confirmationDialog(
                localizer.string("account.delete_confirmation_title"),
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button(localizer.string("account.delete_confirmation_action"), role: .destructive) {
                    Task {
                        await session.deleteAccount()
                        if session.state == .unauthenticated {
                            isPresented = false
                            onSignedOut()
                        }
                    }
                }
                Button(localizer.string("common.cancel"), role: .cancel) { }
            } message: {
                Text(localizer.string("account.delete_confirmation_message"))
            }
        }
        .environment(\.layoutDirection, localizer.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}
