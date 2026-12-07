import SwiftUI
import DesignTokensKit
import LocalizationKit

struct ChangePasswordNewPasswordStepView: View {
    let localizer: any AuthLocalizing
    @Binding var newPassword: String
    @Binding var confirmPassword: String
    let isSubmitting: Bool
    let errorMessage: String?
    let onSubmit: () -> Void

    private var isValid: Bool {
        newPassword.count >= 8 && newPassword == confirmPassword
    }

    var body: some View {
        Section {
            AuthSecureInputField(
                localizer.string(\CommonStrings.authFieldNewPassword),
                text: $newPassword
            )
            .accessibilityIdentifier("auth_new_password")
            AuthSecureInputField(
                localizer.string(\CommonStrings.authFieldConfirmPassword),
                text: $confirmPassword
            )
            .accessibilityIdentifier("auth_confirm_new_password")
        } footer: {
            Text(localizer.string(\CommonStrings.authInstructionPasswordRequirements))
        }
        if let errorMessage {
            Section {
                Text(errorMessage)
                    .foregroundStyle(\.red)
                    .font(\.caption)
                    .accessibilityIdentifier("auth_change_password_error")
            }
        }
        Section {
            Button(action: onSubmit) {
                HStack {
                    Spacer()
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Text(localizer.string(\CommonStrings.authButtonUpdatePassword))
                            .font(\.headline)
                            .fontWeight(.semibold)
                    }
                    Spacer()
                }
                .frame(minHeight: \.touchTargetSpacious)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(\.onAction)
            .background(\.action)
            .cornerRadius(\.cardRadius)
            .opacity(!isValid || isSubmitting ? \.p0_4 : \.p1_0)
            .disabled(!isValid || isSubmitting)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("auth_update_password_submit")
        }
    }
}
