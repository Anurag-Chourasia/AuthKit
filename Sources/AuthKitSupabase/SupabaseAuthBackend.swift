import Foundation
import AuthKit
import Supabase

public actor SupabaseAuthBackend: AuthBackend {
    let client: SupabaseClient
    let projectURL: URL?
    let publishableKey: String?
    let globalOptions: SupabaseClientOptions.GlobalOptions
    let redirectToURL: URL?
    let storageKey: String?
    let appID: EcosystemAppID?
    let ssoBroker: (any CrossAppSSOBroking)?
    let sessionTimestampStore: (any SessionTimestampStoring)?
    let localStorage: (any AuthLocalStorage)?

    public init(manager: SupabaseManager) {
        self.client = manager.client
        self.projectURL = manager.url
        self.publishableKey = manager.publishableKey
        self.globalOptions = manager.globalOptions
        self.redirectToURL = manager.redirectToURL
        self.storageKey = manager.storageKey
        self.appID = manager.appID
        self.ssoBroker = manager.ssoBroker
        self.sessionTimestampStore = manager.sessionTimestampStore
        self.localStorage = manager.localStorage
    }

    public init(client: SupabaseClient) {
        self.client = client
        self.projectURL = nil
        self.publishableKey = nil
        self.globalOptions = .init()
        self.redirectToURL = nil
        self.storageKey = nil
        self.appID = nil
        self.ssoBroker = nil
        self.sessionTimestampStore = nil
        self.localStorage = nil
    }

    public func signIn(email: String, password: String) async throws -> AuthUser {
        let session = try await client.auth.signIn(email: email, password: password)
        return Self.makeAuthUser(from: session.user)
    }

    public func signUp(email: String, password: String) async throws -> Bool {
        let response = try await client.auth.signUp(email: email, password: password)
        return response.session == nil
    }

    public func currentUser() async throws -> AuthUser? {
        do {
            let localSession = try await client.auth.session
            do {
                let user = try await client.auth.user()
                return Self.makeAuthUser(from: user)
            } catch AuthError.sessionMissing {
                return nil
            } catch let error as AuthError where Self.isSessionRevokedError(error) {
                try? await client.auth.signOut(scope: .local)
                return nil
            } catch {
                return Self.makeAuthUser(from: localSession.user)
            }
        } catch AuthError.sessionMissing {
            return nil
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            try? await client.auth.signOut(scope: .local)
            return nil
        }
    }

    public func validateSession() async throws -> AuthUser? {
        let localSession: Session
        do {
            localSession = try await client.auth.session
        } catch AuthError.sessionMissing {
            return nil
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            try? await client.auth.signOut(scope: .local)
            return nil
        } catch let urlError as URLError {
            if let cached = client.auth.currentUser {
                return Self.makeAuthUser(from: cached)
            }
            throw urlError
        }

        do {
            let serverUser = try await client.auth.user()
            let resolvedServerUser = Self.makeAuthUser(from: serverUser)
            let resolvedLocalUser = Self.makeAuthUser(from: localSession.user)
            if resolvedServerUser != resolvedLocalUser {
                _ = try? await client.auth.refreshSession()
            }
            return resolvedServerUser
        } catch AuthError.sessionMissing {
            return nil
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            try? await client.auth.signOut(scope: .local)
            return nil
        } catch is URLError {
            return Self.makeAuthUser(from: localSession.user)
        }
    }

    public func refreshSession() async throws {
        _ = try await client.auth.refreshSession()
    }

    public func signOut() async throws {
        if let ssoBroker,
           let session = client.auth.currentSession {
            let sessionID = AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken)
            let established = sessionTimestampStore?.establishedAt(appID: appID, userID: session.user.id)
            let activeWatermark = try? ssoBroker.activeRevocationWatermark(
                for: session.user.id,
                appID: appID,
                sessionEstablishedAt: established
            )
            let hasSibling = sessionID.flatMap { id in
                appID.flatMap { currentApp in
                    try? ssoBroker.hasSiblingSession(sharingSessionID: id, excluding: currentApp)
                }
            } ?? false
            if activeWatermark != nil || hasSibling {
                let key = storageKey ?? "supabase.auth.token"
                try? localStorage?.remove(key: key)
                if let appID {
                    try? ssoBroker.removeActiveSession(for: appID)
                }
                return
            }
        }
        try await client.auth.signOut(scope: .local)
    }

    public func signOutGlobal() async throws {
        try await client.auth.signOut(scope: .global)
    }

    public func signOutOthers() async throws {
        do {
            try await client.auth.signOut(scope: .others)
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            throw AuthBackendError.sessionRevoked
        }
        _ = try? await client.auth.refreshSession()
        if let session = client.auth.currentSession,
           let ssoBroker,
           let sessionID = AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken) {
            let updatedAt = Date()
            try? ssoBroker.writeSessionLease(
                SharedSessionLease(
                    sessionID: sessionID,
                    userID: session.user.id,
                    accessToken: session.accessToken,
                    refreshToken: session.refreshToken,
                    expiresAt: session.expiresAt,
                    updatedAt: updatedAt
                )
            )
            sessionTimestampStore?.setLeaseUpdatedAt(updatedAt, sessionID: sessionID)
        }
    }

    public func signInWithSSOTicket(_ ticket: SSOHandoffTicket) async throws -> AuthUser {
        do {
            if let tokenHash = ticket.magicLinkTokenHash, !tokenHash.isEmpty {
                let response = try await client.auth.verifyOTP(tokenHash: tokenHash, type: .magiclink)
                return Self.makeAuthUser(from: response.user)
            }
            let session = try await client.auth.setSession(
                accessToken: ticket.accessToken,
                refreshToken: ticket.refreshToken
            )
            if let ssoBroker,
               let sessionID = AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken)
                ?? ticket.sessionID {
                let updatedAt = Date()
                try? ssoBroker.writeSessionLease(
                    SharedSessionLease(
                        sessionID: sessionID,
                        userID: session.user.id,
                        accessToken: session.accessToken,
                        refreshToken: session.refreshToken,
                        expiresAt: session.expiresAt,
                        updatedAt: updatedAt
                    )
                )
                sessionTimestampStore?.setLeaseUpdatedAt(updatedAt, sessionID: sessionID)
            }
            return Self.makeAuthUser(from: session.user)
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            throw AuthBackendError.sessionRevoked
        }
    }

    public func currentSessionSnapshot() async throws -> AuthSessionSnapshot? {
        let session: Session
        do {
            session = try await client.auth.session
        } catch AuthError.sessionMissing {
            return nil
        } catch let error as AuthError where Self.isSessionRevokedError(error) {
            throw AuthBackendError.sessionRevoked
        }
        return AuthSessionSnapshot(
            userID: session.user.id,
            email: session.user.email,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            sessionID: AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken),
            expiresAt: session.expiresAt
        )
    }

    public func deleteAccount() async throws {
        try await client.functions.invoke("delete-user-account")
        try await client.auth.signOut(scope: .local)
    }

    public func events() async -> AsyncStream<AuthSessionEvent> {
        let changes = client.auth.authStateChanges
        return AsyncStream { continuation in
            let task = Task {
                for await change in changes {
                    guard !Task.isCancelled else { break }
                    continuation.yield(AuthSessionEvent(
                        user: change.session.map { Self.makeAuthUser(from: $0.user) },
                        isPasswordRecovery: change.event == .passwordRecovery))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func requestPasswordReset(email: String, redirectTo: URL) async throws {
        try await client.auth.resetPasswordForEmail(email, redirectTo: redirectTo)
    }

    public func requestPasswordReset(email: String) async throws {
        try await client.auth.resetPasswordForEmail(email, redirectTo: redirectToURL)
    }

    public func updatePassword(_ password: String) async throws {
        _ = try await client.auth.update(user: UserAttributes(password: password))
    }

    public func updateProfile(
        email: String? = nil, firstName: String?, lastName: String?, phone: String?
    ) async throws -> AuthUser {
        var data: [String: AnyJSON] = [:]
        if let firstName { data["first_name"] = .string(firstName) }
        if let lastName { data["last_name"] = .string(lastName) }
        if firstName != nil || lastName != nil {
            let combined = [firstName, lastName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            data["full_name"] = .string(combined)
            if combined.isEmpty {
                data["name"] = .string("")
            }
        }
        let cleanPhone = phone?.trimmingCharacters(in: .whitespacesAndNewlines)
        let phoneToUpdate = (cleanPhone?.isEmpty == false) ? cleanPhone : nil
        if let phoneToUpdate {
            data["phone"] = .string(phoneToUpdate)
            data["phone_number"] = .string(phoneToUpdate)
        } else if phone != nil {
            data["phone"] = .string("")
            data["phone_number"] = .string("")
        }
        let cleanEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let emailToUpdate = (cleanEmail?.isEmpty == false) ? cleanEmail : nil
        let attrs = UserAttributes(email: emailToUpdate, data: data.isEmpty ? nil : data)
        let updatedUser = try await client.auth.update(user: attrs)
        _ = try? await client.auth.refreshSession()
        return Self.makeAuthUser(from: updatedUser)
    }

    public func updateProfile(firstName: String?, lastName: String?, phone: String?) async throws -> AuthUser {
        try await updateProfile(email: nil, firstName: firstName, lastName: lastName, phone: phone)
    }

    public func handleCallback(_ url: URL) async throws -> AuthUser {
        let params = Self.extractCallbackParams(from: url)
        if params["error"] != nil || params["error_code"] != nil || params["error_description"] != nil {
            let detail = params["error_description"] ?? params["error_code"] ?? params["error"] ?? "Invalid link"
            throw AuthBackendError.resetLinkInvalidOrExpired(message: detail)
        }

        if let tokenHash = params["token_hash"], !tokenHash.isEmpty {
            do {
                let response = try await client.auth.verifyOTP(
                    tokenHash: tokenHash,
                    type: Self.emailOTPType(from: params["type"])
                )
                return Self.makeAuthUser(from: response.user)
            } catch let error as AuthError {
                throw Self.mapCallbackAuthError(error)
            }
        }

        if params["code"] != nil {
            do {
                let session = try await client.auth.session(from: url)
                return Self.makeAuthUser(from: session.user)
            } catch let error as AuthError {
                throw Self.mapCallbackAuthError(error)
            }
        }

        if let accessToken = params["access_token"], !accessToken.isEmpty,
           let refreshToken = params["refresh_token"], !refreshToken.isEmpty {
            do {
                let session = try await client.auth.session(from: url)
                return Self.makeAuthUser(from: session.user)
            } catch AuthError.pkceGrantCodeExchange {
                do {
                    let session = try await client.auth.setSession(
                        accessToken: accessToken,
                        refreshToken: refreshToken
                    )
                    return Self.makeAuthUser(from: session.user)
                } catch let error as AuthError {
                    throw Self.mapCallbackAuthError(error)
                }
            } catch let error as AuthError {
                throw Self.mapCallbackAuthError(error)
            }
        }

        do {
            let session = try await client.auth.session(from: url)
            return Self.makeAuthUser(from: session.user)
        } catch let error as AuthError {
            throw Self.mapCallbackAuthError(error)
        }
    }

    public func signIn(provider: AuthProvider, redirectTo: URL) async throws -> AuthUser {
        let sdkProvider: Provider
        switch provider {
        case .google: sdkProvider = .google
        case .github: sdkProvider = .github
        case .apple: sdkProvider = .apple
        }
        let session = try await client.auth.signInWithOAuth(provider: sdkProvider, redirectTo: redirectTo)
        return Self.makeAuthUser(from: session.user)
    }

    static func makeAuthUser(from user: User) -> AuthUser {
        let meta = user.userMetadata
        let hasExplicitNameKey = meta["first_name"] != nil || meta["last_name"] != nil
        var firstName = nonEmptyMetaString(meta["first_name"])
        var lastName = nonEmptyMetaString(meta["last_name"])
        if !hasExplicitNameKey {
            if let full = nonEmptyMetaString(meta["full_name"] ?? meta["name"]) {
                let parts = full.split(separator: " ", maxSplits: 1).map(String.init)
                firstName = parts.first
                if parts.count > 1 { lastName = parts.last }
            }
        }

        let metaPhone = nonEmptyMetaString(meta["phone"]) ?? nonEmptyMetaString(meta["phone_number"])
        let hasMetaPhoneKey = meta["phone"] != nil || meta["phone_number"] != nil
        let phone: String?
        if let metaPhone {
            phone = metaPhone
        } else if hasMetaPhoneKey {
            phone = nil
        } else if let rawPhone = user.phone, !rawPhone.isEmpty {
            phone = rawPhone
        } else {
            phone = nil
        }

        var provider: String?
        if case .string(let prov) = user.appMetadata["provider"] {
            provider = prov
        }
        if provider == nil, let identityProvider = user.identities?.first?.provider {
            provider = identityProvider
        }
        return AuthUser(
            id: user.id, email: user.email, firstName: firstName,
            lastName: lastName, phone: phone, provider: provider
        )
    }

    private static func nonEmptyMetaString(_ json: AnyJSON?) -> String? {
        guard case .string(let value) = json else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private static func isSessionRevokedError(_ error: AuthError) -> Bool {
        switch error {
        case .sessionMissing, .jwtVerificationFailed:
            return true
        case .api(_, let errorCode, _, let response):
            if response.statusCode == 401 || response.statusCode == 403 || response.statusCode == 404 {
                return true
            }
            let revokedCodes: Set<ErrorCode> = [
                .sessionNotFound, .sessionExpired, .invalidJWT, .badJWT,
                .userNotFound, .userBanned, .refreshTokenNotFound,
                .refreshTokenAlreadyUsed, .noAuthorization
            ]
            return revokedCodes.contains(errorCode)
        default:
            return false
        }
    }

    private static func mapCallbackAuthError(_ error: AuthError) -> any Error {
        switch error {
        case .pkceGrantCodeExchange(let message, _, _),
             .implicitGrantRedirect(let message),
             .jwtVerificationFailed(let message):
            return AuthBackendError.resetLinkInvalidOrExpired(message: message)
        case .sessionMissing:
            return AuthBackendError.resetLinkInvalidOrExpired(message: error.message)
        case .api(let message, let errorCode, _, let response):
            let callbackCodes: Set<ErrorCode> = [
                .otpExpired, .flowStateExpired, .flowStateNotFound,
                .badCodeVerifier, .sessionExpired, .sessionNotFound,
                .invalidJWT, .badJWT
            ]
            if callbackCodes.contains(errorCode) || [400, 401, 403, 404, 422].contains(response.statusCode) {
                return AuthBackendError.resetLinkInvalidOrExpired(message: message)
            }
            return error
        default:
            return error
        }
    }

    private static func emailOTPType(from rawType: String?) -> EmailOTPType {
        switch rawType?.lowercased() {
        case "email": return .email
        case "magiclink": return .magiclink
        case "signup": return .signup
        case "invite": return .invite
        case "email_change": return .emailChange
        default: return .recovery
        }
    }

    private static func extractCallbackParams(from url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var result: [String: String] = [:]
        if let fragment = components.percentEncodedFragment {
            for (name, value) in parseFormPairs(fragment) { result[name] = value }
        }
        if let query = components.percentEncodedQuery {
            for (name, value) in parseFormPairs(query) { result[name] = value }
        }
        return result
    }

    private static func parseFormPairs(_ encoded: String) -> [(String, String)] {
        encoded.split(separator: "&").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { return nil }
            let key = parts[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(parts[0])
            let val = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(parts[1])
            return (key, val)
        }
    }
}
