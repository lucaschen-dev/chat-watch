import XCTest
@testable import WristAskCore

/// A watch-side auth service wired to a fake OpenAI.
struct Harness {
    let signer: TestSigner
    let clock = TestClock()
    let storage = InMemoryStorage()
    let transport = FakeTransport()
    let auth: AuthService

    init() throws {
        signer = try TestSigner()
        let clock = self.clock
        auth = AuthService(config: testConfig, storage: storage, transport: transport, now: { clock.now })
    }

    func idToken(nonce: String, clientID: String = "oaiapp_1", subject: String = "user-123") throws -> String {
        try signer.token(claims: [
            "iss": testConfig.issuer,
            "aud": clientID,
            "sub": subject,
            "email": "user@example.com",
            "nonce": nonce,
            "exp": clock.now.timeIntervalSince1970 + 3600,
        ])
    }

    func tokenBody(
        access: String, refresh: String?, idToken: String?,
        scope: String = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"
    ) -> [String: Any] {
        var body: [String: Any] = ["access_token": access, "token_type": "Bearer", "expires_in": 3600, "scope": scope]
        if let refresh { body["refresh_token"] = refresh }
        if let idToken { body["id_token"] = idToken }
        return body
    }

    /// Runs a complete first sign-in and returns the saved session.
    @discardableResult
    func signIn(scope: String = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke") async throws -> CredentialRecord {
        let request = try await auth.makeLoginAttempt()
        let idToken = try idToken(nonce: request.nonce, clientID: request.clientID ?? "oaiapp_1")
        let keys = signer.keySetJSON
        let body = tokenBody(access: "access-1", refresh: "refresh-1", idToken: idToken, scope: scope)
        transport.respond { req, _ in
            req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body)
        }
        return try await auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "code-1", state: request.state,
            clientID: request.clientID == nil ? "oaiapp_1" : nil,
            redirectURI: "http://127.0.0.1:1455/auth/callback", scope: nil
        ))
    }
}

final class AuthServiceTests: XCTestCase {
    private func assertThrows<T>(
        _ expected: AuthError, _ operation: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await operation()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? AuthError, expected, file: file, line: line)
        }
    }

    // MARK: First sign-in

    func testHostIDIsStableOpaqueUUIDURN() async throws {
        let harness = try Harness()
        let first = try await harness.auth.hostID()
        XCTAssertTrue(first.hasPrefix("urn:uuid:"))
        XCTAssertEqual(first, first.lowercased())
        let second = try await harness.auth.hostID()
        XCTAssertEqual(first, second)
        let request = try await harness.auth.makeLoginAttempt()
        XCTAssertEqual(request.hostID, first)
    }

    func testHandoffExchangesCodeWithTheWatchHeldVerifier() async throws {
        let harness = try Harness()
        let record = try await harness.signIn()

        XCTAssertEqual(record.clientID, "oaiapp_1")
        XCTAssertEqual(record.subject, "user-123")
        XCTAssertEqual(record.email, "user@example.com")
        XCTAssertEqual(record.accessToken, "access-1")
        XCTAssertEqual(record.refreshToken, "refresh-1")
        XCTAssertTrue(record.scopes.contains("chatgpt.tokens.use.direct"))

        let exchange = try XCTUnwrap(harness.transport.requests(to: "oauth/token").first)
        let fields = formFields(exchange)
        XCTAssertEqual(fields["grant_type"], "authorization_code")
        XCTAssertEqual(fields["client_id"], "oaiapp_1", "the issued ID, never dynamic_agent_client")
        XCTAssertEqual(fields["code"], "code-1")
        XCTAssertEqual(fields["redirect_uri"], "http://127.0.0.1:1455/auth/callback")
        XCTAssertEqual((fields["code_verifier"] ?? "").count >= 43, true)

        let snapshot = await harness.auth.snapshot()
        XCTAssertTrue(snapshot.isSignedIn)
        XCTAssertEqual(snapshot.registration?.clientID, "oaiapp_1")
        XCTAssertEqual(snapshot.registration?.needsPlanConsent, false)
    }

    func testVerifierMatchesTheChallengeGivenToThePhone() async throws {
        let harness = try Harness()
        let request = try await harness.auth.makeLoginAttempt()
        let idToken = try harness.idToken(nonce: request.nonce)
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: idToken)
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body) }
        _ = try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1",
            redirectURI: "http://127.0.0.1:1455/auth/callback", scope: nil
        ))
        let verifier = try XCTUnwrap(formFields(try XCTUnwrap(harness.transport.requests(to: "oauth/token").first))["code_verifier"])
        XCTAssertEqual(PKCE.challenge(for: verifier), request.codeChallenge)
    }

    func testDuplicateHandoffDoesNotRedeemTheCodeTwice() async throws {
        let harness = try Harness()
        let request = try await harness.auth.makeLoginAttempt()
        let idToken = try harness.idToken(nonce: request.nonce)
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: idToken)
        harness.transport.respond { req, _ in
            if req.url!.path.hasSuffix("jwks.json") { return .json(keys) }
            var reply = FakeTransport.Reply.json(body)
            reply.delay = 0.15
            return reply
        }
        let handoff = AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1",
            redirectURI: "http://127.0.0.1:1455/auth/callback", scope: nil
        )
        async let first = harness.auth.complete(handoff)
        async let second = harness.auth.complete(handoff)
        let (a, b) = try await (first, second)
        XCTAssertEqual(a, b)
        let third = try await harness.auth.complete(handoff) // a late redelivery
        XCTAssertEqual(third, a)
        XCTAssertEqual(harness.transport.requests(to: "oauth/token").count, 1)
    }

    func testRejectsHandoffsThatDoNotBelongToAnAttempt() async throws {
        let harness = try Harness()
        let request = try await harness.auth.makeLoginAttempt()
        await assertThrows(.unknownAttempt, try await harness.auth.complete(AuthHandoff(
            attemptID: "nope", code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )))
        await assertThrows(.stateMismatch, try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: "forged", clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )))
        await assertThrows(.registrationIncomplete, try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: nil, redirectURI: "r", scope: nil
        )))
        await assertThrows(.registrationIncomplete, try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "dynamic_agent_client", redirectURI: "r", scope: nil
        )))
        XCTAssertTrue(harness.transport.requests.isEmpty, "nothing may reach the network for a bad handoff")
    }

    func testRejectedCodeAndForgedIDTokenDoNotSignIn() async throws {
        let harness = try Harness()
        var request = try await harness.auth.makeLoginAttempt()
        let signingKeys = harness.signer.keySetJSON
        harness.transport.respond { req, _ in
            req.url!.path.hasSuffix("jwks.json") ? .json(signingKeys) : .json(["error": "invalid_grant"], status: 400)
        }
        await assertThrows(.codeRejected, try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )))

        request = try await harness.auth.makeLoginAttempt()
        let forged = try TestSigner().token(claims: [
            "iss": testConfig.issuer, "aud": "oaiapp_1", "sub": "attacker", "nonce": request.nonce,
            "exp": harness.clock.now.timeIntervalSince1970 + 3600,
        ])
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: forged)
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body) }
        await assertThrows(.invalidIDToken(.badSignature), try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )))
        let snapshot = await harness.auth.snapshot()
        XCTAssertFalse(snapshot.isSignedIn)
    }

    func testNetworkFailureKeepsTheAttemptSoTheCodeCanStillBeRedeemed() async throws {
        let harness = try Harness()
        let request = try await harness.auth.makeLoginAttempt()
        let handoff = AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )
        harness.transport.respond { _, _ in .failure(URLError(.notConnectedToInternet)) }
        do {
            _ = try await harness.auth.complete(handoff)
            XCTFail("expected a network error")
        } catch AuthError.network {
        }

        let idToken = try harness.idToken(nonce: request.nonce)
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: idToken)
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body) }
        let record = try await harness.auth.complete(handoff)
        XCTAssertEqual(record.accessToken, "a")
    }

    func testOnlyOpenAttemptsCountAsPending() async throws {
        let harness = try Harness()
        let unknown = await harness.auth.hasPendingAttempt("never-issued")
        XCTAssertFalse(unknown)

        let request = try await harness.auth.makeLoginAttempt()
        let open = await harness.auth.hasPendingAttempt(request.attemptID)
        XCTAssertTrue(open)

        // Once redeemed, a copy of the same result left in a queue is stale.
        let idToken = try harness.idToken(nonce: request.nonce)
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: idToken)
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body) }
        _ = try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        ))
        let spent = await harness.auth.hasPendingAttempt(request.attemptID)
        XCTAssertFalse(spent)
    }

    func testSigningKeysAreFetchedBeforeTheCodeIsSpent() async throws {
        let harness = try Harness()
        try await harness.signIn()
        let paths = harness.transport.requests.compactMap { $0.url?.lastPathComponent }
        XCTAssertEqual(paths, ["jwks.json", "token"])

        // If the keys cannot be fetched, the token endpoint is never called and the attempt survives.
        let second = try Harness()
        let request = try await second.auth.makeLoginAttempt()
        second.transport.respond { req, _ in
            req.url!.path.hasSuffix("jwks.json") ? .failure(URLError(.timedOut)) : .json(["error": "invalid_grant"], status: 400)
        }
        let handoff = AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        )
        do {
            _ = try await second.auth.complete(handoff)
            XCTFail("expected a network error")
        } catch AuthError.network {
        }
        XCTAssertTrue(second.transport.requests(to: "oauth/token").isEmpty)
    }

    func testSignInWithoutPlanPermissionIsNotUsableAndAsksForConsentNextTime() async throws {
        let harness = try Harness()
        do {
            try await harness.signIn(scope: "email openid profile")
            XCTFail("expected planUsageNotGranted")
        } catch {
            XCTAssertEqual(error as? AuthError, .planUsageNotGranted)
        }
        let snapshot = await harness.auth.snapshot()
        XCTAssertFalse(snapshot.isSignedIn)
        XCTAssertEqual(snapshot.registration?.needsPlanConsent, true)

        let retry = try await harness.auth.makeLoginAttempt()
        XCTAssertEqual(retry.clientID, "oaiapp_1", "reuse the issued client instead of registering again")
        XCTAssertTrue(retry.forceConsent)
    }

    // MARK: Renewal

    func testFreshTokenIsReturnedWithoutTouchingTheNetwork() async throws {
        let harness = try Harness()
        try await harness.signIn()
        let before = harness.transport.requests.count
        let token = try await harness.auth.validAccessToken()
        XCTAssertEqual(token, "access-1")
        XCTAssertEqual(harness.transport.requests.count, before)
    }

    func testExpiredTokenIsRenewedOnceAndBothTokensAreReplacedTogether() async throws {
        let harness = try Harness()
        try await harness.signIn()
        harness.clock.advance(3700)
        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { _, _ in
            var reply = FakeTransport.Reply.json(renewed)
            reply.delay = 0.1
            return reply
        }
        let before = harness.transport.requests(to: "oauth/token").count

        async let one = harness.auth.validAccessToken()
        async let two = harness.auth.validAccessToken()
        async let three = harness.auth.validAccessToken()
        let tokens = try await [one, two, three]
        XCTAssertEqual(tokens, ["access-2", "access-2", "access-2"])

        let refreshes = harness.transport.requests(to: "oauth/token").dropFirst(before)
        XCTAssertEqual(refreshes.count, 1, "a rotating refresh token must never be used by two requests")
        let fields = formFields(try XCTUnwrap(refreshes.first))
        XCTAssertEqual(fields["grant_type"], "refresh_token")
        XCTAssertEqual(fields["refresh_token"], "refresh-1")
        XCTAssertEqual(fields["client_id"], "oaiapp_1")
        XCTAssertNil(fields["scope"])

        let savedSnapshot = await harness.auth.snapshot()
        let saved = try XCTUnwrap(savedSnapshot.credentials)
        XCTAssertEqual(saved.accessToken, "access-2")
        XCTAssertEqual(saved.refreshToken, "refresh-2")
        XCTAssertEqual(saved.savedAt, harness.clock.now)
        XCTAssertNotNil(saved.idToken, "the ID token is kept as a hint for later sign-ins")

        // The next renewal must use the rotated token.
        harness.clock.advance(3700)
        let again = harness.tokenBody(access: "access-3", refresh: "refresh-3", idToken: nil)
        harness.transport.respond { _, _ in .json(again) }
        _ = try await harness.auth.validAccessToken()
        XCTAssertEqual(formFields(try XCTUnwrap(harness.transport.requests(to: "oauth/token").last))["refresh_token"], "refresh-2")
    }

    func testRenewsShortlyBeforeExpiryButNotBeforeEarliestRefresh() async throws {
        let harness = try Harness()
        let request = try await harness.auth.makeLoginAttempt()
        let idToken = try harness.idToken(nonce: request.nonce)
        let keys = harness.signer.keySetJSON
        var body = harness.tokenBody(access: "access-1", refresh: "refresh-1", idToken: idToken)
        body["earliest_refresh_at"] = harness.clock.now.timeIntervalSince1970 + 3500
        let firstBody = body
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(firstBody) }
        _ = try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: "oaiapp_1", redirectURI: "r", scope: nil
        ))

        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { _, _ in .json(renewed) }

        harness.clock.advance(3400) // inside the 5-minute window, but before earliest_refresh_at
        let early = try await harness.auth.validAccessToken()
        XCTAssertEqual(early, "access-1")

        harness.clock.advance(150) // past earliest_refresh_at, still before expiry
        let renewedToken = try await harness.auth.validAccessToken()
        XCTAssertEqual(renewedToken, "access-2")
    }

    func testRejectedTokenForcesRenewalOnlyIfItIsStillTheSavedOne() async throws {
        let harness = try Harness()
        try await harness.signIn()
        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { _, _ in .json(renewed) }
        let before = harness.transport.requests(to: "oauth/token").count

        let first = try await harness.auth.validAccessToken(rejecting: "access-1")
        XCTAssertEqual(first, "access-2")
        // A second caller that was also refused with the old token just gets the new one.
        let second = try await harness.auth.validAccessToken(rejecting: "access-1")
        XCTAssertEqual(second, "access-2")
        XCTAssertEqual(harness.transport.requests(to: "oauth/token").count - before, 1)
    }

    func testDeadRefreshTokenEndsTheSessionButKeepsTheAccountForReauthorization() async throws {
        for code in ["invalid_grant", "refresh_token_reused", "refresh_token_expired", "refresh_token_invalidated"] {
            let harness = try Harness()
            try await harness.signIn()
            harness.clock.advance(3700)
            harness.transport.respond { _, _ in .json(["error": code], status: 400) }
            await assertThrows(.reconnectRequired, try await harness.auth.validAccessToken())

            let snapshot = await harness.auth.snapshot()
            XCTAssertFalse(snapshot.isSignedIn, code)
            XCTAssertEqual(snapshot.registration?.clientID, "oaiapp_1")
            await assertThrows(.reconnectRequired, try await harness.auth.validAccessToken())

            let next = try await harness.auth.makeLoginAttempt()
            XCTAssertEqual(next.clientID, "oaiapp_1")
            XCTAssertNotNil(next.idTokenHint)
            XCTAssertEqual(next.loginHint, "user@example.com")
        }
    }

    func testTemporaryFailuresNeverEraseCredentials() async throws {
        let harness = try Harness()
        try await harness.signIn()
        harness.clock.advance(3700)

        harness.transport.respond { _, _ in .failure(URLError(.timedOut)) }
        do {
            _ = try await harness.auth.validAccessToken()
            XCTFail("expected a network error")
        } catch AuthError.network {
        }
        harness.transport.respond { _, _ in .json(["detail": "upstream"], status: 503) }
        await assertThrows(.oauth(code: nil, message: "upstream", status: 503), try await harness.auth.validAccessToken())

        let savedSnapshot = await harness.auth.snapshot()
        let saved = try XCTUnwrap(savedSnapshot.credentials)
        XCTAssertEqual(saved.refreshToken, "refresh-1")

        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { _, _ in .json(renewed) }
        let token = try await harness.auth.validAccessToken()
        XCTAssertEqual(token, "access-2")
    }

    // MARK: Returning and leaving

    func testReauthorizationMustReturnTheSameAccount() async throws {
        let harness = try Harness()
        try await harness.signIn()
        harness.clock.advance(3700)
        harness.transport.respond { _, _ in .json(["error": "invalid_grant"], status: 400) }
        _ = try? await harness.auth.validAccessToken()

        let request = try await harness.auth.makeLoginAttempt()
        let stranger = try harness.idToken(nonce: request.nonce, subject: "someone-else")
        let keys = harness.signer.keySetJSON
        let body = harness.tokenBody(access: "a", refresh: "r", idToken: stranger)
        harness.transport.respond { req, _ in req.url!.path.hasSuffix("jwks.json") ? .json(keys) : .json(body) }
        await assertThrows(.identityMismatch, try await harness.auth.complete(AuthHandoff(
            attemptID: request.attemptID, code: "c", state: request.state, clientID: nil, redirectURI: "r", scope: nil
        )))
        let afterStranger = await harness.auth.snapshot()
        XCTAssertFalse(afterStranger.isSignedIn)

        // A callback that names a different client is refused before any exchange.
        let second = try await harness.auth.makeLoginAttempt()
        await assertThrows(.clientMismatch, try await harness.auth.complete(AuthHandoff(
            attemptID: second.attemptID, code: "c", state: second.state, clientID: "oaiapp_other", redirectURI: "r", scope: nil
        )))

        // The right account signs back in with the saved client.
        let record = try await harness.signIn()
        XCTAssertEqual(record.clientID, "oaiapp_1")
        XCTAssertEqual(record.subject, "user-123")
    }

    func testSignOutRevokesThenClearsTokensButRemembersTheRegistration() async throws {
        let harness = try Harness()
        try await harness.signIn()
        harness.transport.respond { _, _ in FakeTransport.Reply(status: 200) }
        let confirmed = await harness.auth.signOut()
        XCTAssertTrue(confirmed)

        let revoke = try XCTUnwrap(harness.transport.requests(to: "oauth/revoke").last)
        XCTAssertEqual(formFields(revoke), ["token": "refresh-1", "token_type_hint": "refresh_token", "client_id": "oaiapp_1"])

        let snapshot = await harness.auth.snapshot()
        XCTAssertFalse(snapshot.isSignedIn)
        XCTAssertEqual(snapshot.registration?.clientID, "oaiapp_1")
        XCTAssertNil(snapshot.registration?.idTokenHint, "no ID-token hint after an explicit sign-out")

        let next = try await harness.auth.makeLoginAttempt()
        XCTAssertEqual(next.clientID, "oaiapp_1")
        XCTAssertNil(next.idTokenHint)
    }

    func testSignOutStillClearsLocallyWhenRevocationCannotBeConfirmed() async throws {
        let harness = try Harness()
        try await harness.signIn()
        harness.transport.respond { _, _ in .failure(URLError(.notConnectedToInternet)) }
        let confirmed = await harness.auth.signOut()
        XCTAssertFalse(confirmed)
        let snapshot = await harness.auth.snapshot()
        XCTAssertFalse(snapshot.isSignedIn)
    }

    func testForgettingTheAccountStartsOverButKeepsTheHost() async throws {
        let harness = try Harness()
        try await harness.signIn()
        let host = try await harness.auth.hostID()
        await harness.auth.forgetAccount()

        let snapshot = await harness.auth.snapshot()
        XCTAssertNil(snapshot.credentials)
        XCTAssertNil(snapshot.registration)
        await assertThrows(.notSignedIn, try await harness.auth.validAccessToken())

        let next = try await harness.auth.makeLoginAttempt()
        XCTAssertNil(next.clientID)
        XCTAssertEqual(next.hostID, host)
    }

    func testSessionSurvivesARestart() async throws {
        let harness = try Harness()
        try await harness.signIn()
        let clock = harness.clock
        let relaunched = AuthService(config: testConfig, storage: harness.storage, transport: harness.transport, now: { clock.now })
        let token = try await relaunched.validAccessToken()
        XCTAssertEqual(token, "access-1")
    }
}
