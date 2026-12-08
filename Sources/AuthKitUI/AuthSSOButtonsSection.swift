import SwiftUI
import AuthKit
import DesignTokensKit
import LocalizationKit

/// Renders "Continue with <AppName>" buttons for installed and actively signed-in sibling apps.
struct AuthSSOButtonsSection: View {
    let apps: [EcosystemAppID]
    let isLoading: Bool
    let palette: BrandPalette
    var localizer: any AuthLocalizing = DefaultAuthLocalizer()
    let onSelect: (EcosystemAppID) -> Void
    @ScaledMetric(relativeTo: .body) private var iconSize = 20

    var body: some View {
        VStack(spacing: \.twelve) {
            ForEach(apps, id: \.self) { app in
                Button {
                    onSelect(app)
                } label: {
                    HStack(spacing: \.twelve) {
                        Image(symbolKeyPath(for: app))
                            .resizable()
                            .scaledToFit()
                            .frame(width: iconSize, height: iconSize)
                            .foregroundStyle(palette.authAction)
                            .accessibilityHidden(true)
                        Text(buttonTitle(for: app))
                            .font(.body.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        Color.clear
                            .frame(width: iconSize, height: iconSize)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, \.sixteen)
                    .padding(.vertical, \.twelve)
                    .frame(minHeight: \.touchTargetSpacious)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(\.primary)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: \.cardRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: \.cardRadius)
                        .strokeBorder(Color.primary.opacity(\.p0_18), lineWidth: StrokeWidth.one)
                }
                .opacity(isLoading ? \.p0_5 : \.p1_0)
                .disabled(isLoading)
                .accessibilityIdentifier("auth_sso_\(app.rawValue)")
            }
        }
    }

    func buttonTitle(for app: EcosystemAppID) -> String {
        String(format: localizer.string(\CommonStrings.authSsoContinueWith), app.displayName)
    }

    private func symbolKeyPath(for app: EcosystemAppID) -> KeyPath<SymbolTheme, AppSymbol> {
        switch app {
        case .myTV: return \.tv
        case .showBook: return \.bookClosed
        case .motivationDaily: return \.quoteOpening
        }
    }
}
