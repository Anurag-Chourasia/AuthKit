import Foundation
import XCTest
@testable import AuthKit

private actor ControllableSessionBackend: AuthBackend {
    var user: AuthUser?
    var signUpConfirmationRequired = false
    var errorToThrow: (any Error)?
    var lastResetEmail: String?
    var lastOTPEmail: String?
    var lastOTPPhone: String?

    init(user: AuthUser? = nil) {
        self.user = user
    }

    func setUser(_ newUser: AuthUser?) { user = newUser }
    func setError(_ error: (any Error)?) { errorToThrow = error }
    func setSignUpConfirmationRequired(_ value: Bool) { signUpConfirmationRequired = value }

    func signIn(email: String, password: String) async throws -> AuthUser {
        if let errorToThrow { throw errorToThrow }
        let signed = AuthUser(id: UUID(), email: email)
        user = signed
        return signed
    }

    func signUp(email: String, password: String) async throws -> Bool {
        if let errorToThrow { throw errorToThrow }
        return signUpConfirmationRequired
    }

    func currentUser() async throws -> AuthUser? {
        if let errorToThrow { throw errorToThrow }
        return user
    }

    func refreshSession() async throws {
        if let errorToThrow { throw errorToThrow }
    }

    func events() async -> AsyncStream<AuthSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func requestPasswordReset(email: String, redirectTo: URL) async throws {
        if let errorToThrow { throw errorToThrow }
        lastResetEmail = email
    }

    func requestPasswordReset(email: String) async throws {
        if let errorToThrow { throw errorToThrow }
        lastResetEmail = email
    }

    func updatePassword(_ password: String) async throws {
        if let errorToThrow { throw errorToThrow }
    }

    func sendPasswordResetOTP(email: String?, phone: String?) async throws {
        if let errorToThrow { throw errorToThrow }
        lastOTPEmail = email
        lastOTPPhone = phone
    }

    func changePassword(currentPassword: String, newPassword: String, otpCode: String) async throws {
        if let errorToThrow { throw errorToThrow }
    }

    func changePassword(currentPassword: String, newPassword: String) async throws {
        if let errorToThrow { throw errorToThrow }
    }

    func updateProfile(
        email: String?,
        firstName: String?,
        lastName: String?,
        phone: String?
    ) async throws -> AuthUser {
        if let errorToThrow { throw errorToThrow }
        let updated = AuthUser(
            id: user?.id ?? UUID(),
            email: email ?? user?.email,
            firstName: firstName,
            lastName: lastName,
            phone: phone
        )
        user = updated
        return updated
    }

    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        if let errorToThrow { throw errorToThrow }
        return AuthUser(id: UUID(), email: nil, provider: provider.rawValue)
    }

    func handleCallback(_ url: URL) async throws -> AuthUser {
        if let errorToThrow { throw errorToThrow }
        return user ?? AuthUser(id: UUID(), email: "callback@example.com")
    }

    func signOut() async throws {
        if let errorToThrow { throw errorToThrow }
        user = nil
    }

    func deleteAccount() async throws {
        if let errorToThrow { throw errorToThrow }
        user = nil
    }
}

@MainActor
final class SessionManagerCoverageTests: XCTestCase {

    func testSignUpWithoutConfirmationTransitionsToAuthenticatedAndUnauthenticated() async {
        let user = AuthUser(id: UUID(), email: "immediate@example.com")
        let backend = ControllableSessionBackend(user: user)
        let sut = SessionManager(authService: AuthService(backend: backend))

        await sut.signUp(email: "immediate@example.com", password: "Password123")
        XCTAssertEqual(sut.state, .authenticated(user))
        XCTAssertNil(sut.semanticNotice)

        await backend.setUser(nil)
        await sut.signUp(email: "missing@example.com", password: "Password123")
        XCTAssertEqual(sut.state, .unauthenticated)
    }

    func testRequestPasswordResetUsesExplicitAuthenticatedFallbackAndThrowsWhenMissing() async throws {
        let authed = AuthUser(id: UUID(), email: "authed@example.com", phone: "+15551111")
        let backend = ControllableSessionBackend(user: authed)
        let sut = SessionManager(authService: AuthService(backend: backend))

        try await sut.requestPasswordReset(email: "explicit@example.com")
        var sentEmail = await backend.lastResetEmail
        XCTAssertEqual(sentEmail, "explicit@example.com")
        XCTAssertEqual(sut.semanticNotice, .passwordResetSent)

        await sut.signIn(email: "authed@example.com", password: "Password123")
        try await sut.requestPasswordReset()
        sentEmail = await backend.lastResetEmail
        XCTAssertEqual(sentEmail, "authed@example.com")

        await sut.signOut()
        let fallbackUser = AuthUser(id: UUID(), email: "fallback@example.com")
        await backend.setUser(fallbackUser)
        try await sut.requestPasswordReset()
        sentEmail = await backend.lastResetEmail
        XCTAssertEqual(sentEmail, "fallback@example.com")

        await backend.setUser(nil)
        do {
            try await sut.requestPasswordReset()
            XCTFail("Expected missing email error")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "AuthKit")
            XCTAssertEqual(error.code, -1)
        }
    }

    func testSendPasswordResetOTPUsesAuthenticatedStateOrCurrentUser() async throws {
        let authed = AuthUser(id: UUID(), email: "otp@example.com", phone: "+15552222")
        let backend = ControllableSessionBackend(user: authed)
        let sut = SessionManager(authService: AuthService(backend: backend))

        try await sut.sendPasswordResetOTP()
        var email = await backend.lastOTPEmail
        let phone = await backend.lastOTPPhone
        XCTAssertEqual(email, "otp@example.com")
        XCTAssertEqual(phone, "+15552222")

        await sut.signIn(email: "signed@example.com", password: "Password123")
        try await sut.sendPasswordResetOTP()
        email = await backend.lastOTPEmail
        XCTAssertEqual(email, "signed@example.com")
    }

    func testChangePasswordSuccessFailureAndErrorClassification() async {
        let backend = ControllableSessionBackend()
        let sut = SessionManager(authService: AuthService(backend: backend))

        do {
            try await sut.changePassword(currentPassword: "old", newPassword: "new")
            XCTAssertEqual(sut.semanticNotice, .passwordUpdated)
            XCTAssertEqual(sut.notice, AuthNotice.passwordUpdated.localizationKey)
            XCTAssertFalse(sut.isPasswordRecovery)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await backend.setError(URLError(.notConnectedToInternet))
        do {
            try await sut.changePassword(currentPassword: "old", newPassword: "new")
            XCTFail("Expected network error")
        } catch {
            XCTAssertEqual(sut.semanticError, .networkUnreachable)
            XCTAssertEqual(sut.errorMessage, AuthSessionError.networkUnreachable.localizationKey)
        }

        await backend.setError(URLError(.badServerResponse))
        do {
            try await sut.changePassword(currentPassword: "old", newPassword: "new", otpCode: "123456")
            XCTFail("Expected generic error for non-reachability URLError")
        } catch {
            XCTAssertEqual(sut.semanticError, .generic)
            XCTAssertEqual(sut.errorMessage, AuthSessionError.generic.localizationKey)
        }

        sut.clearFeedback()
        XCTAssertNil(sut.semanticError)
        XCTAssertNil(sut.errorMessage)
        XCTAssertNil(sut.semanticNotice)
        XCTAssertNil(sut.notice)
    }

    func testUpdateProfileClearNoticeAndCancellationError() async throws {
        let backend = ControllableSessionBackend(user: AuthUser(id: UUID(), email: "a@example.com"))
        let sut = SessionManager(authService: AuthService(backend: backend))

        await sut.updateProfile(email: "b@example.com", firstName: "Jane", lastName: "Doe", phone: "+15553333")
        guard case .authenticated(let updated) = sut.state else {
            return XCTFail("Expected authenticated state after updateProfile")
        }
        XCTAssertEqual(updated.email, "b@example.com")
        XCTAssertEqual(updated.firstName, "Jane")

        await sut.updatePassword("Secret123")
        XCTAssertEqual(sut.semanticNotice, .passwordUpdated)
        sut.clearNotice()
        XCTAssertNil(sut.semanticNotice)
        XCTAssertNil(sut.notice)

        await backend.setError(CancellationError())
        await sut.refreshSessionForCancellationTest()
    }

    func testHandleCallbackWithRecoveryQueryAndReObservingChanges() async throws {
        let backend = ControllableSessionBackend()
        let sut = SessionManager(authService: AuthService(backend: backend))

        let first = Task { await sut.observeAuthChanges() }
        let second = Task { await sut.observeAuthChanges() }
        first.cancel()
        second.cancel()
        _ = await (first.value, second.value)

        let queryRecovery = try XCTUnwrap(URL(string: "test-auth://callback?type=recovery"))
        await sut.handleCallback(queryRecovery)
        XCTAssertTrue(sut.isPasswordRecovery)
    }
}

private extension SessionManager {
    func refreshSessionForCancellationTest() async {
        await updatePassword("ignored")
        XCTAssertNil(semanticError)
    }
}
