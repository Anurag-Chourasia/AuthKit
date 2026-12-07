import Foundation
import AuthKit
import LocalizationKit

extension ChangePasswordSheet {
    func verifyCurrent() {
        guard !currentPassword.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task { @MainActor in
            do {
                if let onVerifyCurrentPassword {
                    try await onVerifyCurrentPassword(currentPassword)
                }
                isSubmitting = false
                step = .enterNew
            } catch {
                isSubmitting = false
                failedAttempts += 1
                errorMessage = Self.resolveErrorMessage(
                    error,
                    localizer: localizer,
                    fallback: \CommonStrings.errorsInvalidCurrentPassword
                )
            }
        }
    }

    func sendResetLink() {
        guard let onSendResetLink, !isSendingReset else { return }
        isSendingReset = true
        errorMessage = nil
        Task { @MainActor in
            do {
                try await onSendResetLink()
                isSendingReset = false
                resetLinkSent = true
            } catch {
                isSendingReset = false
                errorMessage = Self.resolveErrorMessage(
                    error,
                    localizer: localizer,
                    fallback: \CommonStrings.errorGeneric
                )
            }
        }
    }

    func submitPassword() {
        guard newPassword.count >= 8, newPassword == confirmPassword, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task { @MainActor in
            do {
                if onVerifyCurrentPassword != nil, let onUpdatePassword {
                    try await onUpdatePassword(newPassword)
                } else if let onChangePassword {
                    try await onChangePassword(currentPassword, newPassword)
                } else if let onUpdatePassword {
                    try await onUpdatePassword(newPassword)
                }
                isSubmitting = false
                onDismiss()
            } catch {
                isSubmitting = false
                errorMessage = Self.resolveErrorMessage(
                    error,
                    localizer: localizer,
                    fallback: \CommonStrings.errorGeneric
                )
            }
        }
    }

    static func resolveErrorMessage(
        _ error: Error,
        localizer: any AuthLocalizing,
        fallback: KeyPath<CommonStrings, String>
    ) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return localizer.string(\CommonStrings.errorsNetworkUnreachable)
            default:
                break
            }
        }
        let description = error.localizedDescription
        let translated = localizer.string(description)
        if translated != description {
            return translated
        }
        if error is AuthBackendError {
            return localizer.string(fallback)
        }
        return description.isEmpty ? localizer.string(fallback) : description
    }
}
