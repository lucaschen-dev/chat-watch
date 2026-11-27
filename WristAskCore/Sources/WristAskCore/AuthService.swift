import Foundation

public enum AuthError: Error, Equatable {
    /// No account has ever been connected on this watch.
    case notSignedIn
    /// The saved session can no longer be renewed; the user has to authorize again.
    case reconnectRequired
    case unknownAttempt
    case stateMismatch
    /// A first registration came back without an issued client ID.
    case registrationIncomplete
    case clientMismatch
    /// The authorization code was refused (`invalid_grant`).
    case codeRejected
    /// Signed in, but without permission to use the ChatGPT plan.
    case planUsageNotGranted
    /// A re-authorization returned a different account than the saved one.
    case identityMismatch
    case invalidIDToken(IDTokenError)
    case oauth(code: String?, message: String?, status: Int)
    case network(String)
}

public struct AuthSnapshot: Sendable, Equatable {
    public let credentials: CredentialRecord?
    public let registration: AccountRegistration?

    public var isSignedIn: Bool { credentials != nil }
    public var email: String? { credentials?.email ?? registration?.email }
}

/// Owns the watch's ChatGPT session: creating sign-in attempts, redeeming the
/// authorization code the iPhone hands over, renewing tokens, and signing out.
public actor AuthService {
    private let config: ServiceConfig
    private let vault: AuthVault
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date

    private var refreshTask: Task<CredentialRecord, Error>?
    private var redemptions: [String: Task<CredentialRecord, Error>] = [:]
    private var cachedKeys: JWKSet?

    public init(
        config: ServiceConfig,
        storage: SecureStorage,
        transport: HTTPTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.vault = AuthVault(storage: storage)
        self.transport = transport
        self.now = now
    }

    // MARK: State

    public func snapshot() -> AuthSnapshot {
        AuthSnapshot(
            credentials: try? vault.credentials(),
            registration: try? vault.registration()
        )
    }

    public func hostID() throws -> String {
        try vault.hostID()
    }

    // MARK: Signing in

    /// Creates and stores a fresh attempt, returning the part the iPhone needs.
    /// Older attempts stay redeemable for a while so an in-flight authorization still lands.
    public func makeLoginAttempt() throws -> LoginRequest {
        let registration = try vault.registration()
        let attempt = LoginAttempt(
            id: UUID().uuidString,
            state: RandomToken.urlSafe(),
            nonce: RandomToken.urlSafe(),
            codeVerifier: PKCE.makeVerifier(),
            hostID: try vault.hostID(),
            createdAt: now(),
            existingClientID: registration?.clientID,
            expectedSubject: registration?.subject,
            idTokenHint: registration?.idTokenHint,
            loginHint: registration?.email,
            forceConsent: registration?.needsPlanConsent ?? false
        )
        let current = now()
        var pending = try vault.pendingAttempts().filter { current.timeIntervalSince($0.createdAt) < 3600 }
        pending.append(attempt)
        if pending.count > 4 { pending.removeFirst(pending.count - 4) }
        try vault.setPendingAttempts(pending)
        return attempt.request
    }

    /// Whether a handoff for this attempt could still be redeemed. Lets the watch
    /// quietly ignore a stale result that was left queued from an earlier sign-in.
    public func hasPendingAttempt(_ attemptID: String) -> Bool {
        if redemptions[attemptID] != nil { return true }
        return ((try? vault.pendingAttempts()) ?? []).contains { $0.id == attemptID }
    }

    /// Redeems the authorization code from the iPhone. Safe to call twice for the
    /// same attempt: a duplicate joins the running exchange or returns the saved session.
    public func complete(_ handoff: AuthHandoff) async throws -> CredentialRecord {
        if let running = redemptions[handoff.attemptID] {
            return try await running.value
        }
        if try vault.completedAttempts().contains(handoff.attemptID), let saved = try vault.credentials() {
            return saved
        }
        let task = Task {
            // WatchConnectivity can deliver a handoff while the watch app is
            // in the background. Keep the exchange alive from the key fetch
            // through credential storage.
            try await ExpiringActivity.run("Finishing ChatGPT sign-in") {
                try await self.redeem(handoff)
            }
        }
        redemptions[handoff.attemptID] = task
        defer { redemptions[handoff.attemptID] = nil }
        return try await task.value
    }

    private func redeem(_ handoff: AuthHandoff) async throws -> CredentialRecord {
        guard let attempt = try vault.pendingAttempts().first(where: { $0.id == handoff.attemptID }) else {
            throw AuthError.unknownAttempt
        }
        guard attempt.state == handoff.state else { throw AuthError.stateMismatch }

        let clientID: String
        if let existing = attempt.existingClientID {
            if let supplied = handoff.clientID, supplied != existing { throw AuthError.clientMismatch }
            clientID = existing
        } else {
            guard let supplied = handoff.clientID, !supplied.isEmpty, supplied != AppIdentity.registrationClientID else {
                throw AuthError.registrationIncomplete
            }
            clientID = supplied
        }

        // Fetch the signing keys first. If the network is down this fails before
        // the single-use code is spent, so the same handoff can simply be retried.
        _ = try await loadKeys(forceReload: false)

        let request = TokenRequest.authorizationCode(
            config: config,
            clientID: clientID,
            code: handoff.code,
            codeVerifier: attempt.codeVerifier,
            redirectURI: handoff.redirectURI
        )
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            // Nothing reached the server for certain; keep the attempt so a retry can redeem the code.
            throw AuthError.network(error.localizedDescription)
        }

        // The server has answered, so the single-use code is spent either way.
        try discard(attemptID: attempt.id)

        guard response.statusCode == 200, let tokens = TokenResponse(data: data) else {
            let body = ServerErrorBody(data: data)
            if body.code == "invalid_grant" { throw AuthError.codeRejected }
            throw AuthError.oauth(code: body.code, message: body.message, status: response.statusCode)
        }
        guard let idToken = tokens.idToken else { throw AuthError.invalidIDToken(.malformed) }

        let claims = try await validate(idToken, clientID: clientID, nonce: attempt.nonce)
        if let expected = attempt.expectedSubject, expected != claims.subject {
            throw AuthError.identityMismatch
        }

        let scopes = (tokens.scope ?? handoff.scope ?? "")
            .split(separator: " ")
            .map(String.init)
            .sorted()
        let planGranted = scopes.contains(AppIdentity.planScope)

        try vault.setRegistration(AccountRegistration(
            clientID: clientID,
            subject: claims.subject,
            email: claims.email,
            idTokenHint: idToken,
            needsPlanConsent: !planGranted
        ))
        guard planGranted else { throw AuthError.planUsageNotGranted }

        let record = CredentialRecord(
            email: claims.email,
            issuer: claims.issuer,
            subject: claims.subject,
            clientID: clientID,
            hostID: attempt.hostID,
            idToken: idToken,
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            tokenType: tokens.tokenType,
            expiresIn: tokens.expiresIn,
            scopes: scopes,
            savedAt: now(),
            earliestRefreshAt: tokens.earliestRefreshAt
        )
        try vault.setCredentials(record)

        var completed = try vault.completedAttempts()
        completed.append(attempt.id)
        if completed.count > 8 { completed.removeFirst(completed.count - 8) }
        try vault.setCompletedAttempts(completed)
        return record
    }

    private func discard(attemptID: String) throws {
        var pending = try vault.pendingAttempts()
        pending.removeAll { $0.id == attemptID }
        try vault.setPendingAttempts(pending)
    }

    private func validate(_ idToken: String, clientID: String, nonce: String) async throws -> IDTokenClaims {
        for pass in 0..<2 {
            let keys = try await loadKeys(forceReload: pass == 1)
            do {
                return try IDTokenValidator.validate(
                    idToken, keys: keys, issuer: config.issuer, audience: clientID, nonce: nonce, now: now()
                )
            } catch IDTokenError.unknownKey where pass == 0 {
                continue // the signing key may have rotated since we cached the set
            } catch let error as IDTokenError {
                throw AuthError.invalidIDToken(error)
            }
        }
        throw AuthError.invalidIDToken(.unknownKey)
    }

    private func loadKeys(forceReload: Bool) async throws -> JWKSet {
        if !forceReload, let cachedKeys { return cachedKeys }
        var request = URLRequest(url: config.jwksURL)
        request.timeoutInterval = 30
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw AuthError.network(error.localizedDescription)
        }
        guard response.statusCode == 200, let keys = try? JSONDecoder().decode(JWKSet.self, from: data) else {
            throw AuthError.oauth(code: "jwks_unavailable", message: nil, status: response.statusCode)
        }
        cachedKeys = keys
        return keys
    }

    // MARK: Using and renewing the session

    /// Returns an access token that is good to use, renewing it first when it is
    /// about to expire. Pass `rejecting` with a token the API just refused to
    /// force a renewal of that exact token.
    public func validAccessToken(rejecting rejected: String? = nil) async throws -> String {
        guard let record = try vault.credentials() else {
            throw (try vault.registration()) == nil ? AuthError.notSignedIn : AuthError.reconnectRequired
        }
        let mustRefresh = rejected.map { $0 == record.accessToken } ?? shouldRefresh(record)
        guard mustRefresh else { return record.accessToken }
        return try await refreshed(from: record).accessToken
    }

    private func shouldRefresh(_ record: CredentialRecord) -> Bool {
        let current = now()
        if current >= record.accessTokenExpiry { return true }
        guard current >= record.accessTokenExpiry.addingTimeInterval(-300) else { return false }
        if let earliest = record.earliestRefreshAt, current < earliest { return false }
        return true
    }

    /// Refresh tokens rotate, so every caller shares one in-flight renewal.
    private func refreshed(from record: CredentialRecord) async throws -> CredentialRecord {
        if let running = refreshTask {
            return try await running.value
        }
        let task = Task { try await self.performRefresh(record) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(_ record: CredentialRecord) async throws -> CredentialRecord {
        guard let refreshToken = record.refreshToken else {
            try expireSession(record)
            throw AuthError.reconnectRequired
        }
        let request = TokenRequest.refresh(config: config, clientID: record.clientID, refreshToken: refreshToken)
        let transport = self.transport
        let vault = self.vault
        let stamp = now()

        return try await ExpiringActivity.run("Renewing ChatGPT session") {
            let (data, response): (Data, HTTPURLResponse)
            do {
                (data, response) = try await transport.data(for: request)
            } catch {
                throw AuthError.network(error.localizedDescription)
            }

            if response.statusCode == 200, let tokens = TokenResponse(data: data) {
                var updated = record
                updated.accessToken = tokens.accessToken
                updated.refreshToken = tokens.refreshToken ?? refreshToken
                updated.tokenType = tokens.tokenType
                updated.expiresIn = tokens.expiresIn
                updated.savedAt = stamp
                updated.earliestRefreshAt = tokens.earliestRefreshAt
                if let scope = tokens.scope {
                    updated.scopes = scope.split(separator: " ").map(String.init).sorted()
                }
                if let idToken = tokens.idToken {
                    updated.idToken = idToken
                }
                try vault.setCredentials(updated)
                return updated
            }

            let body = ServerErrorBody(data: data)
            if let code = body.code, RefreshFailure.terminalCodes.contains(code) {
                try vault.clearCredentials()
                if var registration = try vault.registration() {
                    registration.idTokenHint = record.idToken
                    try vault.setRegistration(registration)
                }
                throw AuthError.reconnectRequired
            }
            throw AuthError.oauth(code: body.code, message: body.message, status: response.statusCode)
        }
    }

    private func expireSession(_ record: CredentialRecord) throws {
        try vault.clearCredentials()
        if var registration = try vault.registration() {
            registration.idTokenHint = record.idToken
            try vault.setRegistration(registration)
        }
    }

    /// Call when the API confirms the session is gone (for example the user
    /// disconnected the app in ChatGPT settings).
    public func markSessionRevoked() {
        guard let record = try? vault.credentials() else { return }
        try? expireSession(record)
    }

    // MARK: Signing out

    /// Revokes the renewable session, then clears the tokens. The account/client
    /// mapping is kept so the next sign-in reuses the same registration.
    /// Returns whether OpenAI confirmed the revocation.
    @discardableResult
    public func signOut() async -> Bool {
        refreshTask?.cancel()
        guard let record = try? vault.credentials() else { return true }

        var confirmed = record.refreshToken == nil
        if let refreshToken = record.refreshToken {
            let request = TokenRequest.revoke(config: config, clientID: record.clientID, refreshToken: refreshToken)
            for delay in [0.0, 0.8, 2.0] {
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard let (_, response) = try? await transport.data(for: request) else { continue }
                if response.statusCode == 200 {
                    confirmed = true
                    break
                }
                if response.statusCode < 500 { break } // retrying will not change a 4xx
            }
        }

        try? vault.clearCredentials()
        if var registration = try? vault.registration() {
            registration.idTokenHint = nil
            try? vault.setRegistration(registration)
        }
        return confirmed
    }

    /// Drops the saved account entirely so the next sign-in registers from scratch
    /// (for example to switch to a different ChatGPT account). The host ID is kept.
    public func forgetAccount() {
        try? vault.clearCredentials()
        try? vault.clearRegistration()
        try? vault.setPendingAttempts([])
        try? vault.setCompletedAttempts([])
    }
}

#if DEBUG
public extension AuthService {
    /// Debug builds only: plants a signed-in session so the interface can be
    /// previewed and UI-tested without contacting OpenAI. The tokens are fake.
    func installDemoSession(email: String) throws {
        try vault.setRegistration(AccountRegistration(
            clientID: "oaiapp_demo", subject: "demo-user", email: email, idTokenHint: nil, needsPlanConsent: false
        ))
        try vault.setCredentials(CredentialRecord(
            email: email, issuer: "demo", subject: "demo-user", clientID: "oaiapp_demo", hostID: try vault.hostID(),
            idToken: nil, accessToken: "demo-access-token", refreshToken: nil, tokenType: "Bearer",
            expiresIn: 10 * 365 * 24 * 3600, scopes: AppIdentity.scopes.split(separator: " ").map(String.init).sorted(),
            savedAt: now(), earliestRefreshAt: nil
        ))
    }
}
#endif
