import SwiftUI
import XCTest
import AuthKit
import LocalizationKit
@testable import AuthKitUI

private actor UIFlowBackend: AuthBackend {
    var user: AuthUser?
    var verifyShouldFail = false
    var updateShouldFail = false
    var resetLinkCount = 0

    init(user: AuthUser? = nil) { self.user = user }
    func setVerifyShouldFail(_ v: Bool) { verifyShouldFail = v }
    func setUpdateShouldFail(_ v: Bool) { updateShouldFail = v }

    func signIn(email: String, password: String) async throws -> AuthUser {
        let u = AuthUser(id: UUID(), email: email)
        user = u
        return u
    }
    func signUp(email: String, password: String) async throws -> Bool { true }
    func currentUser() async throws -> AuthUser? { user }
    func refreshSession() async throws {}
    func events() async -> AsyncStream<AuthSessionEvent> { AsyncStream { $0.finish() } }
    func requestPasswordReset(email: String, redirectTo: URL) async throws { resetLinkCount += 1 }
    func requestPasswordReset(email: String) async throws { resetLinkCount += 1 }
    func verifyCurrentPassword(_ password: String) async throws {
        if verifyShouldFail { throw AuthBackendError.invalidCurrentPassword }
    }
    func updatePassword(_ password: String) async throws {
        if updateShouldFail { throw URLError(.notConnectedToInternet) }
    }
    func updateProfile(email: String?, firstName: String?, lastName: String?, phone: String?) async throws -> AuthUser {
        let updated = AuthUser(
            id: user?.id ?? UUID(),
            email: email ?? user?.email,
            firstName: firstName ?? user?.firstName,
            lastName: lastName ?? user?.lastName,
            phone: phone ?? user?.phone,
            provider: user?.provider
        )
        user = updated
        return updated
    }
    func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        AuthUser(id: UUID(), email: nil)
    }
    func handleCallback(_ url: URL) async throws -> AuthUser {
        let u = user ?? AuthUser(id: UUID(), email: "cb@example.com")
        user = u
        return u
    }
    func signOut() async throws { user = nil }
    func deleteAccount() async throws { user = nil }
}

@MainActor
final class AuthFlowUITests: XCTestCase {
    func testChangePasswordSheetStagedVerificationAndThreeStrikeResetLink() async throws {
        var verifyCalls = 0
        var resetCalls = 0
        var updatedPassword = ""
        var dismissed = false

        let sheet = ChangePasswordSheet(
            destination: "user@example.com",
            onSendResetLink: { resetCalls += 1 },
            onVerifyCurrentPassword: { pwd in
                verifyCalls += 1
                if pwd == "wrong" { throw AuthBackendError.invalidCurrentPassword }
            },
            onUpdatePassword: { updatedPassword = $0 },
            onDismiss: { dismissed = true }
        )

        XCTAssertNotNil(sheet.body)
        XCTAssertNotNil(sheet.onVerifyCurrentPassword)
        XCTAssertNotNil(sheet.onSendResetLink)
        XCTAssertNotNil(sheet.onUpdatePassword)

        for _ in 0..<3 {
            do {
                try await sheet.onVerifyCurrentPassword?("wrong")
                XCTFail("Expected invalidCurrentPassword")
            } catch AuthBackendError.invalidCurrentPassword {}
        }
        XCTAssertEqual(verifyCalls, 3)

        try await sheet.onSendResetLink?()
        XCTAssertEqual(resetCalls, 1)

        try await sheet.onVerifyCurrentPassword?("correct")
        try await sheet.onUpdatePassword?("NewStrongPass123!")
        XCTAssertEqual(updatedPassword, "NewStrongPass123!")
        sheet.onDismiss()
        XCTAssertTrue(dismissed)

        let msg = ChangePasswordSheet.resolveErrorMessage(
            URLError(.notConnectedToInternet),
            localizer: DefaultAuthLocalizer(),
            fallback: \CommonStrings.errorGeneric
        )
        XCTAssertEqual(msg, DefaultAuthLocalizer().string(\CommonStrings.errorsNetworkUnreachable))
    }

    func testUserSettingsSheetSessionWiresThrowingAndAsyncCallbacks() async throws {
        let user = AuthUser(id: UUID(), email: "u@example.com", firstName: "Jane", lastName: "Doe", phone: "+1555")
        let backend = UIFlowBackend(user: user)
        let session = SessionManager(authService: AuthService(backend: backend))
        await session.restoreSession()

        var dismissed = false
        let sheet = UserSettingsSheet(session: session, onDismiss: { dismissed = true })
        XCTAssertNotNil(sheet.body)
        XCTAssertNotNil(sheet.onSaveProfileAsync)
        XCTAssertNotNil(sheet.onVerifyCurrentPassword)
        XCTAssertNotNil(sheet.onSendOTP)
        XCTAssertNotNil(sheet.onUpdatePassword)

        try await sheet.onSaveProfileAsync?(nil, "Updated", "User", "+1888")
        if case .authenticated(let saved) = session.state {
            XCTAssertEqual(saved.firstName, "Updated")
            XCTAssertEqual(saved.phone, "+1888")
        } else {
            XCTFail("Expected updated authenticated user")
        }

        await backend.setVerifyShouldFail(true)
        do {
            try await sheet.onVerifyCurrentPassword?("bad")
            XCTFail("Expected verification failure")
        } catch {}

        try await sheet.onSendOTP?()
        let resetCount = await backend.resetLinkCount
        XCTAssertEqual(resetCount, 1)

        await backend.setUpdateShouldFail(true)
        do {
            try await sheet.onUpdatePassword?("NewPassword123!")
            XCTFail("Expected update failure to throw")
        } catch {}

        await backend.setUpdateShouldFail(false)
        try await sheet.onUpdatePassword?("NewPassword123!")
        if case .authenticated(let stillAuthed) = session.state {
            XCTAssertEqual(stillAuthed.firstName, "Updated")
        } else {
            XCTFail("Expected in-app password change to keep user authenticated")
        }
        XCTAssertEqual(session.semanticNotice, .passwordUpdated)
        sheet.onDismiss()
        XCTAssertTrue(dismissed)
    }

    func testProfileSectionAsyncInitializerAndAppAuthGatePendingCallbackBinding() throws {
        let user = AuthUser(id: UUID(), email: "p@example.com", firstName: "A", lastName: "B")
        let section = UserSettingsProfileSection(user: user, onSaveProfileAsync: { _, _, _, _ in })
        XCTAssertNotNil(section.body)
        XCTAssertNotNil(section.onSaveProfileAsync)

        let callback = try XCTUnwrap(URL(string: "test-auth://auth/callback"))
        let config = AppAuthConfiguration(
            projectURL: URL(string: "https://example.supabase.co")!,
            publishableKey: "fixture",
            callbackURL: callback,
            storageKey: "fixture.ui"
        )
        var pending: URL? = URL(string: "test-auth://auth/callback?code=123")
        let binding = Binding(get: { pending }, set: { pending = $0 })
        let gate = AppAuthGate(
            brand: .myTV,
            configuration: config,
            backendFactory: { _ in UIFlowBackend() },
            pendingCallbackURL: binding
        ) { authed, _ in
            Text(authed.id.uuidString)
        }
        XCTAssertNotNil(gate.body)
    }

    func testChangePasswordSubViewsRenderInAllSteps() {
        let localizer = DefaultAuthLocalizer()
        let verifyView = ChangePasswordVerifyStepView(
            localizer: localizer,
            currentPassword: .constant("pass"),
            isSubmitting: false,
            errorMessage: "Incorrect current password.",
            onVerify: {}
        )
        XCTAssertNotNil(verifyView.body)

        let resetView = ChangePasswordResetSection(
            localizer: localizer,
            destination: "user@example.com",
            isSending: false,
            resetLinkSent: false,
            onSendResetLink: {}
        )
        XCTAssertNotNil(resetView.body)

        let sentView = ChangePasswordResetSection(
            localizer: localizer,
            destination: "user@example.com",
            isSending: false,
            resetLinkSent: true,
            onSendResetLink: {}
        )
        XCTAssertNotNil(sentView.body)

        let newPassView = ChangePasswordNewPasswordStepView(
            localizer: localizer,
            newPassword: .constant("NewPass123!"),
            confirmPassword: .constant("NewPass123!"),
            isSubmitting: false,
            errorMessage: "Network error",
            onSubmit: {}
        )
        XCTAssertNotNil(newPassView.body)
    }
}
