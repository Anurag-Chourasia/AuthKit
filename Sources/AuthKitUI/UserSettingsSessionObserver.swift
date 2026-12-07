import SwiftUI
import AuthKit

struct UserSettingsSessionObserver<Content: View>: View {
    @ObservedObject var session: SessionManager
    let onDismissSheet: () -> Void
    let content: (AuthUser?, Bool) -> Content

    var body: some View {
        let currentUser: AuthUser?
        if case .authenticated(let u) = session.state { currentUser = u } else { currentUser = nil }
        return content(currentUser, session.isLoading)
            .onAppear { Task { await session.refreshAndValidateSession() } }
            .onAuthValueChange(of: session.isPasswordRecovery) { recovering in
                if recovering { onDismissSheet() }
            }
            .onAuthValueChange(of: session.state) { newState in
                if newState == .unauthenticated { onDismissSheet() }
            }
    }
}

extension UserSettingsSheet {
    var resolvedAboutConfiguration: UserSettingsAboutConfiguration? {
        guard let c = aboutConfiguration else { return nil }
        guard DeveloperContent.self != EmptyView.self, developerContent != nil else { return c }
        return UserSettingsAboutConfiguration(
            appName: c.appName, version: c.version, build: c.build,
            disclaimerTitle: c.disclaimerTitle, disclaimerText: c.disclaimerText,
            developerProfileTitle: c.developerProfileTitle, githubReadmeURL: c.githubReadmeURL,
            onOpenDeveloperProfile: { showingDeveloperProfile = true }
        )
    }
}
