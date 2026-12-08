import Foundation
import Security
import Supabase
import XCTest
@testable import AuthKit
@testable import AuthKitSupabase

private final class MockKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    var items: [String: (data: Data, group: String?)] = [:]
    var forcedStatus: OSStatus?
    var inferredAccessGroup: String?

    func add(_ query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let forcedStatus { return forcedStatus }
        let account = query[kSecAttrAccount as String] as? String ?? ""
        if items[account] != nil { return errSecDuplicateItem }
        let data = query[kSecValueData as String] as? Data ?? Data()
        let group = (query[kSecAttrAccessGroup as String] as? String) ?? inferredAccessGroup
        items[account] = (data, group)
        return errSecSuccess
    }

    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        lock.lock()
        defer { lock.unlock() }
        if let forcedStatus { return (forcedStatus, nil) }
        let account = query[kSecAttrAccount as String] as? String ?? ""
        guard let stored = items[account] else { return (errSecItemNotFound, nil) }
        if (query[kSecReturnAttributes as String] as? Bool) == true {
            var attrs: [String: Any] = [kSecAttrAccount as String: account]
            if let group = stored.group {
                attrs[kSecAttrAccessGroup as String] = group
            }
            return (errSecSuccess, attrs as NSDictionary)
        }
        return (errSecSuccess, stored.data as NSData)
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let forcedStatus { return forcedStatus }
        let account = query[kSecAttrAccount as String] as? String ?? ""
        guard let existing = items[account] else { return errSecItemNotFound }
        let data = attributes[kSecValueData as String] as? Data ?? existing.data
        items[account] = (data, existing.group)
        return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let forcedStatus { return forcedStatus }
        let account = query[kSecAttrAccount as String] as? String ?? ""
        guard items.removeValue(forKey: account) != nil else { return errSecItemNotFound }
        return errSecSuccess
    }
}

private final class LeaseClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

final class SharedLeaseAndKeychainSSOTests: XCTestCase {
    private let testURL = URL(string: "https://mock.supabase.co") ?? URL(fileURLWithPath: "/")
    private let testKey = "mock_publishable_key"
    private let callbackURL = URL(string: "mytv-auth://auth/callback") ?? URL(fileURLWithPath: "/")

    override func tearDown() {
        MockSupabaseURLProtocol.requestHandler = nil
        super.tearDown()
    }

    private func makeJWT(sessionID: String, exp: TimeInterval = 4_102_444_800) -> String {
        let header = Data("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let payloadJSON = "{\"aud\":\"authenticated\",\"exp\":\(Int(exp)),\"sub\":\"f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8\",\"session_id\":\"\(sessionID)\"}"
        let payload = Data(payloadJSON.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(header).\(payload).sig"
    }

    private func makeSessionData(
        userID: UUID = UUID(uuidString: "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8") ?? UUID(),
        accessToken: String,
        refreshToken: String
    ) throws -> Data {
        let json = """
        {
          "access_token": "\(accessToken)",
          "token_type": "bearer",
          "expires_in": 3600,
          "expires_at": 4102444800,
          "refresh_token": "\(refreshToken)",
          "user": {
            "id": "\(userID.uuidString)",
            "aud": "authenticated",
            "role": "authenticated",
            "email": "lease@example.com",
            "created_at": "2022-03-30T10:33:41.005433Z",
            "updated_at": "2022-03-30T10:33:41.022688Z"
          }
        }
        """
        return Data(json.utf8)
    }

    private func makeStoredSessionData(
        userID: UUID = UUID(uuidString: "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8") ?? UUID(),
        accessToken: String,
        refreshToken: String
    ) throws -> Data {
        let snakeJSON = try makeSessionData(userID: userID, accessToken: accessToken, refreshToken: refreshToken)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(Session.self, from: snakeJSON)
        return try JSONEncoder().encode(session)
    }

    func testSharedLeaseStoragePreInitialSessionRevocationAndTokenLeaseAdoption() throws {
        let userID = UUID(uuidString: "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8") ?? UUID()
        let broker = InMemoryCrossAppSSOStore()
        let underlying = InMemoryAuthStorage()
        let timestamps = InMemorySessionTimestampStore()
        let clock = LeaseClockBox(Date(timeIntervalSince1970: 10_000))

        let storage = SharedLeaseAuthStorage(
            underlying: underlying,
            storageKey: "com.anurag.demo.ShowBook.supabase.session",
            appID: .showBook,
            ssoBroker: broker,
            sessionTimestampStore: timestamps,
            now: { clock.now() }
        )

        let jwt1 = makeJWT(sessionID: "sess-shared")
        let initialData = try makeStoredSessionData(userID: userID, accessToken: jwt1, refreshToken: "refresh-1")
        try broker.recordActiveSession(
            EcosystemAppSessionRecord(appID: .myTV, userID: userID, ssoSessionID: "sess-shared")
        )
        try storage.store(key: "com.anurag.demo.ShowBook.supabase.session", value: initialData)

        // Sibling MyTV wrote a SharedSessionLease update via store
        let leaseAfterStore = try broker.sessionLease(for: "sess-shared")
        XCTAssertEqual(leaseAfterStore?.refreshToken, "refresh-1")

        // Another app rotates the refresh token at later time
        clock.advance(by: 30)
        let jwt2 = makeJWT(sessionID: "sess-shared")
        try broker.writeSessionLease(
            SharedSessionLease(
                sessionID: "sess-shared",
                userID: userID,
                accessToken: jwt2,
                refreshToken: "refresh-2",
                expiresAt: 4_102_444_900,
                updatedAt: clock.now()
            )
        )

        // Retrieving from ShowBook adopts refresh-2 before SupabaseClient reads it
        let adoptedData = try XCTUnwrap(storage.retrieve(key: "com.anurag.demo.ShowBook.supabase.session"))
        let adoptedSession = try JSONDecoder().decode(Session.self, from: adoptedData)
        XCTAssertEqual(adoptedSession.refreshToken, "refresh-2")

        // Retrieving again when lease is unchanged returns same data without rewriting
        let secondRead = try XCTUnwrap(storage.retrieve(key: "com.anurag.demo.ShowBook.supabase.session"))
        XCTAssertEqual(secondRead, adoptedData)

        // Non-storageKey entries pass through directly
        try storage.store(key: "supabase.session", value: Data([0x01, 0x02]))
        XCTAssertEqual(try storage.retrieve(key: "supabase.session"), Data([0x01, 0x02]))
        try storage.remove(key: "supabase.session")
        XCTAssertNil(try storage.retrieve(key: "supabase.session"))

        // Revocation watermark from MyTV clears ShowBook storage synchronously on retrieve (pre-.initialSession)
        clock.advance(by: 10)
        try broker.writeRevocationWatermark(
            UserRevocationWatermark(
                userID: userID,
                reason: .passwordChangedOthers,
                sourceAppID: .myTV,
                issuedAt: clock.now()
            )
        )
        let revokedData = try storage.retrieve(key: "com.anurag.demo.ShowBook.supabase.session")
        XCTAssertNil(revokedData)
        XCTAssertNil(try underlying.retrieve(key: "com.anurag.demo.ShowBook.supabase.session"))
    }

    func testSupabaseBackendSignOutOthersSSOTicketAndSafeSiblingSignOut() async throws {
        let userID = UUID(uuidString: "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8") ?? UUID()
        let broker = InMemoryCrossAppSSOStore()
        let timestamps = InMemorySessionTimestampStore()
        let underlying = InMemoryAuthStorage()
        let storageKey = "com.anurag.myTV.supabase.session"
        let leaseStorage = SharedLeaseAuthStorage(
            underlying: underlying,
            storageKey: storageKey,
            appID: .myTV,
            ssoBroker: broker,
            sessionTimestampStore: timestamps
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSupabaseURLProtocol.self]
        let urlSession = URLSession(configuration: config)
        let manager = SupabaseManager(
            url: testURL,
            publishableKey: testKey,
            authOptions: .init(
                storage: leaseStorage,
                redirectToURL: callbackURL,
                storageKey: storageKey,
                flowType: .pkce,
                autoRefreshToken: false,
                emitLocalSessionAsInitialSession: true
            ),
            globalOptions: .init(session: urlSession),
            appID: .myTV,
            ssoAccessGroup: "M4HZKMDG75.com.anurag.ecosystem.sso",
            ssoBroker: broker,
            sessionTimestampStore: timestamps
        )
        let backend = SupabaseAuthBackend(manager: manager)

        let jwt = makeJWT(sessionID: "sess-abc")
        let sessionJSON = try makeSessionData(userID: userID, accessToken: jwt, refreshToken: "rt-1")
        let userJSON = Data("""
        {
          "id": "\(userID.uuidString)",
          "aud": "authenticated",
          "role": "authenticated",
          "email": "lease@example.com",
          "created_at": "2022-03-30T10:33:41.005433Z",
          "updated_at": "2022-03-30T10:33:41.022688Z"
        }
        """.utf8)

        var recordedRequests: [(method: String, path: String, query: String)] = []
        var userStatus = 200
        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            recordedRequests.append((request.httpMethod ?? "", path, query))
            if path.hasSuffix("/logout") {
                let resp = HTTPURLResponse(
                    url: request.url ?? self.testURL, statusCode: 200, httpVersion: nil, headerFields: [:]
                ) ?? HTTPURLResponse()
                return (resp, Data())
            }
            if path.hasSuffix("/user") && request.httpMethod == "GET" {
                if userStatus == 404 {
                    let resp = HTTPURLResponse(
                        url: request.url ?? self.testURL,
                        statusCode: 404,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    ) ?? HTTPURLResponse()
                    return (resp, Data("{\"msg\":\"not found\"}".utf8))
                }
                let resp = HTTPURLResponse(
                    url: request.url ?? self.testURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                ) ?? HTTPURLResponse()
                return (resp, userJSON)
            }
            let resp = HTTPURLResponse(
                url: request.url ?? self.testURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ) ?? HTTPURLResponse()
            return (resp, sessionJSON)
        }

        // 1. signInWithSSOTicket (setSession path) + currentSessionSnapshot
        let ticket = SSOHandoffTicket(
            nonce: "n1",
            state: "s1",
            sourceAppID: .showBook,
            targetAppID: .myTV,
            userID: userID,
            email: "lease@example.com",
            accessToken: jwt,
            refreshToken: "rt-1",
            sessionID: "sess-abc",
            expiresAt: Date().addingTimeInterval(60)
        )
        let ssoUser = try await backend.signInWithSSOTicket(ticket)
        XCTAssertEqual(ssoUser.id, userID)

        let snap = try await backend.currentSessionSnapshot()
        XCTAssertEqual(snap?.sessionID, "sess-abc")
        XCTAssertEqual(snap?.refreshToken, "rt-1")

        // 2. signInWithSSOTicket (magicLinkTokenHash path)
        let magicTicket = SSOHandoffTicket(
            nonce: "n2",
            state: "s2",
            sourceAppID: .showBook,
            targetAppID: .myTV,
            userID: userID,
            email: "lease@example.com",
            accessToken: jwt,
            refreshToken: "rt-1",
            sessionID: "sess-abc",
            magicLinkTokenHash: "hash-magic",
            expiresAt: Date().addingTimeInterval(60)
        )
        _ = try await backend.signInWithSSOTicket(magicTicket)
        XCTAssertTrue(recordedRequests.contains { $0.path.hasSuffix("/verify") })

        // 3. signOutOthers calls POST /logout?scope=others + refreshSession
        try await backend.signOutOthers()
        XCTAssertTrue(recordedRequests.contains { $0.path.hasSuffix("/logout") && $0.query.contains("scope=others") })
        XCTAssertTrue(recordedRequests.contains { $0.path.hasSuffix("/token") && $0.query.contains("grant_type=refresh_token") })

        // 4. Local signOut skips POST /logout?scope=local when active sibling shares sessionID
        recordedRequests.removeAll()
        try broker.recordActiveSession(
            EcosystemAppSessionRecord(appID: .showBook, userID: userID, ssoSessionID: "sess-abc")
        )
        try await backend.signOut()
        XCTAssertFalse(recordedRequests.contains { $0.path.hasSuffix("/logout") })
        XCTAssertNil(try underlying.retrieve(key: storageKey))

        // 5. HTTP 404 on /user revokes session in validateSession()
        _ = try await backend.signInWithSSOTicket(ticket)
        userStatus = 404
        let after404 = try await backend.validateSession()
        XCTAssertNil(after404)

        // 6. Verify ephemeral client cleans up verification session via scope=local
        recordedRequests.removeAll()
        _ = try await backend.signIn(email: "lease@example.com", password: "pwd")
        userStatus = 200
        try await backend.verifyCurrentPassword("pwd")
        XCTAssertTrue(recordedRequests.contains { $0.path.hasSuffix("/logout") && $0.query.contains("scope=local") })
    }

    func testKeychainSSOStoreEntitlementFallbackAndAccessGroupResolver() throws {
        // 1. KeychainCrossAppSSOStore full CRUD via MockKeychainStore
        let mockKeychain = MockKeychainStore()
        mockKeychain.inferredAccessGroup = "M4HZKMDG75.com.anurag.myTV"
        let store = KeychainCrossAppSSOStore(accessGroup: "M4HZKMDG75.com.anurag.ecosystem.sso", keychain: mockKeychain)
        XCTAssertTrue(store.isAvailable)

        let u1 = UUID()
        let u2 = UUID()
        try store.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: u1, ssoSessionID: "s1"))
        try store.recordActiveSession(EcosystemAppSessionRecord(appID: .showBook, userID: u2, ssoSessionID: "s2"))
        XCTAssertEqual(try store.activeSessions().count, 2)
        XCTAssertTrue(try store.hasSiblingSession(sharingSessionID: "s1", excluding: .showBook))

        let ticket = SSOHandoffTicket(
            nonce: "nonce-1", state: "state-1", sourceAppID: .myTV, targetAppID: .showBook,
            userID: u1, accessToken: "at", refreshToken: "rt", sessionID: "s1",
            expiresAt: Date().addingTimeInterval(60)
        )
        try store.writeHandoffTicket(ticket)
        XCTAssertEqual(try store.consumeHandoffTicket(nonce: "nonce-1")?.state, "state-1")
        XCTAssertNil(try store.consumeHandoffTicket(nonce: "nonce-1"))

        try store.writeSessionLease(SharedSessionLease(sessionID: "s1", userID: u1, accessToken: "at", refreshToken: "rt"))
        XCTAssertEqual(try store.sessionLease(for: "s1")?.refreshToken, "rt")
        try store.recordAccountDeletion(userID: u1, currentAppID: .myTV, at: Date())
        XCTAssertNil(try store.sessionLease(for: "s1"))
        XCTAssertEqual(try store.activeSessions().map(\.appID), [.showBook])
        XCTAssertEqual(try store.revocationWatermark(for: u1)?.reason, .accountDeleted)
        try store.clearRevocationWatermark(for: u1)
        XCTAssertNil(try store.revocationWatermark(for: u1))

        // 2. -34018 errSecMissingEntitlement degrades gracefully without throwing
        mockKeychain.forcedStatus = errSecMissingEntitlement
        XCTAssertFalse(store.isAvailable)
        XCTAssertEqual(try store.activeSessions(), [])
        XCTAssertNil(try store.revocationWatermark(for: u2))
        XCTAssertNil(try store.consumeHandoffTicket(nonce: "x"))
        XCTAssertNil(try store.sessionLease(for: "s2"))
        try store.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: u1))
        try store.removeActiveSession(for: .myTV)

        // 3. KeychainAccessGroupResolver probe fallback + -34018
        mockKeychain.forcedStatus = nil
        XCTAssertEqual(
            KeychainAccessGroupResolver.resolveAccessGroup(explicit: "$(DEVELOPMENT_TEAM).com.anurag.ecosystem.sso", keychain: mockKeychain),
            "M4HZKMDG75.com.anurag.ecosystem.sso"
        )
        XCTAssertEqual(
            KeychainAccessGroupResolver.resolveAccessGroup(explicit: "TEAM123.com.anurag.ecosystem.sso", keychain: mockKeychain),
            "TEAM123.com.anurag.ecosystem.sso"
        )
        mockKeychain.forcedStatus = errSecMissingEntitlement
        XCTAssertNil(KeychainAccessGroupResolver.resolveAccessGroup(explicit: nil, keychain: mockKeychain))

        // 4. Keychain errors other than -34018 throw SSOError.keychainFailure
        mockKeychain.forcedStatus = errSecIO
        XCTAssertThrowsError(try store.activeSessions())
        XCTAssertThrowsError(try store.removeActiveSession(for: .myTV))
        XCTAssertThrowsError(try store.recordActiveSession(EcosystemAppSessionRecord(appID: .myTV, userID: u1)))
    }

    func testUserDefaultsStoresAndBackendFactoryWithSSOConfiguration() throws {
        let suiteName = "authkit.sso.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tsStore = UserDefaultsSessionTimestampStore(keyPrefix: "ts", defaults: defaults)
        let uid = UUID()
        let date = Date(timeIntervalSince1970: 123_456)
        tsStore.setEstablishedAt(date, appID: .myTV, userID: uid)
        XCTAssertEqual(tsStore.establishedAt(appID: .myTV, userID: uid)?.timeIntervalSince1970, 123_456)
        tsStore.setLeaseUpdatedAt(date, sessionID: "sess-1")
        XCTAssertEqual(tsStore.leaseUpdatedAt(sessionID: "sess-1")?.timeIntervalSince1970, 123_456)
        tsStore.clearEstablishedAt(appID: .myTV, userID: uid)
        XCTAssertNil(tsStore.establishedAt(appID: .myTV, userID: uid))

        let pendingStore = UserDefaultsPendingSSORequestStore(key: "pending_sso", defaults: defaults)
        let req = PendingSSORequest(state: "st", nonce: "nn", sourceAppID: .myTV, createdAt: date)
        pendingStore.save(req)
        XCTAssertEqual(pendingStore.load(), req)
        pendingStore.clear()
        XCTAssertNil(pendingStore.load())

        let config = AppAuthConfiguration(
            projectURL: testURL,
            publishableKey: testKey,
            callbackURL: callbackURL,
            storageKey: "com.anurag.myTV.supabase.session",
            appID: .myTV,
            ssoAccessGroup: "M4HZKMDG75.com.anurag.ecosystem.sso"
        )
        let backend = SupabaseBackendFactory.make(
            configuration: config,
            ssoBroker: InMemoryCrossAppSSOStore(),
            sessionTimestampStore: tsStore
        )
        XCTAssertNotNil(backend)
        XCTAssertNotNil(SupabaseBackendFactory.make(configuration: config))
    }
}
