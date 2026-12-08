import Foundation

/// Ecosystem application identifiers participating in Cross-App SSO.
public enum EcosystemAppID: String, CaseIterable, Codable, Hashable, Sendable {
    case myTV = "mytv"
    case showBook = "showbook"
    case motivationDaily = "motivationdaily"

    public var scheme: String { rawValue }

    public var callbackScheme: String { "\(rawValue)-auth" }

    public var callbackURL: URL {
        URL(string: "\(callbackScheme)://sso/callback") ?? URL(fileURLWithPath: "/")
    }

    public var authorizeBaseURL: URL {
        URL(string: "\(scheme)://sso/authorize") ?? URL(fileURLWithPath: "/")
    }

    public var displayName: String {
        switch self {
        case .myTV: return "MyTV"
        case .showBook: return "ShowBook"
        case .motivationDaily: return "Motivation Daily"
        }
    }

    public static func infer(fromCallbackURL url: URL) -> EcosystemAppID? {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return nil }
        return allCases.first {
            $0.callbackScheme.lowercased() == scheme || $0.scheme.lowercased() == scheme
        }
    }

    public static func infer(fromBundleIdentifier bundleID: String?) -> EcosystemAppID? {
        guard let normalized = bundleID?.lowercased() else { return nil }
        switch normalized {
        case "com.anurag.mytv": return .myTV
        case "com.anurag.demo.showbook": return .showBook
        case "com.anurag.motivationdaily": return .motivationDaily
        default: return nil
        }
    }
}

/// Reasons a user session across ecosystem apps may be marked revoked.
public enum RevocationReason: String, Codable, Equatable, Sendable {
    case passwordChangedOthers = "password_changed_others"
    case passwordResetGlobal = "password_reset_global"
    case accountDeleted = "account_deleted"
}

/// Discovery entry stored in shared Keychain for an actively signed-in ecosystem app.
public struct EcosystemAppSessionRecord: Codable, Equatable, Sendable {
    public let appID: EcosystemAppID
    public let userID: UUID
    public let email: String?
    public let ssoSessionID: String?
    public let updatedAt: Date
    public let sessionEstablishedAt: Date

    public init(
        appID: EcosystemAppID,
        userID: UUID,
        email: String? = nil,
        ssoSessionID: String? = nil,
        updatedAt: Date = Date(),
        sessionEstablishedAt: Date = Date()
    ) {
        self.appID = appID
        self.userID = userID
        self.email = email
        self.ssoSessionID = ssoSessionID
        self.updatedAt = updatedAt
        self.sessionEstablishedAt = sessionEstablishedAt
    }
}

/// Per-user revocation watermark stored in shared Keychain.
public struct UserRevocationWatermark: Codable, Equatable, Sendable {
    public let userID: UUID
    public let reason: RevocationReason
    public let sourceAppID: EcosystemAppID?
    public let issuedAt: Date

    public init(
        userID: UUID,
        reason: RevocationReason,
        sourceAppID: EcosystemAppID? = nil,
        issuedAt: Date = Date()
    ) {
        self.userID = userID
        self.reason = reason
        self.sourceAppID = sourceAppID
        self.issuedAt = issuedAt
    }

    public func applies(to appID: EcosystemAppID?, sessionEstablishedAt: Date?) -> Bool {
        if let sourceAppID, let appID, sourceAppID == appID {
            return false
        }
        guard let sessionEstablishedAt else {
            return true
        }
        return sessionEstablishedAt <= issuedAt
    }
}

/// Single-use, short-lived handoff ticket stored in shared Keychain during App-Switch SSO.
public struct SSOHandoffTicket: Codable, Equatable, Sendable {
    public let nonce: String
    public let state: String
    public let sourceAppID: EcosystemAppID
    public let targetAppID: EcosystemAppID
    public let userID: UUID
    public let email: String?
    public let accessToken: String
    public let refreshToken: String
    public let sessionID: String?
    public let magicLinkTokenHash: String?
    public let createdAt: Date
    public let expiresAt: Date

    public init(
        nonce: String,
        state: String,
        sourceAppID: EcosystemAppID,
        targetAppID: EcosystemAppID,
        userID: UUID,
        email: String? = nil,
        accessToken: String,
        refreshToken: String,
        sessionID: String? = nil,
        magicLinkTokenHash: String? = nil,
        createdAt: Date = Date(),
        expiresAt: Date
    ) {
        self.nonce = nonce
        self.state = state
        self.sourceAppID = sourceAppID
        self.targetAppID = targetAppID
        self.userID = userID
        self.email = email
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.sessionID = sessionID
        self.magicLinkTokenHash = magicLinkTokenHash
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    public func isExpired(at date: Date = Date()) -> Bool {
        date >= expiresAt
    }
}

/// Shared token lease coordinated across apps sharing the same server session ID.
public struct SharedSessionLease: Codable, Equatable, Sendable {
    public let sessionID: String
    public let userID: UUID
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: TimeInterval?
    public let updatedAt: Date

    public init(
        sessionID: String,
        userID: UUID,
        accessToken: String,
        refreshToken: String,
        expiresAt: TimeInterval? = nil,
        updatedAt: Date = Date()
    ) {
        self.sessionID = sessionID
        self.userID = userID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.updatedAt = updatedAt
    }
}

/// Pending outgoing SSO request state persisted by the requesting app.
public struct PendingSSORequest: Codable, Equatable, Sendable {
    public let state: String
    public let nonce: String
    public let sourceAppID: EcosystemAppID
    public let createdAt: Date

    public init(
        state: String,
        nonce: String,
        sourceAppID: EcosystemAppID,
        createdAt: Date = Date()
    ) {
        self.state = state
        self.nonce = nonce
        self.sourceAppID = sourceAppID
        self.createdAt = createdAt
    }

    public func isExpired(at date: Date = Date(), ttl: TimeInterval = 120) -> Bool {
        date.timeIntervalSince(createdAt) > ttl || date < createdAt
    }
}

/// Validated incoming `<scheme>://sso/authorize` request presented by the source app.
public struct SSOAuthorizationRequest: Identifiable, Equatable, Sendable {
    public let caller: EcosystemAppID
    public let callbackURL: URL
    public let nonce: String
    public let state: String

    public var id: String { "\(caller.rawValue):\(state):\(nonce)" }

    public init(
        caller: EcosystemAppID,
        callbackURL: URL,
        nonce: String,
        state: String
    ) {
        self.caller = caller
        self.callbackURL = callbackURL
        self.nonce = nonce
        self.state = state
    }
}

/// Public snapshot of the current backend session without exposing vendor SDK types.
public struct AuthSessionSnapshot: Equatable, Sendable {
    public let userID: UUID
    public let email: String?
    public let accessToken: String
    public let refreshToken: String
    public let sessionID: String?
    public let expiresAt: TimeInterval?

    public init(
        userID: UUID,
        email: String? = nil,
        accessToken: String,
        refreshToken: String,
        sessionID: String? = nil,
        expiresAt: TimeInterval? = nil
    ) {
        self.userID = userID
        self.email = email
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.sessionID = sessionID
        self.expiresAt = expiresAt
    }

    public static func extractSessionID(fromAccessToken jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let sessionID = json["session_id"] as? String, !sessionID.isEmpty {
            return sessionID
        }
        return nil
    }
}

/// Cross-app SSO error categories.
public enum SSOError: Error, Equatable, Sendable {
    case missingEntitlement
    case invalidRequest
    case ticketMissingOrExpired
    case stateMismatch
    case sourceUnavailable
    case keychainFailure(OSStatus)
}
