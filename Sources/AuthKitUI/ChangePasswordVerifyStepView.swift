import SwiftUI
import DesignTokensKit
import LocalizationKit

struct ChangePasswordVerifyStepView: View {
    let localizer: any AuthLocalizing
    @Binding var currentPassword: String
    let isSubmitting: Bool
    let errorMessage: String?
    let onVerify: () -> Void

    var body: some View {
        Section {
            AuthSecureInputField(
                localizer.string(\CommonStrings.authFieldCurrentPassword),
                text: $currentPassword
            )
            .accessibilityIdentifier("auth_current_password")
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
            Button(action: onVerify) {
                HStack {
                    Spacer()
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Text(localizer.string(\CommonStrings.authButtonVerifyPassword))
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
            .opacity(currentPassword.isEmpty || isSubmitting ? \.p0_4 : \.p1_0)
            .disabled(currentPassword.isEmpty || isSubmitting)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("auth_verify_current_password")
        }
    }
}
