import Foundation

/// Persists pending password-recovery state with a bounded TTL to disambiguate callbacks.
public protocol PendingPasswordRecoveryStoring: Sendable {
    func markPending(at date: Date)
    func isPending(now: Date, ttl: TimeInterval) -> Bool
    func clear()
}

/// Process-isolated in-memory recovery store used when no storage key is configured.
public final class InMemoryPendingRecoveryStore: PendingPasswordRecoveryStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var requestedAt: Date?

    public init() {}

    public func markPending(at date: Date) {
        lock.lock()
        defer { lock.unlock() }
        requestedAt = date
    }

    public func isPending(now: Date, ttl: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let requestedAt else { return false }
        return now.timeIntervalSince(requestedAt) <= ttl && now >= requestedAt
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        requestedAt = nil
    }
}

/// Scoped `UserDefaults` recovery store so pending recovery survives cold app relaunches.
public final class UserDefaultsPendingRecoveryStore: PendingPasswordRecoveryStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key: String

    public init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    public func markPending(at date: Date) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(date.timeIntervalSince1970, forKey: key)
    }

    public func isPending(now: Date, ttl: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard defaults.object(forKey: key) != nil else { return false }
        let timestamp = defaults.double(forKey: key)
        let requestedAt = Date(timeIntervalSince1970: timestamp)
        let valid = now.timeIntervalSince(requestedAt) <= ttl && now >= requestedAt
        if !valid {
            defaults.removeObject(forKey: key)
        }
        return valid
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}

enum CallbackURLParser {
    static func parseParams(from url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var result: [String: String] = [:]
        if let fragment = components.percentEncodedFragment {
            for (name, value) in parseFormPairs(fragment) {
                result[name] = value
            }
        }
        if let query = components.percentEncodedQuery {
            for (name, value) in parseFormPairs(query) {
                result[name] = value
            }
        }
        return result
    }

    static func isExplicitRecovery(_ params: [String: String], url: URL) -> Bool {
        if let type = params["type"]?.lowercased() {
            return type == "recovery"
        }
        return url.absoluteString.localizedCaseInsensitiveContains("type=recovery")
    }

    static func isExplicitNonRecovery(_ params: [String: String]) -> Bool {
        guard let type = params["type"]?.lowercased(), !type.isEmpty else {
            return false
        }
        return type != "recovery"
    }

    static func hasCallbackAuthMaterial(_ params: [String: String]) -> Bool {
        params["code"] != nil || params["token_hash"] != nil || params["access_token"] != nil
    }

    private static func parseFormPairs(_ encoded: String) -> [(String, String)] {
        encoded.split(separator: "&").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { return nil }
            return (decodeForm(parts[0]), decodeForm(parts[1]))
        }
    }

    private static func decodeForm(_ segment: Substring) -> String {
        let plusDecoded = segment.replacingOccurrences(of: "+", with: " ")
        return plusDecoded.removingPercentEncoding ?? plusDecoded
    }
}

/// Persists outgoing Cross-App SSO state/nonce across app switches.
public protocol PendingSSORequestStoring: Sendable {
    func save(_ request: PendingSSORequest)
    func load() -> PendingSSORequest?
    func clear()
}

public final class InMemoryPendingSSORequestStore: PendingSSORequestStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var request: PendingSSORequest?

    public init() {}

    public func save(_ request: PendingSSORequest) {
        lock.lock()
        defer { lock.unlock() }
        self.request = request
    }

    public func load() -> PendingSSORequest? {
        lock.lock()
        defer { lock.unlock() }
        return request
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        request = nil
    }
}

public final class UserDefaultsPendingSSORequestStore: PendingSSORequestStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key: String

    public init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    public func save(_ request: PendingSSORequest) {
        lock.lock()
        defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(request) {
            defaults.set(data, forKey: key)
        }
    }

    public func load() -> PendingSSORequest? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PendingSSORequest.self, from: data)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }
}
