import Foundation
import Security

/// Persists per-app session establishment timestamps to enforce revocation watermark boundaries.
public protocol SessionTimestampStoring: Sendable {
    func establishedAt(appID: EcosystemAppID?, userID: UUID) -> Date?
    func setEstablishedAt(_ date: Date, appID: EcosystemAppID?, userID: UUID)
    func clearEstablishedAt(appID: EcosystemAppID?, userID: UUID)
    func leaseUpdatedAt(sessionID: String) -> Date?
    func setLeaseUpdatedAt(_ date: Date, sessionID: String)
}

public final class InMemorySessionTimestampStore: SessionTimestampStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var established: [String: Date] = [:]
    private var leaseUpdates: [String: Date] = [:]

    public init() {}

    public func establishedAt(appID: EcosystemAppID?, userID: UUID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return established[Self.sessionKey(appID: appID, userID: userID)]
    }

    public func setEstablishedAt(_ date: Date, appID: EcosystemAppID?, userID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        established[Self.sessionKey(appID: appID, userID: userID)] = date
    }

    public func clearEstablishedAt(appID: EcosystemAppID?, userID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        established.removeValue(forKey: Self.sessionKey(appID: appID, userID: userID))
    }

    public func leaseUpdatedAt(sessionID: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return leaseUpdates[sessionID]
    }

    public func setLeaseUpdatedAt(_ date: Date, sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        leaseUpdates[sessionID] = date
    }

    private static func sessionKey(appID: EcosystemAppID?, userID: UUID) -> String {
        "\(appID?.rawValue ?? "default").\(userID.uuidString)"
    }
}

public final class UserDefaultsSessionTimestampStore: SessionTimestampStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(keyPrefix: String, defaults: UserDefaults = .standard) {
        self.keyPrefix = keyPrefix
        self.defaults = defaults
    }

    public func establishedAt(appID: EcosystemAppID?, userID: UUID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        let key = sessionKey(appID: appID, userID: userID)
        guard defaults.object(forKey: key) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: key))
    }

    public func setEstablishedAt(_ date: Date, appID: EcosystemAppID?, userID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(date.timeIntervalSince1970, forKey: sessionKey(appID: appID, userID: userID))
    }

    public func clearEstablishedAt(appID: EcosystemAppID?, userID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: sessionKey(appID: appID, userID: userID))
    }

    public func leaseUpdatedAt(sessionID: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(keyPrefix).lease.\(sessionID)"
        guard defaults.object(forKey: key) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: key))
    }

    public func setLeaseUpdatedAt(_ date: Date, sessionID: String) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(date.timeIntervalSince1970, forKey: "\(keyPrefix).lease.\(sessionID)")
    }

    private func sessionKey(appID: EcosystemAppID?, userID: UUID) -> String {
        "\(keyPrefix).\(appID?.rawValue ?? "default").\(userID.uuidString)"
    }
}

/// Shared Cross-App SSO broker contract for discovery, watermarks, tickets, and token leases.
public protocol CrossAppSSOBroking: Sendable {
    func recordActiveSession(_ record: EcosystemAppSessionRecord) throws
    func removeActiveSession(for appID: EcosystemAppID) throws
    func removeAllActiveSessions(for userID: UUID, excluding excludedAppID: EcosystemAppID?) throws
    func activeSessions() throws -> [EcosystemAppSessionRecord]
    func activeSession(for appID: EcosystemAppID) throws -> EcosystemAppSessionRecord?
    func hasSiblingSession(sharingSessionID sessionID: String, excluding appID: EcosystemAppID) throws -> Bool

    func writeRevocationWatermark(_ watermark: UserRevocationWatermark) throws
    func revocationWatermark(for userID: UUID) throws -> UserRevocationWatermark?
    func clearRevocationWatermark(for userID: UUID) throws
    func activeRevocationWatermark(
        for userID: UUID,
        appID: EcosystemAppID?,
        sessionEstablishedAt: Date?
    ) throws -> UserRevocationWatermark?

    func writeHandoffTicket(_ ticket: SSOHandoffTicket) throws
    func consumeHandoffTicket(nonce: String) throws -> SSOHandoffTicket?

    func writeSessionLease(_ lease: SharedSessionLease) throws
    func sessionLease(for sessionID: String) throws -> SharedSessionLease?
    func removeSessionLeases(for userID: UUID) throws

    func recordAccountDeletion(userID: UUID, currentAppID: EcosystemAppID?, at date: Date) throws
}

public extension CrossAppSSOBroking {
    func activeSession(for appID: EcosystemAppID) throws -> EcosystemAppSessionRecord? {
        try activeSessions().first { $0.appID == appID }
    }

    func hasSiblingSession(sharingSessionID sessionID: String, excluding appID: EcosystemAppID) throws -> Bool {
        try activeSessions().contains {
            $0.appID != appID && $0.ssoSessionID == sessionID
        }
    }

    func activeRevocationWatermark(
        for userID: UUID,
        appID: EcosystemAppID?,
        sessionEstablishedAt: Date?
    ) throws -> UserRevocationWatermark? {
        guard let watermark = try revocationWatermark(for: userID) else { return nil }
        return watermark.applies(to: appID, sessionEstablishedAt: sessionEstablishedAt) ? watermark : nil
    }

    func recordAccountDeletion(userID: UUID, currentAppID: EcosystemAppID?, at date: Date) throws {
        try removeAllActiveSessions(for: userID, excluding: nil)
        if let currentAppID {
            try removeActiveSession(for: currentAppID)
        }
        try removeSessionLeases(for: userID)
        try writeRevocationWatermark(
            UserRevocationWatermark(
                userID: userID,
                reason: .accountDeleted,
                sourceAppID: nil,
                issuedAt: date
            )
        )
    }
}

/// Low-level Keychain abstraction enabling deterministic testing of `-34018` entitlement failures.
public protocol KeychainStoring: Sendable {
    func add(_ query: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?)
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychainStorage: KeychainStoring {
    public init() {}

    public func add(_ query: [String: Any]) -> OSStatus {
        SecItemAdd(query as CFDictionary, nil)
    }

    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// Resolves the shared Keychain access group from Info.plist or dynamic team-prefix fallback.
public enum KeychainAccessGroupResolver {
    public static let defaultGroupSuffix = "com.anurag.ecosystem.sso"

    public static func resolveAccessGroup(
        bundle: Bundle = .main,
        explicit: String? = nil,
        keychain: any KeychainStoring = SystemKeychainStorage()
    ) -> String? {
        if let explicit = sanitize(explicit) {
            return explicit
        }
        if let plistValue = sanitize(bundle.object(forInfoDictionaryKey: "AUTH_SSO_ACCESS_GROUP") as? String) {
            return plistValue
        }
        return inferAccessGroupFromKeychain(keychain: keychain)
    }

    static func inferAccessGroupFromKeychain(keychain: any KeychainStoring) -> String? {
        let probeAccount = "authkit.sso.team_probe.\(UUID().uuidString)"
        let probeService = "com.anurag.authkit.probe"
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: probeAccount,
            kSecValueData as String: Data([0x01]),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = keychain.add(addQuery)
        defer {
            _ = keychain.delete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: probeService,
                kSecAttrAccount as String: probeAccount
            ])
        }
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            return nil
        }
        let copyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: probeAccount,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let (copyStatus, item) = keychain.copyMatching(copyQuery)
        guard copyStatus == errSecSuccess,
              let dict = item as? [String: Any],
              let fullGroup = dict[kSecAttrAccessGroup as String] as? String,
              let dotIndex = fullGroup.firstIndex(of: ".") else {
            return nil
        }
        let teamPrefix = String(fullGroup[..<dotIndex])
        guard !teamPrefix.isEmpty else { return nil }
        return "\(teamPrefix).\(defaultGroupSuffix)"
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$("),
              !trimmed.hasPrefix(".") else {
            return nil
        }
        return trimmed
    }
}

/// Thread-safe in-memory broker for deterministic unit tests and unsigned test targets.
public final class InMemoryCrossAppSSOStore: CrossAppSSOBroking, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [EcosystemAppID: EcosystemAppSessionRecord] = [:]
    private var watermarks: [UUID: UserRevocationWatermark] = [:]
    private var tickets: [String: SSOHandoffTicket] = [:]
    private var leases: [String: SharedSessionLease] = [:]

    public init() {}

    public func recordActiveSession(_ record: EcosystemAppSessionRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions[record.appID] = record
    }

    public func removeActiveSession(for appID: EcosystemAppID) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions.removeValue(forKey: appID)
    }

    public func removeAllActiveSessions(for userID: UUID, excluding excludedAppID: EcosystemAppID?) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions = sessions.filter { appID, record in
            if let excludedAppID, appID == excludedAppID {
                return true
            }
            return record.userID != userID
        }
    }

    public func activeSessions() throws -> [EcosystemAppSessionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return EcosystemAppID.allCases.compactMap { sessions[$0] }
    }

    public func writeRevocationWatermark(_ watermark: UserRevocationWatermark) throws {
        lock.lock()
        defer { lock.unlock() }
        watermarks[watermark.userID] = watermark
    }

    public func revocationWatermark(for userID: UUID) throws -> UserRevocationWatermark? {
        lock.lock()
        defer { lock.unlock() }
        return watermarks[userID]
    }

    public func clearRevocationWatermark(for userID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        watermarks.removeValue(forKey: userID)
    }

    public func writeHandoffTicket(_ ticket: SSOHandoffTicket) throws {
        lock.lock()
        defer { lock.unlock() }
        tickets[ticket.nonce] = ticket
    }

    public func consumeHandoffTicket(nonce: String) throws -> SSOHandoffTicket? {
        lock.lock()
        defer { lock.unlock() }
        return tickets.removeValue(forKey: nonce)
    }

    public func writeSessionLease(_ lease: SharedSessionLease) throws {
        lock.lock()
        defer { lock.unlock() }
        leases[lease.sessionID] = lease
    }

    public func sessionLease(for sessionID: String) throws -> SharedSessionLease? {
        lock.lock()
        defer { lock.unlock() }
        return leases[sessionID]
    }

    public func removeSessionLeases(for userID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        leases = leases.filter { $0.value.userID != userID }
    }
}

/// Shared Keychain-backed SSO store that degrades gracefully on `-34018` (`errSecMissingEntitlement`).
public final class KeychainCrossAppSSOStore: CrossAppSSOBroking, @unchecked Sendable {
    public let accessGroup: String
    public let service: String
    private let keychain: any KeychainStoring
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        accessGroup: String,
        service: String = KeychainAccessGroupResolver.defaultGroupSuffix,
        keychain: any KeychainStoring = SystemKeychainStorage()
    ) {
        self.accessGroup = accessGroup
        self.service = service
        self.keychain = keychain
    }

    public var isAvailable: Bool {
        let probeAccount = "sso.probe.\(UUID().uuidString)"
        let query = baseQuery(account: probeAccount)
        var addQuery = query
        addQuery[kSecValueData as String] = Data([0x01])
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = keychain.add(addQuery)
        if status == errSecSuccess || status == errSecDuplicateItem {
            _ = keychain.delete(query)
            return true
        }
        return false
    }

    public func recordActiveSession(_ record: EcosystemAppSessionRecord) throws {
        try upsert(record, account: Self.sessionAccount(for: record.appID))
    }

    public func removeActiveSession(for appID: EcosystemAppID) throws {
        try deleteItem(account: Self.sessionAccount(for: appID))
    }

    public func removeAllActiveSessions(for userID: UUID, excluding excludedAppID: EcosystemAppID?) throws {
        for appID in EcosystemAppID.allCases where appID != excludedAppID {
            if let existing = try read(EcosystemAppSessionRecord.self, account: Self.sessionAccount(for: appID)),
               existing.userID == userID {
                try deleteItem(account: Self.sessionAccount(for: appID))
            }
        }
    }

    public func activeSessions() throws -> [EcosystemAppSessionRecord] {
        var result: [EcosystemAppSessionRecord] = []
        for appID in EcosystemAppID.allCases {
            if let record = try read(EcosystemAppSessionRecord.self, account: Self.sessionAccount(for: appID)) {
                result.append(record)
            }
        }
        return result
    }

    public func writeRevocationWatermark(_ watermark: UserRevocationWatermark) throws {
        try upsert(watermark, account: Self.watermarkAccount(for: watermark.userID))
    }

    public func revocationWatermark(for userID: UUID) throws -> UserRevocationWatermark? {
        try read(UserRevocationWatermark.self, account: Self.watermarkAccount(for: userID))
    }

    public func clearRevocationWatermark(for userID: UUID) throws {
        try deleteItem(account: Self.watermarkAccount(for: userID))
    }

    public func writeHandoffTicket(_ ticket: SSOHandoffTicket) throws {
        try upsert(ticket, account: Self.ticketAccount(for: ticket.nonce))
    }

    public func consumeHandoffTicket(nonce: String) throws -> SSOHandoffTicket? {
        let account = Self.ticketAccount(for: nonce)
        let ticket = try read(SSOHandoffTicket.self, account: account)
        if ticket != nil {
            try deleteItem(account: account)
        }
        return ticket
    }

    public func writeSessionLease(_ lease: SharedSessionLease) throws {
        try upsert(lease, account: Self.leaseAccount(for: lease.sessionID))
        var index = (try read([String: UUID].self, account: Self.leaseIndexAccount)) ?? [:]
        index[lease.sessionID] = lease.userID
        try upsert(index, account: Self.leaseIndexAccount)
    }

    public func sessionLease(for sessionID: String) throws -> SharedSessionLease? {
        try read(SharedSessionLease.self, account: Self.leaseAccount(for: sessionID))
    }

    public func removeSessionLeases(for userID: UUID) throws {
        var index = (try read([String: UUID].self, account: Self.leaseIndexAccount)) ?? [:]
        let matchingIDs = index.compactMap { $0.value == userID ? $0.key : nil }
        for sessionID in matchingIDs {
            try deleteItem(account: Self.leaseAccount(for: sessionID))
            index.removeValue(forKey: sessionID)
        }
        if !matchingIDs.isEmpty {
            try upsert(index, account: Self.leaseIndexAccount)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrAccount as String: account
        ]
    }

    private func upsert<T: Encodable>(_ value: T, account: String) throws {
        let data = try encoder.encode(value)
        let query = baseQuery(account: account)
        let updateStatus = keychain.update(query, attributes: [kSecValueData as String: data])
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecMissingEntitlement {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = keychain.add(addQuery)
            if addStatus == errSecSuccess || addStatus == errSecMissingEntitlement {
                return
            }
            if addStatus == errSecDuplicateItem {
                let retryStatus = keychain.update(query, attributes: [kSecValueData as String: data])
                if retryStatus == errSecSuccess || retryStatus == errSecMissingEntitlement {
                    return
                }
                throw SSOError.keychainFailure(retryStatus)
            }
            throw SSOError.keychainFailure(addStatus)
        }
        throw SSOError.keychainFailure(updateStatus)
    }

    private func read<T: Decodable>(_ type: T.Type, account: String) throws -> T? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = keychain.copyMatching(query)
        if status == errSecItemNotFound || status == errSecMissingEntitlement {
            return nil
        }
        guard status == errSecSuccess else {
            throw SSOError.keychainFailure(status)
        }
        guard let data = result as? Data else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func deleteItem(account: String) throws {
        let status = keychain.delete(baseQuery(account: account))
        if status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement {
            return
        }
        throw SSOError.keychainFailure(status)
    }

    private static let leaseIndexAccount = "sso.lease.index"
    private static func sessionAccount(for appID: EcosystemAppID) -> String { "sso.session.\(appID.rawValue)" }
    private static func watermarkAccount(for userID: UUID) -> String { "sso.watermark.\(userID.uuidString)" }
    private static func ticketAccount(for nonce: String) -> String { "sso.ticket.\(nonce)" }
    private static func leaseAccount(for sessionID: String) -> String { "sso.lease.\(sessionID)" }
}
