import SwiftUI
import DesignTokensKit
import LocalizationKit

struct ChangePasswordResetSection: View {
    let localizer: any AuthLocalizing
    let destination: String?
    let isSending: Bool
    let resetLinkSent: Bool
    let onSendResetLink: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: \.eight) {
                Text(localizer.string(\CommonStrings.authInstructionTooManyPasswordAttempts))
                    .font(\.subheadline)
                    .foregroundStyle(\.secondary)
                if resetLinkSent {
                    Text(localizer.string(\CommonStrings.authNoticePasswordResetSent))
                        .font(\.subheadline)
                        .foregroundStyle(\.green)
                    Text(localizer.string(\CommonStrings.authInstructionResetEmailSent))
                        .font(\.caption)
                        .foregroundStyle(\.secondary)
                } else {
                    Button(action: onSendResetLink) {
                        HStack {
                            if isSending { ProgressView().controlSize(.small) }
                            Text(localizer.string(\CommonStrings.authButtonSendResetLink))
                                .font(\.headline)
                        }
                    }
                    .disabled(isSending)
                    .accessibilityIdentifier("auth_send_reset_link")
                }
            }
            .padding(.vertical, \.four)
        } footer: {
            if let destination, !destination.isEmpty {
                Text(destination).font(\.caption).foregroundStyle(\.secondary)
            }
        }
    }
}
