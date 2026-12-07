import Foundation
import Combine

/// Own one instance per app session. Operations are serialized: a second user intent
/// is rejected while an authentication request is active, including browser OAuth.
@MainActor
public final class SessionManager: ObservableObject {
    public static let pendingRecoveryTTL: TimeInterval = 3600

    @Published public private(set) var state: AuthState = .loading
    @Published public private(set) var isLoading = false
    @Published public private(set) var semanticError: AuthSessionError?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var semanticNotice: AuthNotice?
    @Published public private(set) var notice: String?
    @Published public private(set) var isPasswordRecovery = false
    @Published public private(set) var pendingPasswordRecovery = false
    @Published public var isAccountPresented = false

    private let authService: AuthService
    private let pendingRecoveryStore: any PendingPasswordRecoveryStoring
    private let now: @Sendable () -> Date
    private var observation: Task<Void, Never>?
    private var activeValidationTask: Task<Void, Never>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var revision = 0
    private var callbackGeneration = 0
    private var isHandlingCallback = false
    private var callbackObservedPasswordRecovery = false

    public init(
        authService: AuthService,
        storageKey: String? = nil,
        pendingRecoveryStore: (any PendingPasswordRecoveryStoring)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.authService = authService
        self.now = now
        if let pendingRecoveryStore {
            self.pendingRecoveryStore = pendingRecoveryStore
        } else if let storageKey, !storageKey.isEmpty {
            self.pendingRecoveryStore = UserDefaultsPendingRecoveryStore(
                key: "authkit.pending_password_recovery.\(storageKey)"
            )
        } else {
            self.pendingRecoveryStore = InMemoryPendingRecoveryStore()
        }
        self.pendingPasswordRecovery = self.pendingRecoveryStore.isPending(
            now: now(),
            ttl: Self.pendingRecoveryTTL
        )
    }

    deinit { observation?.cancel() }

    public func showAccount() { isAccountPresented = true }
    public func hideAccount() { isAccountPresented = false }

    /// Call from the host's root `.task`. Cancellation tears down the SDK listener.
    public func observeAuthChanges() async {
        observation?.cancel()
        let service = authService
        let task = Task { [weak self] in
            let stream = await service.events()
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.revision += 1
                self.state = event.user.map(AuthState.authenticated) ?? .unauthenticated
                if event.isPasswordRecovery {
                    self.callbackObservedPasswordRecovery = true
                    self.isPasswordRecovery = true
                    self.semanticNotice = nil
                    self.notice = nil
                }
                if event.user == nil { self.isPasswordRecovery = false }
            }
        }
        observation = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    public func restoreSession() async {
        await perform(defaultError: .sessionExpired) {
            let started = revision
            do {
                let user = try await authService.currentUser()
                if revision == started { state = user.map(AuthState.authenticated) ?? .unauthenticated }
            } catch {
                if revision == started { state = .unauthenticated }
                throw error
            }
        }
    }

    public func refreshAndValidateSession() async {
        if let activeValidationTask {
            await activeValidationTask.value
            return
        }
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performRefreshAndValidateSession()
        }
        activeValidationTask = task
        await task.value
        activeValidationTask = nil
    }

    public func signIn(email: String, password: String) async {
        await perform(defaultError: .invalidCredentials) {
            clearPendingRecovery()
            let started = revision
            do {
                let user = try await authService.signIn(email: email, password: password)
                if revision == started { state = .authenticated(user) }
            } catch {
                if revision == started { state = .unauthenticated }
                throw error
            }
        }
    }

    public func signUp(email: String, password: String) async {
        await perform {
            clearPendingRecovery()
            let confirmationRequired = try await authService.signUp(email: email, password: password)
            if confirmationRequired {
                semanticNotice = .confirmEmail
                notice = AuthNotice.confirmEmail.localizationKey
            } else {
                let started = revision
                let user = try await authService.currentUser()
                if revision == started { state = user.map(AuthState.authenticated) ?? .unauthenticated }
            }
        }
    }

    public func signOut() async {
        await perform {
            clearPendingRecovery()
            let started = revision
            try await authService.signOut()
            if revision == started { state = .unauthenticated }
            isPasswordRecovery = false
            isAccountPresented = false
        }
    }

    public func deleteAccount() async {
        await perform(defaultError: .accountDeletionFailed) {
            clearPendingRecovery()
            let started = revision
            try await authService.deleteAccount()
            if revision == started { state = .unauthenticated }
            isPasswordRecovery = false
            isAccountPresented = false
            semanticNotice = .accountDeleted
            notice = AuthNotice.accountDeleted.localizationKey
        }
    }

    public func signIn(provider: AuthProvider, redirectTo: URL) async {
        await perform {
            clearPendingRecovery()
            let started = revision
            let user = try await authService.signIn(provider: provider, redirectTo: redirectTo)
            if revision == started { state = .authenticated(user) }
        }
    }

    public func requestPasswordReset(email: String, redirectTo: URL) async {
        await perform {
            try await authService.requestPasswordReset(email: email, redirectTo: redirectTo)
            markPendingRecovery()
            semanticNotice = .passwordResetSent
            notice = AuthNotice.passwordResetSent.localizationKey
        }
    }

    public func requestPasswordReset(email: String? = nil) async throws {
        let finalEmail = try await resolveResetEmail(email)
        try await authService.requestPasswordReset(email: finalEmail)
        markPendingRecovery()
        semanticNotice = .passwordResetSent
        notice = AuthNotice.passwordResetSent.localizationKey
    }

    public func requestPasswordReset(redirectTo: URL) async throws {
        let finalEmail = try await resolveResetEmail(nil)
        try await authService.requestPasswordReset(email: finalEmail, redirectTo: redirectTo)
        markPendingRecovery()
        semanticNotice = .passwordResetSent
        notice = AuthNotice.passwordResetSent.localizationKey
    }

    public func sendPasswordResetOTP() async throws {
        let u: AuthUser?
        if case .authenticated(let authed) = state { u = authed } else { u = try await authService.currentUser() }
        try await authService.sendPasswordResetOTP(email: u?.email, phone: u?.phone)
    }

    public func verifyCurrentPassword(_ password: String) async throws {
        try await performThrowing(defaultError: .invalidCurrentPassword) {
            try await authService.verifyCurrentPassword(password)
        }
    }

    public func changePassword(currentPassword: String, newPassword: String) async throws {
        try await performPasswordUpdate {
            try await authService.changePassword(currentPassword: currentPassword, newPassword: newPassword)
        }
    }

    public func changePassword(currentPassword: String, newPassword: String, otpCode: String) async throws {
        try await performPasswordUpdate {
            try await authService.changePassword(
                currentPassword: currentPassword,
                newPassword: newPassword,
                otpCode: otpCode
            )
        }
    }

    public func updatePasswordThrowing(_ password: String) async throws {
        try await performPasswordUpdate {
            try await authService.updatePassword(password)
        }
    }

    public func updatePassword(_ password: String) async {
        await perform {
            try await executePasswordUpdateAndGlobalSignOut {
                try await authService.updatePassword(password)
            }
        }
    }

    public func saveProfile(
        email: String? = nil,
        firstName: String?,
        lastName: String?,
        phone: String?
    ) async throws -> AuthUser {
        try await performThrowing(defaultError: .generic) {
            let updated = try await authService.updateProfile(
                email: email,
                firstName: firstName,
                lastName: lastName,
                phone: phone
            )
            state = .authenticated(updated)
            return updated
        }
    }

    public func updateProfile(email: String? = nil, firstName: String?, lastName: String?, phone: String?) async {
        await perform {
            let updated = try await authService.updateProfile(
                email: email,
                firstName: firstName,
                lastName: lastName,
                phone: phone
            )
            state = .authenticated(updated)
        }
    }

    /// Host must first match the callback against its configured URL scheme/host/path.
    /// Browser OAuth consumes its own callback; forward email confirmation/recovery here.
    public func handleCallback(_ url: URL) async {
        if let validation = activeValidationTask {
            await validation.value
        }
        await waitUntilIdle()
        isLoading = true
        semanticError = nil
        errorMessage = nil
        semanticNotice = nil
        notice = nil
        callbackGeneration += 1
        isHandlingCallback = true
        callbackObservedPasswordRecovery = false
        defer {
            isHandlingCallback = false
            finishLoading()
        }

        let params = CallbackURLParser.parseParams(from: url)
        let explicitRecovery = CallbackURLParser.isExplicitRecovery(params, url: url)
        let explicitNonRecovery = CallbackURLParser.isExplicitNonRecovery(params)
        let hasAuthMaterial = CallbackURLParser.hasCallbackAuthMaterial(params)
        let hasPendingRecovery = pendingRecoveryStore.isPending(now: now(), ttl: Self.pendingRecoveryTTL)

        do {
            let user = try await authService.handleCallback(url)
            state = .authenticated(user)
            let shouldEnterRecovery = !explicitNonRecovery && (
                explicitRecovery || callbackObservedPasswordRecovery || (hasPendingRecovery && hasAuthMaterial)
            )
            if shouldEnterRecovery {
                isPasswordRecovery = true
                semanticNotice = nil
                notice = nil
                clearPendingRecovery()
            }
        } catch is CancellationError {
        } catch {
            let mapped = Self.classify(error, defaultError: .resetLinkExpired)
            semanticError = mapped
            errorMessage = mapped.localizationKey
        }
    }

    public func clearNotice() { semanticNotice = nil; notice = nil }
    public func clearFeedback() { semanticError = nil; errorMessage = nil; semanticNotice = nil; notice = nil }

    private func perform(
        defaultError: AuthSessionError = .generic,
        _ operation: () async throws -> Void
    ) async {
        guard !isLoading else { return }
        isLoading = true
        semanticError = nil
        errorMessage = nil
        semanticNotice = nil
        notice = nil
        defer { finishLoading() }
        do {
            try await operation()
        } catch is CancellationError {
        } catch {
            let mapped = Self.classify(error, defaultError: defaultError)
            semanticError = mapped
            errorMessage = mapped.localizationKey
        }
    }

    private func performThrowing<T>(
        defaultError: AuthSessionError,
        _ operation: () async throws -> T
    ) async throws -> T {
        isLoading = true
        semanticError = nil
        errorMessage = nil
        semanticNotice = nil
        notice = nil
        defer { finishLoading() }
        do {
            return try await operation()
        } catch {
            if !(error is CancellationError) {
                let mapped = Self.classify(error, defaultError: defaultError)
                semanticError = mapped
                errorMessage = mapped.localizationKey
            }
            throw error
        }
    }

    private func performPasswordUpdate(_ operation: () async throws -> Void) async throws {
        try await performThrowing(defaultError: .generic) {
            try await executePasswordUpdateAndGlobalSignOut(operation)
        }
    }

    private func executePasswordUpdateAndGlobalSignOut(_ operation: () async throws -> Void) async throws {
        try await operation()
        do {
            try await authService.signOutGlobal()
        } catch {
            try? await authService.signOut()
        }
        isPasswordRecovery = false
        isAccountPresented = false
        state = .unauthenticated
        clearPendingRecovery()
        semanticNotice = .passwordUpdated
        notice = AuthNotice.passwordUpdated.localizationKey
    }

    private func performRefreshAndValidateSession() async {
        guard !isLoading, !isHandlingCallback else { return }
        let startedRevision = revision
        let startedCallbackGen = callbackGeneration
        do {
            let user = try await authService.validateSession()
            guard revision == startedRevision,
                  callbackGeneration == startedCallbackGen,
                  !isHandlingCallback else { return }
            if let user {
                state = .authenticated(user)
            } else {
                state = .unauthenticated
                isPasswordRecovery = false
                isAccountPresented = false
            }
        } catch is CancellationError {
        } catch let backendError as AuthBackendError where backendError == .sessionRevoked {
            guard revision == startedRevision,
                  callbackGeneration == startedCallbackGen,
                  !isHandlingCallback else { return }
            state = .unauthenticated
            isPasswordRecovery = false
            isAccountPresented = false
        } catch {
            // Preserve existing authenticated state on transient/offline failures.
        }
    }

    private func resolveResetEmail(_ email: String?) async throws -> String {
        let targetEmail: String?
        if let email, !email.isEmpty {
            targetEmail = email
        } else if case .authenticated(let authed) = state {
            targetEmail = authed.email
        } else {
            targetEmail = try await authService.currentUser()?.email
        }
        guard let finalEmail = targetEmail, !finalEmail.isEmpty else {
            throw NSError(domain: "AuthKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "No email available"])
        }
        return finalEmail
    }

    private func markPendingRecovery() {
        pendingRecoveryStore.markPending(at: now())
        pendingPasswordRecovery = true
    }

    private func clearPendingRecovery() {
        pendingRecoveryStore.clear()
        pendingPasswordRecovery = false
    }

    private func finishLoading() {
        isLoading = false
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitUntilIdle() async {
        while isLoading {
            await withCheckedContinuation { continuation in
                idleWaiters.append(continuation)
            }
        }
    }

    private static func classify(_ error: Error, defaultError: AuthSessionError) -> AuthSessionError {
        if let backendError = error as? AuthBackendError {
            switch backendError {
            case .invalidCurrentPassword:
                return .invalidCurrentPassword
            case .resetLinkInvalidOrExpired:
                return .resetLinkExpired
            case .sessionRevoked:
                return .sessionExpired
            case .missingEmail:
                return defaultError
            }
        }
        if isReachabilityURLError(error) {
            return .networkUnreachable
        }
        return defaultError
    }

    private static func isReachabilityURLError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }
}
