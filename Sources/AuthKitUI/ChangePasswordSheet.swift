import SwiftUI
import AuthKit
import UIComponentsKit
import DesignTokensKit
import LocalizationKit

/// Modal sheet for authenticated user password change.
public struct ChangePasswordSheet: View {
    enum Step { case verifyCurrent, enterNew }
    public let localizer: any AuthLocalizing
    public let destination: String?
    public let onVerifyCurrentPassword: ((String) async throws -> Void)?
    public let onSendResetLink: (() async throws -> Void)?
    public let onChangePassword: ((String, String) async throws -> Void)?
    public let onUpdatePassword: ((String) async throws -> Void)?
    public let onDismiss: () -> Void
    @State var step: Step
    @State var currentPassword = ""
    @State var newPassword = ""
    @State var confirmPassword = ""
    @State var isSubmitting = false
    @State var failedAttempts = 0
    @State var isSendingReset = false
    @State var resetLinkSent = false
    @State var errorMessage: String?

    public init(
        localizer: (any AuthLocalizing)? = nil, destination: String? = nil,
        onSendResetLink: (() async throws -> Void)? = nil,
        onVerifyCurrentPassword: ((String) async throws -> Void)? = nil,
        onChangePassword: ((String, String) async throws -> Void)? = nil,
        onUpdatePassword: ((String) async throws -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.localizer = localizer ?? DefaultAuthLocalizer(); self.destination = destination
        self.onSendResetLink = onSendResetLink; self.onVerifyCurrentPassword = onVerifyCurrentPassword
        self.onChangePassword = onChangePassword; self.onUpdatePassword = onUpdatePassword
        self.onDismiss = onDismiss
        _step = State(initialValue: (onVerifyCurrentPassword != nil || onChangePassword != nil)
            ? .verifyCurrent : .enterNew)
    }

    public init(
        localizer: (any AuthLocalizing)? = nil, destination: String? = nil,
        onSendOTP: (() async throws -> Void)?,
        onChangePassword: ((String, String, String) async throws -> Void)?,
        onUpdatePassword: ((String) async throws -> Void)? = nil,
        onVerifyCurrentPassword: ((String) async throws -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            localizer: localizer, destination: destination, onSendResetLink: onSendOTP,
            onVerifyCurrentPassword: onVerifyCurrentPassword,
            onChangePassword: onChangePassword.map { cb in { c, n in try await cb(c, n, "") } },
            onUpdatePassword: onUpdatePassword, onDismiss: onDismiss
        )
    }

    public var body: some View {
        NavigationStack {
            Form {
                if step == .verifyCurrent {
                    ChangePasswordVerifyStepView(
                        localizer: localizer, currentPassword: $currentPassword,
                        isSubmitting: isSubmitting, errorMessage: errorMessage, onVerify: verifyCurrent
                    )
                    if failedAttempts >= 3, onSendResetLink != nil {
                        ChangePasswordResetSection(
                            localizer: localizer, destination: destination, isSending: isSendingReset,
                            resetLinkSent: resetLinkSent, onSendResetLink: sendResetLink
                        )
                    }
                } else {
                    ChangePasswordNewPasswordStepView(
                        localizer: localizer, newPassword: $newPassword, confirmPassword: $confirmPassword,
                        isSubmitting: isSubmitting, errorMessage: errorMessage, onSubmit: submitPassword
                    )
                }
            }
            .scrollContentBackground(.hidden).background(\.background)
            .navigationTitle(localizer.string(\CommonStrings.authTitleChangePassword))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline).toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(BrandPalette.current.background, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localizer.string(\CommonStrings.cancel), action: onDismiss)
                }
            }
        }.background(\.background).applyModalSheetStyle()
    }
}
