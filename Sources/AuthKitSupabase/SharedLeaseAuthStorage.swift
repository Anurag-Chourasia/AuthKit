import Foundation
import AuthKit
import Supabase

/// Wraps Supabase `AuthLocalStorage` to enforce pre-`.initialSession` revocation watermarks
/// and synchronize rotated refresh tokens across apps sharing a `session_id` lease.
public final class SharedLeaseAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private let underlying: any AuthLocalStorage
    private let storageKey: String
    private let appID: EcosystemAppID?
    private let ssoBroker: any CrossAppSSOBroking
    private let sessionTimestampStore: any SessionTimestampStoring
    private let now: @Sendable () -> Date
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    public init(
        underlying: any AuthLocalStorage,
        storageKey: String,
        appID: EcosystemAppID?,
        ssoBroker: any CrossAppSSOBroking,
        sessionTimestampStore: any SessionTimestampStoring,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.underlying = underlying
        self.storageKey = storageKey
        self.appID = appID
        self.ssoBroker = ssoBroker
        self.sessionTimestampStore = sessionTimestampStore
        self.now = now
    }

    public func store(key: String, value: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        try underlying.store(key: key, value: value)

        guard key == storageKey,
              let session = try? decoder.decode(Session.self, from: value) else {
            return
        }
        if sessionTimestampStore.establishedAt(appID: appID, userID: session.user.id) == nil {
            sessionTimestampStore.setEstablishedAt(now(), appID: appID, userID: session.user.id)
        }
        guard let sessionID = AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken) else {
            return
        }
        let hasExistingLease = (try? ssoBroker.sessionLease(for: sessionID)) != nil
        let hasSibling = appID.flatMap {
            try? ssoBroker.hasSiblingSession(sharingSessionID: sessionID, excluding: $0)
        } ?? false
        guard hasExistingLease || hasSibling else { return }

        let updatedAt = now()
        let lease = SharedSessionLease(
            sessionID: sessionID,
            userID: session.user.id,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            expiresAt: session.expiresAt,
            updatedAt: updatedAt
        )
        try? ssoBroker.writeSessionLease(lease)
        sessionTimestampStore.setLeaseUpdatedAt(updatedAt, sessionID: sessionID)
    }

    public func retrieve(key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try underlying.retrieve(key: key) else {
            return nil
        }
        guard key == storageKey,
              let session = try? decoder.decode(Session.self, from: data) else {
            return data
        }

        let establishedAt = sessionTimestampStore.establishedAt(appID: appID, userID: session.user.id)
        if (try? ssoBroker.activeRevocationWatermark(
            for: session.user.id,
            appID: appID,
            sessionEstablishedAt: establishedAt
        )) != nil {
            try? underlying.remove(key: key)
            sessionTimestampStore.clearEstablishedAt(appID: appID, userID: session.user.id)
            if let appID {
                try? ssoBroker.removeActiveSession(for: appID)
            }
            return nil
        }

        guard let sessionID = AuthSessionSnapshot.extractSessionID(fromAccessToken: session.accessToken),
              let lease = try? ssoBroker.sessionLease(for: sessionID),
              lease.userID == session.user.id else {
            return data
        }
        let localUpdatedAt = sessionTimestampStore.leaseUpdatedAt(sessionID: sessionID) ?? .distantPast
        let tokensChanged = lease.accessToken != session.accessToken || lease.refreshToken != session.refreshToken
        guard lease.updatedAt > localUpdatedAt, tokensChanged else {
            return data
        }

        var updated = session
        updated.accessToken = lease.accessToken
        updated.refreshToken = lease.refreshToken
        if let expiresAt = lease.expiresAt {
            updated.expiresAt = expiresAt
        }
        guard let encoded = try? encoder.encode(updated) else {
            return data
        }
        try? underlying.store(key: key, value: encoded)
        sessionTimestampStore.setLeaseUpdatedAt(lease.updatedAt, sessionID: sessionID)
        return encoded
    }

    public func remove(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try underlying.remove(key: key)
    }
}
