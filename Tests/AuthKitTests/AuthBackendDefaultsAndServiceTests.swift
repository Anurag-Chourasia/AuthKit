import Foundation
import XCTest
@testable import AuthKit

private actor MinimalDefaultAuthBackend: AuthBackend {
    var activeUser: AuthUser?
    var updatedPassword: String?

    init(activeUser: AuthUser? = nil) {
        self.activeUser = activeUser
    }

    func signIn(email: String, password: String) async throws -> AuthUser {
        let user = AuthUser(id: UUID(), email: email)
        activeUser = user
        return user
    }

    func signUp(email: String, password: String) async throws -> Bool { true }
    func currentUser() async throws -> AuthUser? { activeUser }
    func refreshSession() async throws {}
    func events() async -> AsyncStream<AuthSessionEvent> { AsyncStream { $0.finish() } }
    func requestPasswordReset(email: String, redirectTo: URL) async throws {}
    func updatePassword(_ password: String) async throws { updatedPassword = password }
    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        AuthUser(id: UUID(), email: nil, provider: provider.rawValue)
    }
    func handleCallback(_ url: URL) async throws -> AuthUser { AuthUser(id: UUID(), email: nil) }
    func signOut() async throws { activeUser = nil }
    func deleteAccount() async throws { activeUser = nil }
}

private actor SpyAuthBackend: AuthBackend {
    var recordedCalls: [String] = []
    let defaultUser = AuthUser(
        id: UUID(),
        email: "spy@example.com",
        firstName: "Spy",
        lastName: "User",
        phone: "+15550001"
    )

    func signIn(email: String, password: String) async throws -> AuthUser {
        recordedCalls.append("signIn:\(email)")
        return defaultUser
    }

    func signUp(email: String, password: String) async throws -> Bool {
        recordedCalls.append("signUp:\(email)")
        return true
    }

    func currentUser() async throws -> AuthUser? {
        recordedCalls.append("currentUser")
        return defaultUser
    }

    func refreshSession() async throws {
        recordedCalls.append("refreshSession")
    }

    func events() async -> AsyncStream<AuthSessionEvent> {
        recordedCalls.append("events")
        return AsyncStream { continuation in
            continuation.yield(AuthSessionEvent(user: defaultUser))
            continuation.finish()
        }
    }

    func requestPasswordReset(email: String, redirectTo: URL) async throws {
        recordedCalls.append("requestPasswordResetWithRedirect:\(email):\(redirectTo.absoluteString)")
    }

    func requestPasswordReset(email: String) async throws {
        recordedCalls.append("requestPasswordReset:\(email)")
    }

    func updatePassword(_ password: String) async throws {
        recordedCalls.append("updatePassword:\(password)")
    }

    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        recordedCalls.append("signInProvider:\(provider.rawValue)")
        return AuthUser(id: UUID(), email: nil, provider: provider.rawValue)
    }

    func handleCallback(_ url: URL) async throws -> AuthUser {
        recordedCalls.append("handleCallback:\(url.absoluteString)")
        return defaultUser
    }

    func signOut() async throws {
        recordedCalls.append("signOut")
    }

    func deleteAccount() async throws {
        recordedCalls.append("deleteAccount")
    }

    func updateProfile(
        email: String?,
        firstName: String?,
        lastName: String?,
        phone: String?
    ) async throws -> AuthUser {
        recordedCalls.append("updateProfile:\(email ?? "nil"):\(firstName ?? "nil"):\(lastName ?? "nil")")
        return AuthUser(
            id: defaultUser.id,
            email: email ?? defaultUser.email,
            firstName: firstName ?? defaultUser.firstName,
            lastName: lastName ?? defaultUser.lastName,
            phone: phone ?? defaultUser.phone
        )
    }

    func sendPasswordResetOTP(email: String?, phone: String?) async throws {
        recordedCalls.append("sendPasswordResetOTP:\(email ?? "nil"):\(phone ?? "nil")")
    }

    func verifyPasswordResetOTP(email: String?, phone: String?, token: String) async throws {
        recordedCalls.append("verifyPasswordResetOTP:\(email ?? "nil"):\(phone ?? "nil"):\(token)")
    }

    func changePassword(currentPassword: String, newPassword: String, otpCode: String) async throws {
        recordedCalls.append("changePasswordWithOTP:\(otpCode)")
    }

    func changePassword(currentPassword: String, newPassword: String) async throws {
        recordedCalls.append("changePassword")
    }
    func verifyCurrentPassword(_ password: String) async throws {
        recordedCalls.append("verifyCurrentPassword:\(password)")
    }

    func signOutGlobal() async throws {
        recordedCalls.append("signOutGlobal")
    }

    func validateSession() async throws -> AuthUser? {
        recordedCalls.append("validateSession")
        return defaultUser
    }
}

final class AuthBackendDefaultsAndServiceTests: XCTestCase {
    func testAuthBackendDefaultExtensionImplementations() async throws {
        let noUserBackend = MinimalDefaultAuthBackend(activeUser: nil)
        try await noUserBackend.requestPasswordReset(email: "test@example.com")
        try await noUserBackend.sendPasswordResetOTP(email: "test@example.com", phone: nil)
        try await noUserBackend.verifyPasswordResetOTP(email: "test@example.com", phone: nil, token: "123456")

        do {
            _ = try await noUserBackend.updateProfile(firstName: "A", lastName: "B", phone: nil)
            XCTFail("Expected updateProfile without active user to throw")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "AuthKit")
            XCTAssertEqual(error.code, -1)
        }

        let existing = AuthUser(
            id: UUID(),
            email: "old@example.com",
            firstName: "Old",
            lastName: "Name",
            phone: "+10000000"
        )
        let activeBackend = MinimalDefaultAuthBackend(activeUser: existing)

        let preserved = try await activeBackend.updateProfile(firstName: nil, lastName: nil, phone: nil)
        XCTAssertEqual(preserved.email, "old@example.com")
        XCTAssertEqual(preserved.firstName, "Old")
        XCTAssertEqual(preserved.lastName, "Name")
        XCTAssertEqual(preserved.phone, "+10000000")

        let updated = try await activeBackend.updateProfile(
            email: "new@example.com",
            firstName: "New",
            lastName: "Person",
            phone: "+19999999"
        )
        XCTAssertEqual(updated.email, "new@example.com")
        XCTAssertEqual(updated.firstName, "New")
        XCTAssertEqual(updated.lastName, "Person")
        XCTAssertEqual(updated.phone, "+19999999")

        try await activeBackend.changePassword(currentPassword: "old", newPassword: "next-password")
        let pwd1 = await activeBackend.updatedPassword
        XCTAssertEqual(pwd1, "next-password")

        try await activeBackend.changePassword(
            currentPassword: "old",
            newPassword: "otp-password",
            otpCode: "654321"
        )
        let pwd2 = await activeBackend.updatedPassword
        XCTAssertEqual(pwd2, "otp-password")

        try await activeBackend.verifyCurrentPassword("old")
        let validated = try await activeBackend.validateSession()
        XCTAssertEqual(validated?.email, "old@example.com")
        try await activeBackend.signOutGlobal()
        let afterGlobalSignOut = try await activeBackend.currentUser()
        XCTAssertNil(afterGlobalSignOut)

        try await activeBackend.signOutOthers()
        let snap = try await activeBackend.currentSessionSnapshot()
        XCTAssertNil(snap)
        do {
            _ = try await activeBackend.signInWithSSOTicket(
                SSOHandoffTicket(
                    nonce: "n", state: "s", sourceAppID: .myTV, targetAppID: .showBook,
                    userID: UUID(), accessToken: "a", refreshToken: "r",
                    expiresAt: Date().addingTimeInterval(60)
                )
            )
            XCTFail("Expected default signInWithSSOTicket to throw")
        } catch SSOError.sourceUnavailable {}

        XCTAssertEqual(AuthBackendError.invalidCurrentPassword.localizedDescription, "errors.invalid_current_password")
        XCTAssertEqual(
            AuthBackendError.resetLinkInvalidOrExpired(message: "expired").localizedDescription,
            "errors.reset_link_expired"
        )
        XCTAssertEqual(AuthBackendError.sessionRevoked.localizedDescription, "errors.session_expired")
        XCTAssertEqual(AuthBackendError.missingEmail.localizedDescription, "errors.generic")
    }

    func testAuthServiceForwardsAllMethodsToBackend() async throws {
        let spy = SpyAuthBackend()
        let service = AuthService(backend: spy)
        let redirect = try XCTUnwrap(URL(string: "test-auth://callback"))

        let stream = await service.events()
        var streamedUsers: [AuthUser?] = []
        for await event in stream {
            streamedUsers.append(event.user)
        }
        XCTAssertEqual(streamedUsers.count, 1)

        try await service.requestPasswordReset(email: "a@example.com", redirectTo: redirect)
        try await service.requestPasswordReset(email: "b@example.com")
        try await service.updatePassword("new-pass")
        try await service.sendPasswordResetOTP(email: "a@example.com", phone: "+123")
        try await service.verifyPasswordResetOTP(email: "a@example.com", phone: "+123", token: "999")
        try await service.changePassword(currentPassword: "c", newPassword: "n", otpCode: "111")
        try await service.changePassword(currentPassword: "c", newPassword: "n")
        _ = try await service.signIn(provider: .github, redirectTo: redirect)
        _ = try await service.handleCallback(redirect)
        try await service.deleteAccount()
        let p1 = try await service.updateProfile(
            email: "u@example.com",
            firstName: "First",
            lastName: "Last",
            phone: "+1555"
        )
        let p2 = try await service.updateProfile(firstName: "Only", lastName: nil, phone: nil)
        try await service.verifyCurrentPassword("pwd")
        let validated = try await service.validateSession()
        try await service.signOutGlobal()
        try await service.signOutOthers()
        _ = try await service.currentSessionSnapshot()
        _ = try? await service.signInWithSSOTicket(
            SSOHandoffTicket(
                nonce: "n", state: "s", sourceAppID: .myTV, targetAppID: .showBook,
                userID: UUID(), accessToken: "a", refreshToken: "r",
                expiresAt: Date().addingTimeInterval(60)
            )
        )

        XCTAssertEqual(p1.email, "u@example.com")
        XCTAssertEqual(p2.firstName, "Only")
        XCTAssertEqual(validated?.email, "spy@example.com")

        let calls = await spy.recordedCalls
        XCTAssertTrue(calls.contains("events"))
        XCTAssertTrue(calls.contains("requestPasswordResetWithRedirect:a@example.com:test-auth://callback"))
        XCTAssertTrue(calls.contains("requestPasswordReset:b@example.com"))
        XCTAssertTrue(calls.contains("updatePassword:new-pass"))
        XCTAssertTrue(calls.contains("sendPasswordResetOTP:a@example.com:+123"))
        XCTAssertTrue(calls.contains("verifyPasswordResetOTP:a@example.com:+123:999"))
        XCTAssertTrue(calls.contains("changePasswordWithOTP:111"))
        XCTAssertTrue(calls.contains("changePassword"))
        XCTAssertTrue(calls.contains("signInProvider:github"))
        XCTAssertTrue(calls.contains("handleCallback:test-auth://callback"))
        XCTAssertTrue(calls.contains("deleteAccount"))
        XCTAssertTrue(calls.contains("updateProfile:u@example.com:First:Last"))
        XCTAssertTrue(calls.contains("updateProfile:nil:Only:nil"))
        XCTAssertTrue(calls.contains("verifyCurrentPassword:pwd"))
        XCTAssertTrue(calls.contains("validateSession"))
        XCTAssertTrue(calls.contains("signOutGlobal"))
    }
}
