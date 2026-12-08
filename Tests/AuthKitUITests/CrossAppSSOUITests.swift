import SwiftUI
import XCTest
import AuthKit
import LocalizationKit
@testable import AuthKitUI

private actor SSOUISpyBackend: AuthBackend {
    var user: AuthUser?
    var snapshot: AuthSessionSnapshot?

    init(user: AuthUser? = nil) {
        self.user = user
        if let user {
            self.snapshot = AuthSessionSnapshot(
                userID: user.id,
                email: user.email,
                accessToken: "jwt-ui-access",
                refreshToken: "jwt-ui-refresh",
                sessionID: "sess-ui"
            )
        }
    }

    func signIn(email: String, password: String) async throws -> AuthUser {
        let u = AuthUser(id: UUID(), email: email)
        user = u
        return u
    }
    func signUp(email: String, password: String) async throws -> Bool { true }
    func currentUser() async throws -> AuthUser? { user }
    func validateSession() async throws -> AuthUser? { user }
    func refreshSession() async throws {}
    func events() async -> AsyncStream<AuthSessionEvent> { AsyncStream { $0.finish() } }
    func requestPasswordReset(email: String, redirectTo: URL) async throws {}
    func updatePassword(_ password: String) async throws {}
    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        AuthUser(id: UUID(), email: nil, provider: provider.rawValue)
    }
    func handleCallback(_ url: URL) async throws -> AuthUser {
        user ?? AuthUser(id: UUID(), email: "cb@example.com")
    }
    func signInWithSSOTicket(_ ticket: SSOHandoffTicket) async throws -> AuthUser {
        let u = AuthUser(id: ticket.userID, email: ticket.email, provider: "google")
        user = u
        return u
    }
    func currentSessionSnapshot() async throws -> AuthSessionSnapshot? { snapshot }
    func signOut() async throws { user = nil; snapshot = nil }
    func deleteAccount() async throws { user = nil; snapshot = nil }
}

@MainActor
final class CrossAppSSOUITests: XCTestCase {
    func testAuthSSOButtonsSectionAndSSOAuthorizeSheetLocalizations() {
        let localizer = DefaultAuthLocalizer()
        var selected: EcosystemAppID?
        let section = AuthSSOButtonsSection(
            apps: EcosystemAppID.allCases,
            isLoading: false,
            palette: AuthBrand.showBook.palette,
            localizer: localizer
        ) { selected = $0 }
        XCTAssertNotNil(section.body)
        XCTAssertEqual(section.buttonTitle(for: .myTV), "Continue with MyTV")
        XCTAssertEqual(section.buttonTitle(for: .showBook), "Continue with ShowBook")
        XCTAssertEqual(section.buttonTitle(for: .motivationDaily), "Continue with Motivation Daily")
        section.onSelect(.myTV)
        XCTAssertEqual(selected, .myTV)

        let req = SSOAuthorizationRequest(
            caller: .showBook,
            callbackURL: URL(string: "showbook-auth://sso/callback") ?? URL(fileURLWithPath: "/"),
            nonce: "n1",
            state: "s1"
        )
        var continued = false
        var cancelled = false
        let sheet = SSOAuthorizeSheet(
            request: req,
            sourceAppName: AuthBrand.myTV.title,
            userEmail: "reader@example.com",
            localizer: localizer,
            palette: AuthBrand.myTV.palette,
            isSubmitting: false,
            onContinue: { continued = true },
            onCancel: { cancelled = true }
        )
        XCTAssertNotNil(sheet.body)
        XCTAssertEqual(sheet.titleText, "Sign in to ShowBook?")
        XCTAssertTrue(sheet.messageText.contains("ShowBook"))
        XCTAssertTrue(sheet.messageText.contains("MyTV"))
        XCTAssertTrue(sheet.messageText.contains("reader@example.com"))
        sheet.onContinue()
        sheet.onCancel()
        XCTAssertTrue(continued)
        XCTAssertTrue(cancelled)
    }

    func testAuthViewAndAppAuthGateSSOConfigurationAndColdLaunchValidation() async throws {
        let broker = InMemoryCrossAppSSOStore()
        let user = AuthUser(id: UUID(), email: "sso-ui@example.com", provider: "google")
        try broker.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: user.id, ssoSessionID: "s1"))

        let showBookSession = SessionManager(
            authService: AuthService(backend: SSOUISpyBackend()),
            appID: .showBook,
            ssoBroker: broker
        )
        let authView = AuthView(
            session: showBookSession,
            brand: .showBook,
            redirectTo: EcosystemAppID.showBook.callbackURL,
            providers: [.google],
            canOpenURL: { $0.scheme == "mytv" },
            customOpenURL: { _ in true }
        )
        XCTAssertNotNil(authView.body)
        XCTAssertNotNil(authView.formContent)

        let config = AppAuthConfiguration(
            projectURL: URL(string: "https://example.supabase.co")!,
            publishableKey: "fixture",
            callbackURL: URL(string: "mytv-auth://auth/callback")!,
            storageKey: "com.anurag.myTV.supabase.session",
            appID: .myTV,
            ssoAccessGroup: "M4HZKMDG75.com.anurag.ecosystem.sso"
        )
        var pendingCallback: URL?
        var pendingSSO: URL? = URL(
            string: "mytv://sso/authorize?caller=showbook&callback=showbook-auth://sso/callback&nonce=n&state=s"
        )
        let gate = AppAuthGate(
            brand: .myTV,
            configuration: config,
            backendFactory: { _ in SSOUISpyBackend(user: user) },
            ssoBroker: broker,
            pendingCallbackURL: Binding(get: { pendingCallback }, set: { pendingCallback = $0 }),
            pendingSSORequestURL: Binding(get: { pendingSSO }, set: { pendingSSO = $0 })
        ) { authed, _ in
            Text(authed.id.uuidString)
        }
        XCTAssertNotNil(gate.body)

        // Default gate without explicit ssoBroker degrades gracefully when entitlements are absent (-34018)
        let gateDefaultBroker = AppAuthGate(
            brand: .myTV,
            configuration: config,
            backendFactory: { _ in SSOUISpyBackend(user: user) }
        ) { authed, _ in
            Text(authed.id.uuidString)
        }
        XCTAssertNotNil(gateDefaultBroker.body)

        // Ensure cold-launch SessionManager transitions out of .loading via ensureValidatedForSSO()
        let coldSession = SessionManager(
            authService: AuthService(backend: SSOUISpyBackend(user: user)),
            appID: .myTV,
            ssoBroker: broker
        )
        XCTAssertEqual(coldSession.state, .loading)
        await coldSession.ensureValidatedForSSO()
        XCTAssertEqual(coldSession.state, .authenticated(user))
    }

    func testFromBundleResolvesEcosystemAppIDAndSSOAccessGroup() throws {
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SSOMockApp_\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundleURL) }

        let plistData = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>com.anurag.myTV</string>
            <key>SUPABASE_URL</key>
            <string>https://example.supabase.co</string>
            <key>SUPABASE_PUBLISHABLE_KEY</key>
            <string>mock-pub-key</string>
            <key>AUTH_CALLBACK_URL</key>
            <string>mytv-auth://auth/callback</string>
            <key>AUTH_SSO_ACCESS_GROUP</key>
            <string>M4HZKMDG75.com.anurag.ecosystem.sso</string>
        </dict>
        </plist>
        """.utf8)
        try plistData.write(to: bundleURL.appendingPathComponent("Info.plist"))

        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let resolved = try XCTUnwrap(AppAuthConfiguration.fromBundle(bundle))
        XCTAssertEqual(resolved.appID, .myTV)
        XCTAssertEqual(resolved.ssoAccessGroup, "M4HZKMDG75.com.anurag.ecosystem.sso")
    }
}
