import Foundation
import XCTest
import Supabase
@testable import AuthKit
@testable import AuthKitSupabase

private actor FlowSpyBackend: AuthBackend {
    var user: AuthUser?
    var validatedUser: AuthUser?
    var validateError: (any Error)?
    var verifyError: (any Error)?
    var updatePasswordError: (any Error)?
    var saveProfileError: (any Error)?
    var callbackError: (any Error)?
    var signOutGlobalError: (any Error)?
    var signOutOthersError: (any Error)?
    var signOutGlobalCalls = 0
    var signOutOthersCalls = 0
    var signOutLocalCalls = 0
    var verifyCalls = 0
    var resetWithRedirectCalls: [(String, URL)] = []
    var activeSignInDelay = false
    var signInContinuation: CheckedContinuation<AuthUser, any Error>?
    let eventStream: AsyncStream<AuthSessionEvent>
    let eventContinuation: AsyncStream<AuthSessionEvent>.Continuation

    init(user: AuthUser? = nil) {
        self.user = user
        self.validatedUser = user
        let pair = AsyncStream<AuthSessionEvent>.makeStream()
        eventStream = pair.stream
        eventContinuation = pair.continuation
    }

    func setValidatedUser(_ u: AuthUser?) { validatedUser = u }
    func setValidateError(_ e: (any Error)?) { validateError = e }
    func setVerifyError(_ e: (any Error)?) { verifyError = e }
    func setUpdatePasswordError(_ e: (any Error)?) { updatePasswordError = e }
    func setSaveProfileError(_ e: (any Error)?) { saveProfileError = e }
    func setCallbackError(_ e: (any Error)?) { callbackError = e }
    func setSignOutGlobalError(_ e: (any Error)?) { signOutGlobalError = e }
    func setSignOutOthersError(_ e: (any Error)?) { signOutOthersError = e }
    func setActiveSignInDelay(_ value: Bool) { activeSignInDelay = value }
    func emit(_ event: AuthSessionEvent) { eventContinuation.yield(event) }

    func signIn(email: String, password: String) async throws -> AuthUser {
        if activeSignInDelay {
            return try await withCheckedThrowingContinuation { signInContinuation = $0 }
        }
        let u = AuthUser(id: UUID(), email: email)
        user = u
        validatedUser = u
        return u
    }

    func finishSignIn(_ u: AuthUser) {
        user = u
        validatedUser = u
        signInContinuation?.resume(returning: u)
        signInContinuation = nil
    }

    func signUp(email: String, password: String) async throws -> Bool { true }
    func currentUser() async throws -> AuthUser? { user }
    func validateSession() async throws -> AuthUser? {
        if let validateError { throw validateError }
        return validatedUser
    }
    func refreshSession() async throws {}
    func events() async -> AsyncStream<AuthSessionEvent> { eventStream }
    func requestPasswordReset(email: String, redirectTo: URL) async throws {
        resetWithRedirectCalls.append((email, redirectTo))
    }
    func verifyCurrentPassword(_ password: String) async throws {
        verifyCalls += 1
        if let verifyError { throw verifyError }
    }
    func updatePassword(_ password: String) async throws {
        if let updatePasswordError { throw updatePasswordError }
    }
    func updateProfile(
        email: String?,
        firstName: String?,
        lastName: String?,
        phone: String?
    ) async throws -> AuthUser {
        if let saveProfileError { throw saveProfileError }
        let updated = AuthUser(
            id: user?.id ?? UUID(),
            email: email ?? user?.email,
            firstName: firstName?.isEmpty == true ? nil : firstName,
            lastName: lastName?.isEmpty == true ? nil : lastName,
            phone: phone?.isEmpty == true ? nil : phone
        )
        user = updated
        validatedUser = updated
        return updated
    }
    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        AuthUser(id: UUID(), email: nil, provider: provider.rawValue)
    }
    func handleCallback(_ url: URL) async throws -> AuthUser {
        if let callbackError { throw callbackError }
        let signed = user ?? AuthUser(id: UUID(), email: "recovered@example.com")
        user = signed
        validatedUser = signed
        eventContinuation.yield(AuthSessionEvent(user: signed, isPasswordRecovery: false))
        return signed
    }
    func signOut() async throws {
        signOutLocalCalls += 1
        user = nil
    }
    func signOutGlobal() async throws {
        signOutGlobalCalls += 1
        if let signOutGlobalError { throw signOutGlobalError }
        user = nil
    }
    func signOutOthers() async throws {
        signOutOthersCalls += 1
        if let signOutOthersError { throw signOutOthersError }
    }
    func deleteAccount() async throws { user = nil }
}

@MainActor
final class AuthKitLifecycleFlowTests: XCTestCase {
    private let testURL = URL(string: "https://mock.supabase.co") ?? URL(fileURLWithPath: "/")
    private let testKey = "mock_publishable_key"
    private let callbackURL = URL(string: "mock://auth/callback") ?? URL(fileURLWithPath: "/")

    override func tearDown() {
        MockSupabaseURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testSaveProfileUpdatesStateAndRethrowsOnFailure() async throws {
        let initial = AuthUser(id: UUID(), email: "u@example.com", firstName: "Old", lastName: "Name")
        let backend = FlowSpyBackend(user: initial)
        let sut = SessionManager(authService: AuthService(backend: backend))
        await sut.restoreSession()

        let saved = try await sut.saveProfile(email: nil, firstName: "New", lastName: "Person", phone: "+15550100")
        XCTAssertEqual(saved.firstName, "New")
        XCTAssertEqual(saved.lastName, "Person")
        XCTAssertEqual(saved.phone, "+15550100")
        XCTAssertEqual(sut.state, .authenticated(saved))

        await backend.setSaveProfileError(URLError(.notConnectedToInternet))
        do {
            _ = try await sut.saveProfile(firstName: "X", lastName: "Y", phone: nil)
            XCTFail("Expected saveProfile error")
        } catch {
            XCTAssertEqual(sut.semanticError, .networkUnreachable)
        }
    }

    func testRefreshAndValidateSessionSyncsMetadataRevokesAndPreservesOffline() async throws {
        let initial = AuthUser(id: UUID(), email: "sync@example.com", firstName: "Alpha", lastName: "One")
        let backend = FlowSpyBackend(user: initial)
        let sut = SessionManager(authService: AuthService(backend: backend))
        await sut.restoreSession()

        let updated = AuthUser(id: initial.id, email: initial.email, firstName: "Beta", lastName: "Two", phone: "+1999")
        await backend.setValidatedUser(updated)
        await sut.refreshAndValidateSession()
        XCTAssertEqual(sut.state, .authenticated(updated))

        await backend.setValidateError(URLError(.notConnectedToInternet))
        await sut.refreshAndValidateSession()
        XCTAssertEqual(sut.state, .authenticated(updated))

        await backend.setValidateError(AuthBackendError.sessionRevoked)
        sut.showAccount()
        await sut.refreshAndValidateSession()
        XCTAssertEqual(sut.state, .unauthenticated)
        XCTAssertFalse(sut.isAccountPresented)

        await sut.signIn(email: "sync@example.com", password: "secret")
        await backend.setValidateError(nil)
        await backend.setValidatedUser(nil)
        await sut.refreshAndValidateSession()
        XCTAssertEqual(sut.state, .unauthenticated)
    }

    func testPendingRecoveryTTLPersistenceAndRevisionRaceInHandleCallback() async throws {
        let suiteKey = "test.recovery.\(UUID().uuidString)"
        let store = UserDefaultsPendingRecoveryStore(key: suiteKey)
        defer { store.clear() }

        let baseDate = Date(timeIntervalSince1970: 1_000_000)
        let backend = FlowSpyBackend()
        let sut = SessionManager(
            authService: AuthService(backend: backend),
            pendingRecoveryStore: store,
            now: { baseDate }
        )
        let observeTask = Task { await sut.observeAuthChanges() }
        defer { observeTask.cancel() }

        await sut.requestPasswordReset(email: "reset@example.com", redirectTo: callbackURL)
        XCTAssertTrue(sut.pendingPasswordRecovery)

        // Simulate cold relaunch reading from UserDefaults store within 1-hour TTL
        let relaunched = SessionManager(
            authService: AuthService(backend: backend),
            pendingRecoveryStore: store,
            now: { baseDate.addingTimeInterval(120) }
        )
        XCTAssertTrue(relaunched.pendingPasswordRecovery)
        let relaunchObserve = Task { await relaunched.observeAuthChanges() }
        defer { relaunchObserve.cancel() }

        // Explicit non-recovery callback must not enter recovery mode even with pending recovery
        let signupURL = try XCTUnwrap(URL(string: "mock://auth/callback?code=abc&type=signup"))
        await relaunched.handleCallback(signupURL)
        XCTAssertFalse(relaunched.isPasswordRecovery)

        // PKCE recovery redirect (without type=recovery) enters recovery despite .signedIn incrementing revision
        let pkceRecoveryURL = try XCTUnwrap(URL(string: "mock://auth/callback?code=pkce-code"))
        await relaunched.handleCallback(pkceRecoveryURL)
        XCTAssertTrue(relaunched.isPasswordRecovery)
        XCTAssertFalse(relaunched.pendingPasswordRecovery)

        // TTL expiry after 3600s
        store.markPending(at: baseDate)
        let expiredDate = baseDate.addingTimeInterval(3601)
        XCTAssertFalse(store.isPending(now: expiredDate, ttl: SessionManager.pendingRecoveryTTL))
    }

    func testSerializedHandleCallbackBehindInFlightOperationAndErrorMapping() async throws {
        let backend = FlowSpyBackend()
        await backend.setActiveSignInDelay(true)
        let sut = SessionManager(authService: AuthService(backend: backend))

        let loginTask = Task { await sut.signIn(email: "user@example.com", password: "pwd") }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(sut.isLoading)

        let recoveryURL = try XCTUnwrap(URL(string: "mock://auth/callback?code=queued&type=recovery"))
        let callbackTask = Task { await sut.handleCallback(recoveryURL) }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(sut.isPasswordRecovery)

        await backend.finishSignIn(AuthUser(id: UUID(), email: "user@example.com"))
        _ = await (loginTask.value, callbackTask.value)
        XCTAssertTrue(sut.isPasswordRecovery)

        await backend.setCallbackError(AuthBackendError.resetLinkInvalidOrExpired(message: "expired"))
        await sut.handleCallback(recoveryURL)
        XCTAssertEqual(sut.semanticError, .resetLinkExpired)
        XCTAssertEqual(sut.errorMessage, AuthSessionError.resetLinkExpired.localizationKey)
    }

    func testPasswordUpdatesTriggerScopedOthersAndGlobalSignOut() async throws {
        let initial = AuthUser(id: UUID(), email: "a@example.com")
        let backend = FlowSpyBackend(user: initial)
        let sut = SessionManager(authService: AuthService(backend: backend))
        await sut.restoreSession()
        sut.showAccount()

        // In-app password change invokes signOutOthers and keeps current app authenticated
        try await sut.updatePasswordThrowing("NewStrongPass123!")
        var othersCalls = await backend.signOutOthersCalls
        var globalCalls = await backend.signOutGlobalCalls
        XCTAssertEqual(othersCalls, 1)
        XCTAssertEqual(globalCalls, 0)
        XCTAssertEqual(sut.state, .authenticated(initial))
        XCTAssertTrue(sut.isAccountPresented)
        XCTAssertFalse(sut.isPasswordRecovery)
        XCTAssertEqual(sut.semanticNotice, .passwordUpdated)

        // Transient signOutOthers error still preserves active session
        await backend.setSignOutOthersError(URLError(.timedOut))
        try await sut.changePassword(currentPassword: "NewStrongPass123!", newPassword: "AnotherPass456!")
        othersCalls = await backend.signOutOthersCalls
        XCTAssertEqual(othersCalls, 2)
        XCTAssertEqual(sut.state, .authenticated(initial))
        XCTAssertEqual(sut.semanticNotice, .passwordUpdated)

        // Session revoked during signOutOthers signs out locally and rethrows
        await backend.setSignOutOthersError(AuthBackendError.sessionRevoked)
        do {
            try await sut.updatePasswordThrowing("RevokedPass789!")
            XCTFail("Expected sessionRevoked to rethrow")
        } catch AuthBackendError.sessionRevoked {
            XCTAssertEqual(sut.state, .unauthenticated)
        }
        await backend.setSignOutOthersError(nil)

        // Recovery password update invokes signOutGlobal (with local signOut fallback)
        await sut.signIn(email: "a@example.com", password: "AnotherPass456!")
        await backend.setSignOutGlobalError(URLError(.timedOut))
        await sut.updatePassword("GlobalPass123!")
        globalCalls = await backend.signOutGlobalCalls
        let localCalls = await backend.signOutLocalCalls
        XCTAssertEqual(globalCalls, 1)
        XCTAssertEqual(localCalls, 2)
        XCTAssertEqual(sut.state, .unauthenticated)
        XCTAssertEqual(sut.semanticNotice, .passwordUpdated)

        await backend.setUpdatePasswordError(AuthBackendError.sessionRevoked)
        do {
            try await sut.updatePasswordThrowing("FailPass789!")
            XCTFail("Expected updatePasswordThrowing to rethrow")
        } catch {
            XCTAssertEqual(sut.semanticError, .sessionExpired)
        }
    }

    func testVerifyCurrentPasswordMapsInvalidAndNetworkErrors() async throws {
        let backend = FlowSpyBackend()
        let sut = SessionManager(authService: AuthService(backend: backend))

        await backend.setVerifyError(AuthBackendError.invalidCurrentPassword)
        do {
            try await sut.verifyCurrentPassword("wrong")
            XCTFail("Expected invalidCurrentPassword")
        } catch {
            XCTAssertEqual(sut.semanticError, .invalidCurrentPassword)
            XCTAssertEqual(sut.errorMessage, "errors.invalid_current_password")
        }

        await backend.setVerifyError(URLError(.notConnectedToInternet))
        do {
            try await sut.verifyCurrentPassword("wrong")
            XCTFail("Expected networkUnreachable")
        } catch {
            XCTAssertEqual(sut.semanticError, .networkUnreachable)
        }
    }

    func testRequestPasswordResetWithRedirectUsesActiveUserEmail() async throws {
        let backend = FlowSpyBackend(user: AuthUser(id: UUID(), email: "active@example.com"))
        let sut = SessionManager(authService: AuthService(backend: backend))
        await sut.restoreSession()

        try await sut.requestPasswordReset(redirectTo: callbackURL)
        let recorded = await backend.resetWithRedirectCalls
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.0, "active@example.com")
        XCTAssertEqual(recorded.first?.1, callbackURL)
        XCTAssertTrue(sut.pendingPasswordRecovery)
    }

    func testSupabaseBackendCallbacksEphemeralVerifyValidateSessionAndGlobalSignOut() async throws {
        let storage = InMemoryAuthStorage()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSupabaseURLProtocol.self]
        let urlSession = URLSession(configuration: config)
        let manager = SupabaseManager(
            url: testURL,
            publishableKey: testKey,
            authOptions: .init(
                storage: storage,
                redirectToURL: callbackURL,
                flowType: .pkce,
                autoRefreshToken: false,
                emitLocalSessionAsInitialSession: true
            ),
            globalOptions: .init(session: urlSession)
        )
        let backend = SupabaseAuthBackend(manager: manager)

        let sessionJSON = Data("""
        {
          "access_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwiZXhwIjo0MTAyNDQ0ODAwLCJzdWIiOiJmMzNkM2VjOS1hMmVlLTQ3YzQtODBlMS01YmQ5MTlmM2Q4YjgiLCJlbWFpbCI6InRlc3RAZXhhbXBsZS5jb20iLCJyb2xlIjoiYXV0aGVudGljYXRlZCJ9.sig",
          "token_type": "bearer",
          "expires_in": 3600,
          "expires_at": 4102444800,
          "refresh_token": "mock_refresh",
          "user": {
            "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
            "aud": "authenticated",
            "role": "authenticated",
            "email": "test@example.com",
            "user_metadata": { "first_name": "Ada", "last_name": "Lovelace", "phone_number": "+1555" },
            "created_at": "2022-03-30T10:33:41.005433Z",
            "updated_at": "2022-03-30T10:33:41.022688Z"
          }
        }
        """.utf8)
        let updatedUserJSON = Data("""
        {
          "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
          "aud": "authenticated",
          "role": "authenticated",
          "email": "test@example.com",
          "user_metadata": { "first_name": "Grace", "last_name": "Hopper", "phone_number": "+1999" },
          "created_at": "2022-03-30T10:33:41.005433Z",
          "updated_at": "2022-03-30T10:33:41.022688Z"
        }
        """.utf8)

        var userGetMode = "same"
        var logoutScope = ""
        var failPasswordSignIn = true
        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let response = HTTPURLResponse(
                url: request.url ?? self.testURL, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            ) ?? HTTPURLResponse()
            if path.hasSuffix("/verify") { return (response, sessionJSON) }
            if path.hasSuffix("/logout") {
                logoutScope = request.url?.query ?? ""
                return (response, Data())
            }
            if path.hasSuffix("/token") {
                if request.url?.query?.contains("grant_type=password") == true, failPasswordSignIn {
                    let errResp = HTTPURLResponse(
                        url: request.url ?? self.testURL, statusCode: 400,
                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                    ) ?? HTTPURLResponse()
                    let errData = Data("{\"error_code\":\"invalid_credentials\",\"msg\":\"Invalid login\"}".utf8)
                    return (errResp, errData)
                }
                return (response, sessionJSON)
            }
            if path.hasSuffix("/user") && request.httpMethod == "GET" {
                switch userGetMode {
                case "changed": return (response, updatedUserJSON)
                case "revoked":
                    let errResp = HTTPURLResponse(
                        url: request.url ?? self.testURL, statusCode: 401,
                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                    ) ?? HTTPURLResponse()
                    return (errResp, Data("{\"error_code\":\"invalid_jwt\",\"msg\":\"revoked\"}".utf8))
                case "offline": throw URLError(.notConnectedToInternet)
                default:
                    let sameUser = Data("""
                    {
                      "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
                      "aud": "authenticated",
                      "role": "authenticated",
                      "email": "test@example.com",
                      "user_metadata": { "first_name": "Ada", "last_name": "Lovelace", "phone_number": "+1555" },
                      "created_at": "2022-03-30T10:33:41.005433Z",
                      "updated_at": "2022-03-30T10:33:41.022688Z"
                    }
                    """.utf8)
                    return (response, sameUser)
                }
            }
            return (response, sessionJSON)
        }

        // 1. Token hash callback works in PKCE mode
        let tokenHashURL = try XCTUnwrap(URL(string: "mock://auth/callback?token_hash=hash123&type=recovery"))
        let verifiedUser = try await backend.handleCallback(tokenHashURL)
        XCTAssertEqual(verifiedUser.firstName, "Ada")

        // 2. Implicit hash callback works in PKCE mode via setSession fallback
        let implicitURL = try XCTUnwrap(URL(
            string: "mock://auth/callback#access_token=eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjQxMDI0NDQ4MDB9.sig&refresh_token=mock_refresh&expires_in=3600&token_type=bearer&type=recovery"
        ))
        let implicitUser = try await backend.handleCallback(implicitURL)
        XCTAssertEqual(implicitUser.email, "test@example.com")

        // 3. Error query params map to AuthBackendError.resetLinkInvalidOrExpired
        let errorURL = try XCTUnwrap(
            URL(string: "mock://auth/callback?error=access_denied&error_code=otp_expired&error_description=Expired")
        )
        do {
            _ = try await backend.handleCallback(errorURL)
            XCTFail("Expected resetLinkInvalidOrExpired")
        } catch AuthBackendError.resetLinkInvalidOrExpired(let message) {
            XCTAssertEqual(message, "Expired")
        }

        // 4. Ephemeral verifyCurrentPassword preserves active session even on 3 failed attempts
        for _ in 0..<3 {
            do {
                try await backend.verifyCurrentPassword("wrong-pwd")
                XCTFail("Expected invalidCurrentPassword")
            } catch AuthBackendError.invalidCurrentPassword {}
        }
        let stillActive = try await backend.validateSession()
        XCTAssertEqual(stillActive?.firstName, "Ada")

        failPasswordSignIn = false
        try await backend.verifyCurrentPassword("correct-pwd")

        // 5. validateSession detects metadata changes, handles offline, and revokes on 401
        userGetMode = "changed"
        let refreshed = try await backend.validateSession()
        XCTAssertEqual(refreshed?.firstName, "Grace")

        userGetMode = "offline"
        let offlinePreserved = try await backend.validateSession()
        XCTAssertNotNil(offlinePreserved)

        userGetMode = "revoked"
        let revoked = try await backend.validateSession()
        XCTAssertNil(revoked)

        // 6. Global signOut sends scope=global
        _ = try await backend.signIn(email: "test@example.com", password: "correct-pwd")
        try await backend.signOutGlobal()
        XCTAssertTrue(logoutScope.contains("scope=global"))
    }

    func testSupabaseCallbackVariantsAndCurrentUserRevocationCoverage() async throws {
        let storage = InMemoryAuthStorage()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSupabaseURLProtocol.self]
        let urlSession = URLSession(configuration: config)
        let manager = SupabaseManager(
            url: testURL,
            publishableKey: testKey,
            authOptions: .init(
                storage: storage,
                redirectToURL: callbackURL,
                flowType: .pkce,
                autoRefreshToken: false,
                emitLocalSessionAsInitialSession: true
            ),
            globalOptions: .init(session: urlSession)
        )
        let backend = SupabaseAuthBackend(manager: manager)

        // Empty session validateSession returns nil, and verifyCurrentPassword throws missingEmail
        let emptyValidated = try await backend.validateSession()
        XCTAssertNil(emptyValidated)
        do {
            try await backend.verifyCurrentPassword("pwd")
            XCTFail("Expected missingEmail")
        } catch AuthBackendError.missingEmail {}

        let sessionJSON = Data("""
        {
          "access_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwiZXhwIjo0MTAyNDQ0ODAwLCJzdWIiOiJmMzNkM2VjOS1hMmVlLTQ3YzQtODBlMS01YmQ5MTlmM2Q4YjgiLCJlbWFpbCI6InRlc3RAZXhhbXBsZS5jb20iLCJyb2xlIjoiYXV0aGVudGljYXRlZCJ9.sig",
          "token_type": "bearer",
          "expires_in": 3600,
          "expires_at": 4102444800,
          "refresh_token": "mock_refresh",
          "user": {
            "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
            "aud": "authenticated",
            "role": "authenticated",
            "email": "test@example.com",
            "user_metadata": {},
            "created_at": "2022-03-30T10:33:41.005433Z",
            "updated_at": "2022-03-30T10:33:41.022688Z"
          }
        }
        """.utf8)

        var verifyFails = false
        var pkceFails = false
        var userStatus = 200
        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/token"), request.url?.query?.contains("grant_type=pkce") == true, pkceFails {
                let errResp = HTTPURLResponse(
                    url: request.url ?? self.testURL, statusCode: 400,
                    httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ) ?? HTTPURLResponse()
                return (errResp, Data("{\"error_code\":\"bad_code_verifier\",\"msg\":\"invalid verifier\"}".utf8))
            }
            if path.hasSuffix("/verify") {
                if verifyFails {
                    let errResp = HTTPURLResponse(
                        url: request.url ?? self.testURL, statusCode: 400,
                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                    ) ?? HTTPURLResponse()
                    return (errResp, Data("{\"error_code\":\"otp_expired\",\"msg\":\"OTP expired\"}".utf8))
                }
                let okResp = HTTPURLResponse(
                    url: request.url ?? self.testURL, statusCode: 200,
                    httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ) ?? HTTPURLResponse()
                return (okResp, sessionJSON)
            }
            if path.hasSuffix("/user") && request.httpMethod == "GET" && userStatus != 200 {
                let errResp = HTTPURLResponse(
                    url: request.url ?? self.testURL, statusCode: userStatus,
                    httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ) ?? HTTPURLResponse()
                let code = userStatus == 403 ? "user_banned" : "session_not_found"
                return (errResp, Data("{\"error_code\":\"\(code)\",\"msg\":\"revoked\"}".utf8))
            }
            let okResp = HTTPURLResponse(
                url: request.url ?? self.testURL, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            ) ?? HTTPURLResponse()
            return (okResp, sessionJSON)
        }

        // Exercise all token_hash emailOTPType branches
        for otpType in ["email", "magiclink", "signup", "invite", "email_change"] {
            let url = try XCTUnwrap(URL(string: "mock://auth/callback?token_hash=h1&type=\(otpType)"))
            _ = try await backend.handleCallback(url)
        }

        // Token hash OTP expired maps to resetLinkInvalidOrExpired
        verifyFails = true
        do {
            _ = try await backend.handleCallback(XCTUnwrap(URL(string: "mock://auth/callback?token_hash=h1&type=recovery")))
            XCTFail("Expected resetLinkInvalidOrExpired")
        } catch AuthBackendError.resetLinkInvalidOrExpired {}
        verifyFails = false

        // PKCE bad_code_verifier maps to resetLinkInvalidOrExpired
        pkceFails = true
        do {
            _ = try await backend.handleCallback(XCTUnwrap(URL(string: "mock://auth/callback?code=missing-verifier")))
            XCTFail("Expected resetLinkInvalidOrExpired")
        } catch AuthBackendError.resetLinkInvalidOrExpired {}
        pkceFails = false

        // Invalid fallback URL maps to resetLinkInvalidOrExpired
        do {
            _ = try await backend.handleCallback(XCTUnwrap(URL(string: "mock://auth/callback")))
            XCTFail("Expected resetLinkInvalidOrExpired")
        } catch AuthBackendError.resetLinkInvalidOrExpired {}

        // currentUser 403 / 401 revokes session and returns nil
        _ = try await backend.signIn(email: "test@example.com", password: "pwd")
        userStatus = 403
        let bannedUser = try await backend.currentUser()
        XCTAssertNil(bannedUser)

        userStatus = 200
        _ = try await backend.signIn(email: "test@example.com", password: "pwd")
        userStatus = 401
        let missingSessionUser = try await backend.currentUser()
        XCTAssertNil(missingSessionUser)
    }
}
