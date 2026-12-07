import SwiftUI
import AuthKit
import DesignTokensKit
import LocalizationKit

struct UserSettingsProfileHeader: View {
    let user: AuthUser?
    let displayName: String
    let displayEmail: String
    let localizer: any AuthLocalizing

    var body: some View {
        HStack(spacing: \.twelve) {
            Image(\.personCropCircle).foregroundStyle(\.secondary)
            VStack(alignment: .leading, spacing: \.two) {
                Text(displayName)
                    .font(\.headline)
                    .foregroundStyle(user != nil ? \.primary : \.secondary)
                Text(displayEmail.isEmpty ? localizer.string(\CommonStrings.accountTitle) : displayEmail)
                    .font(\.subheadline)
                    .foregroundStyle(\.secondary)
            }
        }
        .padding(.vertical, \.two)
    }
}

struct UserSettingsProfileFieldRow: View {
    let title: KeyPath<CommonStrings, String>
    let symbol: KeyPath<SymbolTheme, AppSymbol>
    @Binding var text: String
    let localizer: any AuthLocalizing
    var isEmail: Bool = false
    var isPhone: Bool = false

    var body: some View {
        HStack {
            Label(localizer.string(title), symbol).foregroundStyle(\.secondary)
            Spacer()
            TextField(localizer.string(title), text: $text)
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                .keyboardType(isEmail ? .emailAddress : (isPhone ? .phonePad : .default))
                .textInputAutocapitalization(isEmail ? .never : .words)
                #endif
                .autocorrectionDisabled(isEmail || isPhone)
        }
    }
}

struct UserSettingsProfileSaveRow: View {
    let localizer: any AuthLocalizing
    let isSaving: Bool
    let saveSuccess: Bool
    let canSave: Bool
    let errorMessage: String?
    let onSave: () -> Void

    var body: some View {
        if let errorMessage {
            Text(errorMessage)
                .foregroundStyle(\.red)
                .font(\.caption)
        }
        if saveSuccess {
            Label(localizer.string(\CommonStrings.authStatusProfileSaved), \.checkmarkCircleFill)
                .foregroundStyle(\.green)
                .font(\.subheadline)
        }
        if canSave {
            Button(action: onSave) {
                HStack {
                    if isSaving { ProgressView().controlSize(.small) }
                    Label(localizer.string(\CommonStrings.authButtonSaveProfile), \.checkmark)
                }
            }
            .disabled(isSaving)
        }
    }
}
