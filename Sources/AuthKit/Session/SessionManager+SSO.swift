import Foundation
import Security

extension SessionManager {
    public func availableSSOApps(canOpenURL: (URL) -> Bool) -> [EcosystemAppID] {
        guard let ssoBroker,
              let records = try? ssoBroker.activeSessions() else {
            return []
        }
        var seen: Set<EcosystemAppID> = []
        return records.compactMap { record in
            guard record.appID != appID, !seen.contains(record.appID) else { return nil }
            let revoked = (try? ssoBroker.activeRevocationWatermark(
                for: record.userID,
                appID: record.appID,
                sessionEstablishedAt: record.sessionEstablishedAt
            )) != nil
            guard !revoked, canOpenURL(record.appID.authorizeBaseURL) else { return nil }
            seen.insert(record.appID)
            return record.appID
        }
    }

    public func beginCrossAppSignIn(
        via sourceApp: EcosystemAppID,
        openURL: @escaping (URL) async -> Bool
    ) async {
        await perform(defaultError: .ssoFailed) {
            guard let currentApp = appID, sourceApp != currentApp else {
                throw SSOError.invalidRequest
            }
            let nonce = Self.generateRandomToken()
            let requestState = Self.generateRandomToken()
            let pending = PendingSSORequest(
                state: requestState,
                nonce: nonce,
                sourceAppID: sourceApp,
                createdAt: now()
            )
            pendingSSORequestStore.save(pending)

            var components = URLComponents()
            components.scheme = sourceApp.scheme
            components.host = "sso"
            components.path = "/authorize"
            components.queryItems = [
                URLQueryItem(name: "caller", value: currentApp.rawValue),
                URLQueryItem(name: "callback", value: currentApp.callbackURL.absoluteString),
                URLQueryItem(name: "nonce", value: nonce),
                URLQueryItem(name: "state", value: requestState)
            ]
            guard let authorizeURL = components.url else {
                pendingSSORequestStore.clear()
                throw SSOError.invalidRequest
            }
            let opened = await openURL(authorizeURL)
            if !opened {
                pendingSSORequestStore.clear()
                throw SSOError.sourceUnavailable
            }
        }
    }

    public func parseIncomingSSORequest(_ url: URL) -> SSOAuthorizationRequest? {
        guard url.host?.lowercased() == "sso",
              url.path == "/authorize",
              let incomingScheme = url.scheme?.lowercased() else {
            return nil
        }
        if let appID {
            guard incomingScheme == appID.scheme.lowercased() else { return nil }
        } else {
            guard EcosystemAppID.allCases.contains(where: { $0.scheme.lowercased() == incomingScheme }) else {
                return nil
            }
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }
        let query = Dictionary(items.compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { _, latest in latest })

        guard let callerRaw = query["caller"],
              let caller = EcosystemAppID(rawValue: callerRaw),
              caller != appID,
              let callbackRaw = query["callback"],
              let callbackURL = URL(string: callbackRaw),
              callbackURL.scheme?.lowercased() == caller.callbackScheme.lowercased(),
              callbackURL.host?.lowercased() == "sso",
              callbackURL.path == "/callback",
              callbackURL.query == nil,
              callbackURL.fragment == nil,
              let nonce = query["nonce"], !nonce.isEmpty,
              let requestState = query["state"], !requestState.isEmpty else {
            return nil
        }
        return SSOAuthorizationRequest(
            caller: caller,
            callbackURL: callbackURL,
            nonce: nonce,
            state: requestState
        )
    }

    public func approveIncomingSSORequest(_ request: SSOAuthorizationRequest) async -> URL? {
        guard case .authenticated(let user) = state,
              let sourceAppID = appID,
              let ssoBroker,
              let snapshot = try? await authService.currentSessionSnapshot() else {
            if let sourceAppID = appID {
                try? ssoBroker?.removeActiveSession(for: sourceAppID)
            }
            return unavailableSSOCallbackURL(for: request)
        }

        var createdAt = now()
        if let watermark = try? ssoBroker.revocationWatermark(for: user.id),
           watermark.reason == .passwordChangedOthers,
           createdAt <= watermark.issuedAt {
            createdAt = watermark.issuedAt.addingTimeInterval(0.001)
        }

        let ticket = SSOHandoffTicket(
            nonce: request.nonce,
            state: request.state,
            sourceAppID: sourceAppID,
            targetAppID: request.caller,
            userID: user.id,
            email: user.email,
            accessToken: snapshot.accessToken,
            refreshToken: snapshot.refreshToken,
            sessionID: snapshot.sessionID,
            magicLinkTokenHash: nil,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(Self.ssoTicketTTL)
        )
        do {
            try ssoBroker.writeHandoffTicket(ticket)
        } catch {
            return unavailableSSOCallbackURL(for: request)
        }

        let established = ensureEstablishedTimestamp(for: user.id)
        try? ssoBroker.recordActiveSession(
            EcosystemAppSessionRecord(
                appID: sourceAppID,
                userID: user.id,
                email: user.email,
                ssoSessionID: snapshot.sessionID,
                updatedAt: now(),
                sessionEstablishedAt: established
            )
        )
        if let sessionID = snapshot.sessionID {
            try? ssoBroker.writeSessionLease(
                SharedSessionLease(
                    sessionID: sessionID,
                    userID: user.id,
                    accessToken: snapshot.accessToken,
                    refreshToken: snapshot.refreshToken,
                    expiresAt: snapshot.expiresAt,
                    updatedAt: now()
                )
            )
        }

        var components = URLComponents(url: request.callbackURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "nonce", value: request.nonce),
            URLQueryItem(name: "state", value: request.state),
            URLQueryItem(name: "source", value: sourceAppID.rawValue)
        ]
        return components?.url
    }

    public func declineIncomingSSORequest(_ request: SSOAuthorizationRequest) -> URL? {
        Self.ssoErrorCallbackURL(base: request.callbackURL, error: "cancelled", state: request.state)
    }

    public func unavailableSSOCallbackURL(for request: SSOAuthorizationRequest) -> URL? {
        Self.ssoErrorCallbackURL(
            base: request.callbackURL,
            error: "unavailable",
            state: request.state,
            source: appID
        )
    }

    public func ensureValidatedForSSO() async {
        await refreshAndValidateSession()
        if state == .loading {
            await restoreSession()
        }
    }

    static func isSSOCallbackURL(_ url: URL) -> Bool {
        url.host?.lowercased() == "sso" && url.path == "/callback"
    }

    func handleSSOCallback(_ url: URL) async {
        let params = CallbackURLParser.parseParams(from: url)
        let pending = pendingSSORequestStore.load()

        if let error = params["error"] {
            if error == "cancelled" {
                pendingSSORequestStore.clear()
                return
            }
            if error == "unavailable" {
                guard let pending,
                      !pending.isExpired(at: now(), ttl: Self.pendingSSOTTL),
                      params["state"] == pending.state,
                      params["source"].map({ $0 == pending.sourceAppID.rawValue }) ?? true else {
                    setAuthFeedbackError(.ssoFailed)
                    return
                }
                pendingSSORequestStore.clear()
                try? ssoBroker?.removeActiveSession(for: pending.sourceAppID)
                setAuthFeedbackError(.ssoUnavailable)
                return
            }
            pendingSSORequestStore.clear()
            setAuthFeedbackError(.ssoFailed)
            return
        }

        pendingSSORequestStore.clear()
        let currentNow = now()
        guard let pending,
              !pending.isExpired(at: currentNow, ttl: Self.pendingSSOTTL),
              params["state"] == pending.state,
              let nonce = params["nonce"],
              nonce == pending.nonce,
              let ssoBroker else {
            setAuthFeedbackError(.ssoFailed)
            return
        }

        guard let ticket = try? ssoBroker.consumeHandoffTicket(nonce: nonce),
              !ticket.isExpired(at: currentNow),
              ticket.state == pending.state,
              ticket.sourceAppID == pending.sourceAppID,
              (appID == nil || ticket.targetAppID == appID) else {
            setAuthFeedbackError(.ssoFailed)
            return
        }

        do {
            let user = try await authService.signInWithSSOTicket(ticket)
            var establishedAt = max(now(), ticket.createdAt)
            if let watermark = try? ssoBroker.revocationWatermark(for: user.id),
               watermark.reason == .passwordChangedOthers,
               establishedAt <= watermark.issuedAt {
                establishedAt = watermark.issuedAt.addingTimeInterval(0.001)
            }
            sessionTimestampStore.setEstablishedAt(establishedAt, appID: appID, userID: user.id)
            if let appID {
                try? ssoBroker.recordActiveSession(
                    EcosystemAppSessionRecord(
                        appID: appID,
                        userID: user.id,
                        email: user.email,
                        ssoSessionID: ticket.sessionID,
                        updatedAt: now(),
                        sessionEstablishedAt: establishedAt
                    )
                )
            }
            if let sessionID = ticket.sessionID {
                try? ssoBroker.writeSessionLease(
                    SharedSessionLease(
                        sessionID: sessionID,
                        userID: user.id,
                        accessToken: ticket.accessToken,
                        refreshToken: ticket.refreshToken,
                        expiresAt: nil,
                        updatedAt: now()
                    )
                )
            }
            setAuthenticatedState(user)
        } catch let backendError as AuthBackendError where backendError == .sessionRevoked {
            try? ssoBroker.removeActiveSession(for: ticket.sourceAppID)
            setAuthFeedbackError(.ssoUnavailable)
        } catch {
            setAuthFeedbackError(Self.classify(error, defaultError: .ssoFailed))
        }
    }

    func evictIfWatermarkApplies(for userID: UUID) async -> Bool {
        guard let ssoBroker else { return false }
        let establishedAt = sessionTimestampStore.establishedAt(appID: appID, userID: userID)
        guard (try? ssoBroker.activeRevocationWatermark(
            for: userID,
            appID: appID,
            sessionEstablishedAt: establishedAt
        )) != nil else {
            return false
        }
        try? await authService.signOut()
        sessionTimestampStore.clearEstablishedAt(appID: appID, userID: userID)
        if let appID {
            try? ssoBroker.removeActiveSession(for: appID)
        }
        return true
    }

    @discardableResult
    func ensureEstablishedTimestamp(for userID: UUID) -> Date {
        if let existing = sessionTimestampStore.establishedAt(appID: appID, userID: userID) {
            return existing
        }
        let fresh = now()
        sessionTimestampStore.setEstablishedAt(fresh, appID: appID, userID: userID)
        return fresh
    }

    func recordFreshLogin(for user: AuthUser) async {
        var establishedAt = now()
        if let ssoBroker,
           let watermark = try? ssoBroker.revocationWatermark(for: user.id),
           watermark.reason == .passwordChangedOthers,
           establishedAt <= watermark.issuedAt {
            establishedAt = watermark.issuedAt.addingTimeInterval(0.001)
        }
        sessionTimestampStore.setEstablishedAt(establishedAt, appID: appID, userID: user.id)
        await publishActiveSSORecord(for: user, establishedAt: establishedAt)
    }

    func publishActiveSSORecord(for user: AuthUser, establishedAt: Date?) async {
        guard let ssoBroker, let appID else { return }
        let snapshot = try? await authService.currentSessionSnapshot()
        let timestamp = establishedAt ?? ensureEstablishedTimestamp(for: user.id)
        try? ssoBroker.recordActiveSession(
            EcosystemAppSessionRecord(
                appID: appID,
                userID: user.id,
                email: user.email,
                ssoSessionID: snapshot?.sessionID,
                updatedAt: now(),
                sessionEstablishedAt: timestamp
            )
        )
    }

    private static func ssoErrorCallbackURL(
        base: URL,
        error: String,
        state: String,
        source: EcosystemAppID? = nil
    ) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "error", value: error),
            URLQueryItem(name: "state", value: state)
        ]
        if let source {
            items.append(URLQueryItem(name: "source", value: source.rawValue))
        }
        components?.queryItems = items
        return components?.url
    }

    private static func generateRandomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }
}
