import SwiftUI
import AuthKit
import DesignTokensKit
import LocalizationKit

/// Profile information section for UserSettingsView displaying name, email, and phone.
public struct UserSettingsProfileSection: View {
    public let user: AuthUser?; public let localizer: any AuthLocalizing
    public let onSaveProfile: ((_ email: String?, _ firstName: String?, _ lastName: String?, _ phone: String?) -> Void)?
    public let onSaveProfileAsync: (
        (_ email: String?, _ firstName: String?, _ lastName: String?, _ phone: String?) async throws -> Void
    )?
    @State var email = ""; @State var firstName = ""; @State var lastName = ""; @State var phone = ""
    @State var hasEdits = false; @State var isSyncingFromUser = false; @State var isSaving = false
    @State var saveSuccess = false; @State var saveErrorMessage: String?

    public init(
        user: AuthUser?, localizer: (any AuthLocalizing)? = nil,
        onSaveProfile: ((_ email: String?, _ firstName: String?, _ lastName: String?, _ phone: String?) -> Void)? = nil
    ) {
        self.user = user; self.localizer = localizer ?? DefaultAuthLocalizer()
        self.onSaveProfile = onSaveProfile; self.onSaveProfileAsync = nil
        _email = State(initialValue: user?.email ?? ""); _firstName = State(initialValue: user?.firstName ?? "")
        _lastName = State(initialValue: user?.lastName ?? ""); _phone = State(initialValue: user?.phone ?? "")
    }

    public init(user: AuthUser?, localizer: (any AuthLocalizing)? = nil,
                onSaveProfile: ((_ first: String?, _ last: String?, _ phone: String?) -> Void)?) {
        self.init(user: user, localizer: localizer, onSaveProfile: onSaveProfile.map { cb in { cb($1, $2, $3) } })
    }

    public init(
        user: AuthUser?, localizer: (any AuthLocalizing)? = nil,
        onSaveProfileAsync: (
            (_ email: String?, _ firstName: String?, _ lastName: String?, _ phone: String?) async throws -> Void
        )?
    ) {
        self.user = user; self.localizer = localizer ?? DefaultAuthLocalizer()
        self.onSaveProfile = nil; self.onSaveProfileAsync = onSaveProfileAsync
        _email = State(initialValue: user?.email ?? ""); _firstName = State(initialValue: user?.firstName ?? "")
        _lastName = State(initialValue: user?.lastName ?? ""); _phone = State(initialValue: user?.phone ?? "")
    }

    private var isModified: Bool {
        email.trimmingCharacters(in: .whitespaces) != (user?.email ?? "").trimmingCharacters(in: .whitespaces) ||
        firstName.trimmingCharacters(in: .whitespaces) != (user?.firstName ?? "").trimmingCharacters(in: .whitespaces) ||
        lastName.trimmingCharacters(in: .whitespaces) != (user?.lastName ?? "").trimmingCharacters(in: .whitespaces) ||
        phone.trimmingCharacters(in: .whitespaces) != (user?.phone ?? "").trimmingCharacters(in: .whitespaces)
    }

    private var displayName: String {
        let parts = [firstName, lastName].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        if let name = user?.fullName, !name.isEmpty { return name }
        return email.isEmpty ? (user?.email ?? "") : email
    }

    public var body: some View {
        Section(localizer.string(\CommonStrings.authSectionProfile)) {
            UserSettingsProfileHeader(
                user: user, displayName: displayName,
                displayEmail: email.isEmpty ? (user?.email ?? "") : email, localizer: localizer
            )
            UserSettingsProfileFieldRow(
                title: \CommonStrings.authFieldEmail, symbol: \.envelope,
                text: $email, localizer: localizer, isEmail: true
            )
            UserSettingsProfileFieldRow(
                title: \CommonStrings.authFieldFirstName, symbol: \.person, text: $firstName, localizer: localizer
            )
            UserSettingsProfileFieldRow(
                title: \CommonStrings.authFieldLastName, symbol: \.person, text: $lastName, localizer: localizer
            )
            UserSettingsProfileFieldRow(
                title: \CommonStrings.authFieldPhoneOptional, symbol: \.phone,
                text: $phone, localizer: localizer, isPhone: true
            )
            UserSettingsProfileSaveRow(
                localizer: localizer, isSaving: isSaving, saveSuccess: saveSuccess,
                canSave: (hasEdits || isModified) && (onSaveProfileAsync != nil || onSaveProfile != nil),
                errorMessage: saveErrorMessage, onSave: saveChanges
            )
        }
        .onAuthValueChange(of: user) { newUser in
            guard let newUser, !hasEdits, !isModified else { return }
            syncFields(from: newUser)
        }
        .onAuthValueChange(of: email) { _ in if !isSyncingFromUser { hasEdits = true } }
        .onAuthValueChange(of: firstName) { _ in if !isSyncingFromUser { hasEdits = true } }
        .onAuthValueChange(of: lastName) { _ in if !isSyncingFromUser { hasEdits = true } }
        .onAuthValueChange(of: phone) { _ in if !isSyncingFromUser { hasEdits = true } }
    }
}
