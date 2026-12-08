//
//  SupabaseManager.swift
//  AuthKit
//
//  Created by Anurag Chourasia on 31/10/26.
//

import Foundation
import AuthKit
import Supabase

public final class SupabaseManager: Sendable {

    public let url: URL
    public let publishableKey: String
    public let globalOptions: SupabaseClientOptions.GlobalOptions
    public let redirectToURL: URL?
    public let storageKey: String?
    public let appID: EcosystemAppID?
    public let ssoAccessGroup: String?
    public let ssoBroker: (any CrossAppSSOBroking)?
    public let sessionTimestampStore: (any SessionTimestampStoring)?
    public let localStorage: any AuthLocalStorage
    public let client: SupabaseClient

    public init(
        url: URL,
        publishableKey: String,
        authOptions: SupabaseClientOptions.AuthOptions = .init(),
        globalOptions: SupabaseClientOptions.GlobalOptions = .init(),
        appID: EcosystemAppID? = nil,
        ssoAccessGroup: String? = nil,
        ssoBroker: (any CrossAppSSOBroking)? = nil,
        sessionTimestampStore: (any SessionTimestampStoring)? = nil
    ) {
        self.url = url
        self.publishableKey = publishableKey
        self.globalOptions = globalOptions
        self.redirectToURL = authOptions.redirectToURL
        self.storageKey = authOptions.storageKey
        self.appID = appID
        self.ssoAccessGroup = ssoAccessGroup
        self.ssoBroker = ssoBroker
        self.sessionTimestampStore = sessionTimestampStore
        self.localStorage = authOptions.storage
        self.client = SupabaseClient(
            supabaseURL: url,
            supabaseKey: publishableKey,
            options: SupabaseClientOptions(auth: authOptions, global: globalOptions)
        )
    }
}
