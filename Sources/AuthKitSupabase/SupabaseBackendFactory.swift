import Foundation
import AuthKit
import Supabase

/// SDK configuration stays inside the vendor adapter, outside the core and UI state machines.
public enum SupabaseBackendFactory {
    public static func make(
        projectURL: URL,
        publishableKey: String,
        callbackURL: URL,
        storageKey: String
    ) -> any AuthBackend {
        make(
            projectURL: projectURL,
            publishableKey: publishableKey,
            callbackURL: callbackURL,
            storageKey: storageKey,
            appID: nil,
            ssoAccessGroup: nil,
            ssoBroker: nil,
            sessionTimestampStore: nil
        )
    }

    public static func make(
        configuration: AppAuthConfiguration,
        ssoBroker: (any CrossAppSSOBroking)?,
        sessionTimestampStore: (any SessionTimestampStoring)?
    ) -> any AuthBackend {
        let resolvedBroker: (any CrossAppSSOBroking)?
        if let ssoBroker {
            resolvedBroker = ssoBroker
        } else if let group = configuration.ssoAccessGroup, !group.isEmpty {
            let store = KeychainCrossAppSSOStore(accessGroup: group)
            resolvedBroker = store.isAvailable ? store : nil
        } else {
            resolvedBroker = nil
        }
        return make(
            projectURL: configuration.projectURL,
            publishableKey: configuration.publishableKey,
            callbackURL: configuration.callbackURL,
            storageKey: configuration.storageKey,
            appID: configuration.appID,
            ssoAccessGroup: configuration.ssoAccessGroup,
            ssoBroker: resolvedBroker,
            sessionTimestampStore: sessionTimestampStore
        )
    }

    public static func make(configuration: AppAuthConfiguration) -> any AuthBackend {
        make(configuration: configuration, ssoBroker: nil, sessionTimestampStore: nil)
    }

    public static func make(
        projectURL: URL,
        publishableKey: String,
        callbackURL: URL,
        storageKey: String,
        appID: EcosystemAppID?,
        ssoAccessGroup: String?,
        ssoBroker: (any CrossAppSSOBroking)?,
        sessionTimestampStore: (any SessionTimestampStoring)?
    ) -> any AuthBackend {
        let timestampStore = sessionTimestampStore
            ?? UserDefaultsSessionTimestampStore(keyPrefix: "authkit.session_ts.\(storageKey)")
        let authOptions: SupabaseClientOptions.AuthOptions
        if let ssoBroker {
            let wrappedStorage = SharedLeaseAuthStorage(
                underlying: KeychainLocalStorage(),
                storageKey: storageKey,
                appID: appID,
                ssoBroker: ssoBroker,
                sessionTimestampStore: timestampStore
            )
            authOptions = .init(
                storage: wrappedStorage,
                redirectToURL: callbackURL,
                storageKey: storageKey,
                autoRefreshToken: false,
                emitLocalSessionAsInitialSession: true
            )
        } else {
            authOptions = .init(
                redirectToURL: callbackURL,
                storageKey: storageKey,
                emitLocalSessionAsInitialSession: true
            )
        }
        let manager = SupabaseManager(
            url: projectURL,
            publishableKey: publishableKey,
            authOptions: authOptions,
            appID: appID,
            ssoAccessGroup: ssoAccessGroup,
            ssoBroker: ssoBroker,
            sessionTimestampStore: timestampStore
        )
        return SupabaseAuthBackend(manager: manager)
    }
}
