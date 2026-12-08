import SwiftUI
import AuthKit
import DesignTokensKit
import LocalizationKit
import UIComponentsKit

/// Explicit confirmation prompt displayed by the source app before issuing a Cross-App SSO handoff ticket.
struct SSOAuthorizeSheet: View {
    let request: SSOAuthorizationRequest
    let sourceAppName: String
    let userEmail: String
    let localizer: any AuthLocalizing
    let palette: BrandPalette
    let isSubmitting: Bool
    let onContinue: () -> Void
    let onCancel: () -> Void

    var titleText: String {
        String(format: localizer.string(\CommonStrings.authSsoConfirmTitle), request.caller.displayName)
    }

    var messageText: String {
        String(
            format: localizer.string(\CommonStrings.authSsoConfirmMessage),
            request.caller.displayName,
            sourceAppName,
            userEmail
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: \.twenty) {
                Image(\.personCropCircle)
                    .font(.largeTitle)
                    .foregroundStyle(palette.authAction)
                    .accessibilityHidden(true)

                Text(titleText)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(messageText)
                    .font(.body)
                    .foregroundStyle(\.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: \.twelve) {
                    Button(action: onContinue) {
                        Text(localizer.string(\CommonStrings.authSsoConfirmAction))
                            .font(.headline)
                            .frame(minHeight: \.touchTargetSpacious)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.authOnAction)
                    .background(palette.authAction, in: RoundedRectangle(cornerRadius: \.cardRadius))
                    .disabled(isSubmitting)
                    .accessibilityIdentifier("auth_sso_confirm_continue")

                    Button(localizer.string(\CommonStrings.cancel), role: .cancel, action: onCancel)
                        .frame(minHeight: \.touchTargetSpacious)
                        .disabled(isSubmitting)
                        .accessibilityIdentifier("auth_sso_confirm_cancel")
                }
            }
            .padding(\.twenty)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(\.background)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localizer.string(\CommonStrings.cancel), action: onCancel)
                        .disabled(isSubmitting)
                }
            }
        }
        .environment(\.layoutDirection, localizer.isRightToLeft ? .rightToLeft : .leftToRight)
        .applyModalSheetStyle()
    }
}
