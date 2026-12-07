import Foundation
import AuthKit
import LocalizationKit

extension UserSettingsProfileSection {
    func syncFields(from user: AuthUser) {
        isSyncingFromUser = true
        email = user.email ?? ""
        firstName = user.firstName ?? ""
        lastName = user.lastName ?? ""
        phone = user.phone ?? ""
        hasEdits = false
        Task { @MainActor in isSyncingFromUser = false }
    }

    func saveChanges() {
        guard !isSaving else { return }
        let cleanEmail = email.trimmingCharacters(in: .whitespaces)
        let cleanFirst = firstName.trimmingCharacters(in: .whitespaces)
        let cleanLast = lastName.trimmingCharacters(in: .whitespaces)
        let cleanPhone = phone.trimmingCharacters(in: .whitespaces)
        let emailArg = cleanEmail != (user?.email ?? "") && !cleanEmail.isEmpty ? cleanEmail : nil
        if let onSaveProfileAsync {
            isSaving = true
            saveErrorMessage = nil
            saveSuccess = false
            Task { @MainActor in
                do {
                    try await onSaveProfileAsync(emailArg, cleanFirst, cleanLast, cleanPhone)
                    isSaving = false
                    hasEdits = false
                    saveSuccess = true
                    try? await Task.sleep(for: .seconds(2))
                    saveSuccess = false
                } catch {
                    isSaving = false
                    saveErrorMessage = ChangePasswordSheet.resolveErrorMessage(
                        error,
                        localizer: localizer,
                        fallback: \CommonStrings.errorGeneric
                    )
                }
            }
        } else {
            onSaveProfile?(emailArg, cleanFirst, cleanLast, cleanPhone)
            hasEdits = false
            saveSuccess = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                saveSuccess = false
            }
        }
    }
}
