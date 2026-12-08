import Foundation
import XCTest
@testable import AuthKit

private actor SSOSpyBackend: AuthBackend {
    var user: AuthUser?
    var snapshot: AuthSessionSnapshot?
    var signOutOthersCalls = 0
    var signOutGlobalCalls = 0
    var signOutLocalCalls = 0
    var deleteAccountCalls = 0
    var ssoTicketError: (any Error)?
    var validateError: (any Error)?

    init(user: AuthUser? = nil, sessionID: String? = "sess-default") {
        self.user = user
        if let user {
            self.snapshot = AuthSessionSnapshot(
                userID: user.id,
                email: user.email,
                accessToken: "jwt-access-\(user.id.uuidString)",
                refreshToken: "refresh-\(user.id.uuidString)",
                sessionID: sessionID,
                expiresAt: 4_102_444_800
            )
        }
    }

    func setSSOTicketError(_ error: (any Error)?) { ssoTicketError = error }
    func setValidateError(_ error: (any Error)?) { validateError = error }

    func signIn(email: String, password: String) async throws -> AuthUser {
        let u = user ?? AuthUser(id: UUID(), email: email)
        user = u
        snapshot = AuthSessionSnapshot(
            userID: u.id, email: u.email, accessToken: "access-1", refreshToken: "refresh-1", sessionID: "sess-1"
        )
        return u
    }

    func signUp(email: String, password: String) async throws -> Bool { true }
    func currentUser() async throws -> AuthUser? { user }
    func validateSession() async throws -> AuthUser? {
        if let validateError { throw validateError }
        return user
    }
    func refreshSession() async throws {}
    func events() async -> AsyncStream<AuthSessionEvent> { AsyncStream { $0.finish() } }
    func requestPasswordReset(email: String, redirectTo: URL) async throws {}
    func updatePassword(_ password: String) async throws {}
    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        let u = user ?? AuthUser(id: UUID(), email: "oauth@example.com", provider: provider.rawValue)
        user = u
        return u
    }
    func handleCallback(_ url: URL) async throws -> AuthUser {
        let u = user ?? AuthUser(id: UUID(), email: "cb@example.com")
        user = u
        return u
    }
    func signOut() async throws {
        signOutLocalCalls += 1
        user = nil
        snapshot = nil
    }
    func signOutGlobal() async throws {
        signOutGlobalCalls += 1
        user = nil
        snapshot = nil
    }
    func signOutOthers() async throws {
        signOutOthersCalls += 1
        if let s = snapshot {
            snapshot = AuthSessionSnapshot(
                userID: s.userID,
                email: s.email,
                accessToken: "fresh-access-after-others",
                refreshToken: "fresh-refresh-after-others",
                sessionID: s.sessionID,
                expiresAt: s.expiresAt
            )
        }
    }
    func signInWithSSOTicket(_ ticket: SSOHandoffTicket) async throws -> AuthUser {
        if let ssoTicketError { throw ssoTicketError }
        let signed = AuthUser(id: ticket.userID, email: ticket.email, provider: "google")
        user = signed
        snapshot = AuthSessionSnapshot(
            userID: ticket.userID,
            email: ticket.email,
            accessToken: ticket.accessToken,
            refreshToken: ticket.refreshToken,
            sessionID: ticket.sessionID
        )
        return signed
    }
    func currentSessionSnapshot() async throws -> AuthSessionSnapshot? { snapshot }
    func deleteAccount() async throws {
        deleteAccountCalls += 1
        user = nil
        snapshot = nil
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

@MainActor
final class CrossAppSSOAndIsolationTests: XCTestCase {
    func testMultiAccountDeletionIsolationGoogle1LogsOutGoogle1AndPreservesGoogle2() async throws {
        let google1 = AuthUser(id: UUID(), email: "google1@example.com", provider: "google")
        let google2 = AuthUser(id: UUID(), email: "google2@example.com", provider: "google")
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
        let broker = InMemoryCrossAppSSOStore()

        let myTVBackend = SSOSpyBackend(user: google1, sessionID: "sess-g1")
        let motivationBackend = SSOSpyBackend(user: google1, sessionID: "sess-g1")
        let showBookBackend = SSOSpyBackend(user: google2, sessionID: "sess-g2")

        let myTV = SessionManager(
            authService: AuthService(backend: myTVBackend),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let motivation = SessionManager(
            authService: AuthService(backend: motivationBackend),
            appID: .motivationDaily,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            now: { clock.now() }
        )

        await myTV.restoreSession()
        await motivation.restoreSession()
        await showBook.restoreSession()
        XCTAssertEqual(myTV.state, .authenticated(google1))
        XCTAssertEqual(motivation.state, .authenticated(google1))
        XCTAssertEqual(showBook.state, .authenticated(google2))

        try broker.writeSessionLease(
            SharedSessionLease(
                sessionID: "sess-g1", userID: google1.id, accessToken: "a1", refreshToken: "r1"
            )
        )
        try broker.writeSessionLease(
            SharedSessionLease(
                sessionID: "sess-g2", userID: google2.id, accessToken: "a2", refreshToken: "r2"
            )
        )

        clock.advance(by: 5)
        await myTV.deleteAccount()

        XCTAssertEqual(myTV.state, .unauthenticated)
        XCTAssertEqual(myTV.semanticNotice, .accountDeleted)
        XCTAssertNil(try broker.sessionLease(for: "sess-g1"))
        XCTAssertNotNil(try broker.sessionLease(for: "sess-g2"))
        let watermark = try broker.revocationWatermark(for: google1.id)
        XCTAssertEqual(watermark?.reason, .accountDeleted)
        XCTAssertNil(try broker.revocationWatermark(for: google2.id))

        let activeAfterDelete = try broker.activeSessions()
        XCTAssertEqual(activeAfterDelete.map(\.appID), [.showBook])

        // Motivation Daily (same user google1) logs out on validation
        await motivation.refreshAndValidateSession()
        XCTAssertEqual(motivation.state, .unauthenticated)

        // ShowBook (different user google2) stays signed in with discovery intact
        await showBook.refreshAndValidateSession()
        XCTAssertEqual(showBook.state, .authenticated(google2))
        XCTAssertEqual(showBook.availableSSOApps(canOpenURL: { _ in true }), [])
        XCTAssertNotNil(try broker.activeSession(for: .showBook))
    }

    func testInAppPasswordChangeLogsOutSiblingAppsAndAllowsImmediateContinueWithMyTV() async throws {
        let user = AuthUser(id: UUID(), email: "user@example.com", provider: "google")
        let clock = MutableClock(Date(timeIntervalSince1970: 2_000_000))
        let broker = InMemoryCrossAppSSOStore()

        let myTVBackend = SSOSpyBackend(user: user, sessionID: "sess-mytv")
        let showBookBackend = SSOSpyBackend(user: user, sessionID: "sess-old")
        let motivationBackend = SSOSpyBackend(user: user, sessionID: "sess-old")

        let myTV = SessionManager(
            authService: AuthService(backend: myTVBackend),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let motivation = SessionManager(
            authService: AuthService(backend: motivationBackend),
            appID: .motivationDaily,
            ssoBroker: broker,
            now: { clock.now() }
        )

        await myTV.restoreSession()
        await showBook.restoreSession()
        await motivation.restoreSession()

        // Same-second fixed clock: change password in MyTV (scope: .others)
        try await myTV.changePassword(currentPassword: "OldPassword1!", newPassword: "NewPassword1!")
        XCTAssertEqual(myTV.state, .authenticated(user))
        XCTAssertEqual(myTV.semanticNotice, .passwordUpdated)

        // Only MyTV remains active in discovery
        XCTAssertEqual(try broker.activeSessions().map(\.appID), [.myTV])
        XCTAssertEqual(try broker.revocationWatermark(for: user.id)?.reason, .passwordChangedOthers)

        // Sibling ShowBook detects watermark on validation and signs out
        await showBook.refreshAndValidateSession()
        XCTAssertEqual(showBook.state, .unauthenticated)

        // Now ShowBook discovers MyTV and runs Continue with MyTV immediately (even without clock advancing!)
        let discovered = showBook.availableSSOApps(canOpenURL: { $0.scheme == "mytv" })
        XCTAssertEqual(discovered, [.myTV])

        var launchedAuthorizeURL: URL?
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            launchedAuthorizeURL = url
            return true
        }
        let authorizeURL = try XCTUnwrap(launchedAuthorizeURL)
        let request = try XCTUnwrap(myTV.parseIncomingSSORequest(authorizeURL))
        let rawCallback = await myTV.approveIncomingSSORequest(request)
        let callbackURL = try XCTUnwrap(rawCallback)

        // URL must NEVER carry JWTs or refresh tokens
        XCTAssertFalse(callbackURL.absoluteString.contains("fresh-access"))
        XCTAssertFalse(callbackURL.absoluteString.contains("fresh-refresh"))

        await showBook.handleCallback(callbackURL)
        XCTAssertEqual(showBook.state, .authenticated(user))
        XCTAssertNil(showBook.semanticError)

        // ShowBook's new SSO session survives refreshAndValidateSession while untouched Motivation Daily logs out
        await showBook.refreshAndValidateSession()
        XCTAssertEqual(showBook.state, .authenticated(user))

        await motivation.refreshAndValidateSession()
        XCTAssertEqual(motivation.state, .unauthenticated)
    }

    func testRecoveryUpdatePasswordUsesGlobalSignOutAndRevokesAllApps() async throws {
        let user = AuthUser(id: UUID(), email: "reset@example.com")
        let clock = MutableClock(Date(timeIntervalSince1970: 3_000_000))
        let broker = InMemoryCrossAppSSOStore()

        let myTVBackend = SSOSpyBackend(user: user, sessionID: "sess-1")
        let showBookBackend = SSOSpyBackend(user: user, sessionID: "sess-1")
        let myTV = SessionManager(
            authService: AuthService(backend: myTVBackend),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            now: { clock.now() }
        )
        await myTV.restoreSession()
        await showBook.restoreSession()
        try broker.writeSessionLease(
            SharedSessionLease(sessionID: "sess-1", userID: user.id, accessToken: "a", refreshToken: "r")
        )

        await myTV.updatePassword("RecoveredPass123!")
        XCTAssertEqual(myTV.state, .unauthenticated)
        XCTAssertEqual(myTV.semanticNotice, .passwordUpdated)
        XCTAssertEqual(try broker.activeSessions(), [])
        XCTAssertNil(try broker.sessionLease(for: "sess-1"))
        XCTAssertEqual(try broker.revocationWatermark(for: user.id)?.reason, .passwordResetGlobal)

        await showBook.refreshAndValidateSession()
        XCTAssertEqual(showBook.state, .unauthenticated)
    }

    func testSSOHandoffValidationReplayCancellationExpiryAndUnavailable() async throws {
        let user = AuthUser(id: UUID(), email: "sso@example.com", provider: "google")
        let clock = MutableClock(Date(timeIntervalSince1970: 4_000_000))
        let broker = InMemoryCrossAppSSOStore()

        let myTV = SessionManager(
            authService: AuthService(backend: SSOSpyBackend(user: user, sessionID: "sess-sso")),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBookBackend = SSOSpyBackend()
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            now: { clock.now() }
        )
        await myTV.restoreSession()

        // 1. Parse validation rejects untrusted caller, mismatched callback, query injection, self-caller
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "showbook://sso/authorize?caller=showbook&callback=showbook-auth://sso/callback&nonce=n&state=s")!))
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "mytv://sso/authorize?caller=unknown&callback=unknown-auth://sso/callback&nonce=n&state=s")!))
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "mytv://sso/authorize?caller=mytv&callback=mytv-auth://sso/callback&nonce=n&state=s")!))
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "mytv://sso/authorize?caller=showbook&callback=evil://sso/callback&nonce=n&state=s")!))
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "mytv://sso/authorize?caller=showbook&callback=showbook-auth://sso/callback?extra=1&nonce=n&state=s")!))
        XCTAssertNil(myTV.parseIncomingSSORequest(URL(string: "mytv://sso/authorize?caller=showbook&callback=showbook-auth://sso/callback&nonce=&state=s")!))

        // 2. openURL returning false -> .ssoUnavailable
        await showBook.beginCrossAppSignIn(via: .myTV) { _ in false }
        XCTAssertEqual(showBook.semanticError, .ssoUnavailable)

        // 3. Cancellation callback clears pending without error
        var authURL: URL?
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            authURL = url
            return true
        }
        let validRequest = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let cancelCallback = try XCTUnwrap(myTV.declineIncomingSSORequest(validRequest))
        await showBook.handleCallback(cancelCallback)
        XCTAssertNil(showBook.semanticError)
        XCTAssertNotEqual(showBook.state, .authenticated(user))

        // 4. Replay protection: first consume succeeds, second fails with .ssoFailed
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            authURL = url
            return true
        }
        let req2 = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let rawApproveCallback = await myTV.approveIncomingSSORequest(req2)
        let approveCallback = try XCTUnwrap(rawApproveCallback)
        await showBook.handleCallback(approveCallback)
        XCTAssertEqual(showBook.state, .authenticated(user))

        // Replay same callback URL -> fails cleanly
        await showBook.signOut()
        await showBook.handleCallback(approveCallback)
        XCTAssertEqual(showBook.semanticError, .ssoFailed)

        // 5. Expired ticket fails with .ssoFailed
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            authURL = url
            return true
        }
        let req3 = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let rawExpiredCallback = await myTV.approveIncomingSSORequest(req3)
        let expiredCallback = try XCTUnwrap(rawExpiredCallback)
        clock.advance(by: 65)
        await showBook.handleCallback(expiredCallback)
        XCTAssertEqual(showBook.semanticError, .ssoFailed)

        // 6. Unavailable source app callback removes stale discovery record and sets .ssoUnavailable
        try broker.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: user.id))
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            authURL = url
            return true
        }
        await myTV.signOut()
        let req4 = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let rawUnavailableCallback = await myTV.approveIncomingSSORequest(req4)
        let unavailableCallback = try XCTUnwrap(rawUnavailableCallback)
        await showBook.handleCallback(unavailableCallback)
        XCTAssertEqual(showBook.semanticError, .ssoUnavailable)
        XCTAssertNil(try broker.activeSession(for: .myTV))
    }

    func testRevokedTicketAndStateMismatchHandleGracefully() async throws {
        let user = AuthUser(id: UUID(), email: "sso2@example.com")
        let clock = MutableClock(Date(timeIntervalSince1970: 5_000_000))
        let broker = InMemoryCrossAppSSOStore()

        let myTV = SessionManager(
            authService: AuthService(backend: SSOSpyBackend(user: user, sessionID: "sess-1")),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBookBackend = SSOSpyBackend()
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            now: { clock.now() }
        )
        await myTV.restoreSession()

        var authURL: URL?
        await showBook.beginCrossAppSignIn(via: .myTV) { url in
            authURL = url
            return true
        }
        let req = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let rawCallback = await myTV.approveIncomingSSORequest(req)
        let callback = try XCTUnwrap(rawCallback)

        // Backend reports sessionRevoked when consuming ticket
        await showBookBackend.setSSOTicketError(AuthBackendError.sessionRevoked)
        await showBook.handleCallback(callback)
        XCTAssertEqual(showBook.semanticError, .ssoUnavailable)

        // Mismatched state in callback fails with .ssoFailed
        await showBook.beginCrossAppSignIn(via: .myTV) { _ in true }
        let badStateURL = try XCTUnwrap(URL(string: "showbook-auth://sso/callback?nonce=bad&state=wrong"))
        await showBook.handleCallback(badStateURL)
        XCTAssertEqual(showBook.semanticError, .ssoFailed)
    }

    func testUnavailableCallbackOnlyRemovesSessionForMatchingPendingRequest() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 7_000_000))
        let broker = InMemoryCrossAppSSOStore()
        let pendingStore = InMemoryPendingSSORequestStore()
        let manager = SessionManager(
            authService: AuthService(backend: SSOSpyBackend()),
            appID: .showBook,
            ssoBroker: broker,
            pendingSSORequestStore: pendingStore,
            now: { clock.now() }
        )
        try broker.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: UUID()))

        func unavailableCallback(state: String, source: String? = nil) throws -> URL {
            var components = URLComponents()
            components.scheme = "showbook-auth"
            components.host = "sso"
            components.path = "/callback"
            components.queryItems = [
                URLQueryItem(name: "error", value: "unavailable"),
                URLQueryItem(name: "state", value: state)
            ]
            if let source {
                components.queryItems?.append(URLQueryItem(name: "source", value: source))
            }
            return try XCTUnwrap(components.url)
        }

        await manager.handleCallback(try unavailableCallback(state: "unsolicited", source: "mytv"))
        XCTAssertNotNil(try broker.activeSession(for: .myTV))

        await manager.beginCrossAppSignIn(via: .myTV) { _ in true }
        let wrongState = try XCTUnwrap(pendingStore.load())
        await manager.handleCallback(try unavailableCallback(state: "wrong", source: "mytv"))
        XCTAssertEqual(pendingStore.load(), wrongState)
        XCTAssertNotNil(try broker.activeSession(for: .myTV))

        await manager.beginCrossAppSignIn(via: .myTV) { _ in true }
        let wrongSource = try XCTUnwrap(pendingStore.load())
        await manager.handleCallback(
            try unavailableCallback(state: wrongSource.state, source: "motivationdaily")
        )
        XCTAssertEqual(pendingStore.load(), wrongSource)
        XCTAssertNotNil(try broker.activeSession(for: .myTV))

        await manager.beginCrossAppSignIn(via: .myTV) { _ in true }
        let expiredPending = try XCTUnwrap(pendingStore.load())
        clock.advance(by: SessionManager.pendingSSOTTL + 1)
        await manager.handleCallback(
            try unavailableCallback(state: expiredPending.state, source: expiredPending.sourceAppID.rawValue)
        )
        XCTAssertEqual(pendingStore.load(), expiredPending)
        XCTAssertNotNil(try broker.activeSession(for: .myTV))

        await manager.beginCrossAppSignIn(via: .myTV) { _ in true }
        let validPending = try XCTUnwrap(pendingStore.load())
        await manager.handleCallback(
            try unavailableCallback(state: validPending.state)
        )
        XCTAssertNil(try broker.activeSession(for: .myTV))
        XCTAssertNotEqual(wrongState.state, wrongSource.state)
    }

    func testAdditionalSSOEdgeCasesAndModelsCoverage() async throws {
        // EcosystemAppID helpers + JWT extraction edge cases
        XCTAssertEqual(EcosystemAppID.infer(fromBundleIdentifier: "com.anurag.myTV"), .myTV)
        XCTAssertEqual(EcosystemAppID.infer(fromBundleIdentifier: "com.anurag.demo.ShowBook"), .showBook)
        XCTAssertEqual(EcosystemAppID.infer(fromBundleIdentifier: "com.anurag.MotivationDaily"), .motivationDaily)
        XCTAssertNil(EcosystemAppID.infer(fromBundleIdentifier: "com.unknown.app"))
        XCTAssertNil(EcosystemAppID.infer(fromBundleIdentifier: nil))
        XCTAssertNil(AuthSessionSnapshot.extractSessionID(fromAccessToken: "not-a-jwt"))
        XCTAssertNil(AuthSessionSnapshot.extractSessionID(fromAccessToken: "hdr.!!!.sig"))
        XCTAssertNil(AuthSessionSnapshot.extractSessionID(fromAccessToken: "hdr.e30.sig"))

        let req = SSOAuthorizationRequest(
            caller: .showBook,
            callbackURL: EcosystemAppID.showBook.callbackURL,
            nonce: "n",
            state: "s"
        )
        XCTAssertEqual(req.id, "showbook:s:n")

        // No broker / nil appID guards
        let clock = MutableClock(Date(timeIntervalSince1970: 6_000_000))
        let broker = InMemoryCrossAppSSOStore()
        let noBrokerManager = SessionManager(authService: AuthService(backend: SSOSpyBackend()), now: { clock.now() })
        XCTAssertEqual(noBrokerManager.availableSSOApps(canOpenURL: { _ in true }), [])
        await noBrokerManager.beginCrossAppSignIn(via: .myTV) { _ in true }
        XCTAssertEqual(noBrokerManager.semanticError, .ssoFailed)

        let genericParser = SessionManager(
            authService: AuthService(backend: SSOSpyBackend()),
            ssoBroker: broker,
            now: { clock.now() }
        )
        XCTAssertNil(genericParser.parseIncomingSSORequest(URL(string: "unknown://sso/authorize")!))
        XCTAssertNil(genericParser.parseIncomingSSORequest(URL(string: "mytv://sso/authorize")!))
        XCTAssertNotNil(
            genericParser.parseIncomingSSORequest(
                URL(string: "mytv://sso/authorize?caller=showbook&callback=showbook-auth://sso/callback&nonce=n&state=s")!
            )
        )

        // Generic error on signInWithSSOTicket + error=unknown + error=unavailable without source
        let user = AuthUser(id: UUID(), email: "edge@example.com", provider: "google")
        let myTV = SessionManager(
            authService: AuthService(backend: SSOSpyBackend(user: user, sessionID: "s")),
            appID: .myTV,
            ssoBroker: broker,
            now: { clock.now() }
        )
        let showBookBackend = SSOSpyBackend()
        let pendingStore = InMemoryPendingSSORequestStore()
        let showBook = SessionManager(
            authService: AuthService(backend: showBookBackend),
            appID: .showBook,
            ssoBroker: broker,
            pendingSSORequestStore: pendingStore,
            now: { clock.now() }
        )
        await myTV.restoreSession()

        try broker.writeRevocationWatermark(
            UserRevocationWatermark(userID: user.id, reason: .passwordChangedOthers, sourceAppID: .myTV, issuedAt: clock.now().addingTimeInterval(50))
        )
        await showBook.signIn(email: "edge@example.com", password: "pwd")
        try broker.clearRevocationWatermark(for: user.id)

        await showBook.beginCrossAppSignIn(via: .myTV) { _ in true }
        await showBook.handleCallback(URL(string: "showbook-auth://sso/callback?error=unavailable&state=x")!)
        XCTAssertEqual(showBook.semanticError, .ssoFailed)
        XCTAssertNotNil(pendingStore.load())

        await showBook.handleCallback(URL(string: "showbook-auth://sso/callback?error=other&state=x")!)
        XCTAssertEqual(showBook.semanticError, .ssoFailed)

        var authURL: URL?
        await showBook.beginCrossAppSignIn(via: .myTV) { url in authURL = url; return true }
        let parsedReq = try XCTUnwrap(myTV.parseIncomingSSORequest(try XCTUnwrap(authURL)))
        let rawCB = await myTV.approveIncomingSSORequest(parsedReq)
        let cb = try XCTUnwrap(rawCB)
        await showBookBackend.setSSOTicketError(URLError(.notConnectedToInternet))
        await showBook.handleCallback(cb)
        XCTAssertEqual(showBook.semanticError, .networkUnreachable)
    }
}
