import XCTest
@testable import WristAskCore

final class ProtocolTests: XCTestCase {
    func testPairedAppearancePreservesExistingHistorySettings() throws {
        let syncID = UUID()
        let deletedID = UUID()
        let original = Data("""
        {"language":"zh-Hant","historySyncID":"\(syncID)","deletedConversationIDs":["\(deletedID)"]}
        """.utf8)

        var settings = try XCTUnwrap(PairingMessage.decode(PairedSettings.self, from: original))
        XCTAssertNil(settings.appearance)
        settings.appearance = .dark

        let updated = try XCTUnwrap(PairingMessage.decode(PairedSettings.self, from: PairingMessage.encode(settings)))
        XCTAssertEqual(updated.language, "zh-Hant")
        XCTAssertEqual(updated.appearance, .dark)
        XCTAssertEqual(updated.historySyncID, syncID)
        XCTAssertEqual(updated.deletedConversationIDs, [deletedID])
    }

    func testPKCEChallengeMatchesRFC7636Vector() {
        XCTAssertEqual(
            PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testServiceConfigurationForCurrentBuild() throws {
        #if DEBUG
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "wristask-tests-\(UUID().uuidString)"))
        XCTAssertEqual(ServiceConfig.current(defaults: defaults, environment: [:]), .production)
        XCTAssertEqual(ServiceConfig.current(defaults: defaults, environment: ["WRISTASK_MOCK_PORT": "nope"]), .production)

        let fromEnvironment = ServiceConfig.current(defaults: defaults, environment: ["WRISTASK_MOCK_PORT": "8787"])
        XCTAssertEqual(fromEnvironment.tokenURL.absoluteString, "http://127.0.0.1:8787/api/accounts/oauth/token")
        XCTAssertEqual(fromEnvironment.responsesURL.absoluteString, "http://127.0.0.1:8787/v1/responses")
        XCTAssertEqual(fromEnvironment.issuer, "http://127.0.0.1:8787")

        defaults.set(9000, forKey: "mockPort")
        let fromArgument = ServiceConfig.current(defaults: defaults, environment: ["WRISTASK_MOCK_PORT": "8787"])
        XCTAssertEqual(fromArgument.modelsURL.absoluteString, "http://127.0.0.1:9000/v1/models")
        #else
        XCTAssertEqual(ServiceConfig.current(), .production)
        #endif
    }

    func testVerifierIsURLSafeAndLongEnough() {
        let verifier = PKCE.makeVerifier()
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertNotEqual(verifier, PKCE.makeVerifier())
    }

    private func request(clientID: String? = nil, forceConsent: Bool = false) -> LoginRequest {
        LoginRequest(
            attemptID: "attempt-1", state: "state value/+", nonce: "nonce-1", codeChallenge: "challenge-1",
            hostID: "urn:uuid:0b0f5c2e-0000-4000-8000-000000000001", clientID: clientID,
            idTokenHint: clientID == nil ? nil : "header.payload.sig", loginHint: clientID == nil ? nil : "user@example.com",
            forceConsent: forceConsent, createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func query(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            result[item.name] = item.value
        }
        return result
    }

    func testFirstRegistrationAuthorizeURL() {
        let url = AuthorizeURL.make(
            config: .production, request: request(), redirectURI: "http://127.0.0.1:1455/auth/callback"
        )
        XCTAssertTrue(url.absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?"))
        let items = query(url)
        XCTAssertEqual(items["client_id"], "dynamic_agent_client")
        XCTAssertEqual(items["agent_name_hint"], "Chat Watch")
        XCTAssertEqual(items["ext_agent_host_id"], "urn:uuid:0b0f5c2e-0000-4000-8000-000000000001")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:1455/auth/callback")
        XCTAssertEqual(items["scope"], "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        XCTAssertEqual(items["resource"], "https://api.openai.com/v1")
        XCTAssertEqual(items["state"], "state value/+")
        XCTAssertEqual(items["nonce"], "nonce-1")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], "challenge-1")
        XCTAssertNil(items["id_token_hint"])
        XCTAssertNil(items["prompt"])
        // Every value is strictly percent-encoded.
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback"))
        XCTAssertTrue(url.absoluteString.contains("state=state%20value%2F%2B"))
    }

    func testReauthorizationAuthorizeURLReusesIssuedClient() {
        let url = AuthorizeURL.make(
            config: .production, request: request(clientID: "oaiapp_123", forceConsent: true),
            redirectURI: "http://127.0.0.1:54321/auth/callback"
        )
        let items = query(url)
        XCTAssertEqual(items["client_id"], "oaiapp_123")
        XCTAssertNil(items["agent_name_hint"], "the name hint belongs to first registration only")
        XCTAssertEqual(items["id_token_hint"], "header.payload.sig")
        XCTAssertEqual(items["login_hint"], "user@example.com")
        XCTAssertEqual(items["prompt"], "consent")
    }

    func testCallbackParsesSuccessfulRegistration() throws {
        let head = "GET /auth/callback?code=abc%2B123&scope=chatgpt.tokens.use.direct+email+offline_access&state=s1&client_id=oaiapp_9 HTTP/1.1\r\nHost: 127.0.0.1:1455\r\n\r\n"
        let query = try XCTUnwrap(CallbackQuery(requestHead: head))
        XCTAssertTrue(query.isCallbackPath)
        XCTAssertEqual(
            try CallbackEvaluator.evaluate(query, expectedState: "s1"),
            .authorized(code: "abc+123", clientID: "oaiapp_9", scope: "chatgpt.tokens.use.direct email offline_access")
        )
    }

    func testCallbackRejectsWrongState() throws {
        let query = try XCTUnwrap(CallbackQuery(target: "/auth/callback?code=abc&state=other"))
        XCTAssertThrowsError(try CallbackEvaluator.evaluate(query, expectedState: "s1")) { error in
            XCTAssertEqual(error as? CallbackError, .stateMismatch)
        }
    }

    func testCallbackReportsDeniedConsentAfterCheckingState() throws {
        let query = try XCTUnwrap(CallbackQuery(target: "/auth/callback?error=access_denied&state=s1"))
        XCTAssertEqual(
            try CallbackEvaluator.evaluate(query, expectedState: "s1"),
            .denied(error: "access_denied", description: nil)
        )
        XCTAssertThrowsError(try CallbackEvaluator.evaluate(query, expectedState: "nope"))
    }

    func testOtherPathsAreNotTheCallback() throws {
        XCTAssertFalse(try XCTUnwrap(CallbackQuery(target: "/callback?code=abc&state=s1")).isCallbackPath)
        XCTAssertFalse(try XCTUnwrap(CallbackQuery(target: "/favicon.ico")).isCallbackPath)
        XCTAssertNil(CallbackQuery(requestHead: "POST /auth/callback HTTP/1.1"))
    }

    func testTokenRequestsAreFormEncodedWithoutSecret() {
        let exchange = TokenRequest.authorizationCode(
            config: .production, clientID: "oaiapp_1", code: "c/1+", codeVerifier: "verifier",
            redirectURI: "http://127.0.0.1:1455/auth/callback"
        )
        XCTAssertEqual(exchange.url?.absoluteString, "https://auth.openai.com/api/accounts/oauth/token")
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertEqual(exchange.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(formFields(exchange), [
            "grant_type": "authorization_code",
            "client_id": "oaiapp_1",
            "code": "c/1+",
            "code_verifier": "verifier",
            "redirect_uri": "http://127.0.0.1:1455/auth/callback",
            "resource": "https://api.openai.com/v1",
        ])

        let refresh = TokenRequest.refresh(config: .production, clientID: "oaiapp_1", refreshToken: "r1")
        XCTAssertEqual(formFields(refresh), [
            "grant_type": "refresh_token",
            "client_id": "oaiapp_1",
            "refresh_token": "r1",
            "resource": "https://api.openai.com/v1",
        ])

        let revoke = TokenRequest.revoke(config: .production, clientID: "oaiapp_1", refreshToken: "r1")
        XCTAssertEqual(revoke.url?.absoluteString, "https://auth.openai.com/api/accounts/oauth/revoke")
        XCTAssertEqual(formFields(revoke), ["token": "r1", "token_type_hint": "refresh_token", "client_id": "oaiapp_1"])
    }

    func testTokenResponseReadsEarliestRefreshInEitherForm() throws {
        let numeric = try XCTUnwrap(TokenResponse(data: Data(#"{"access_token":"a","refresh_token":"r","id_token":"i","token_type":"Bearer","expires_in":3600,"scope":"openid","earliest_refresh_at":1790032532}"#.utf8)))
        XCTAssertEqual(numeric.earliestRefreshAt, Date(timeIntervalSince1970: 1_790_032_532))
        XCTAssertEqual(numeric.expiresIn, 3600)

        let iso = try XCTUnwrap(TokenResponse(data: Data(#"{"access_token":"a","earliest_refresh_at":"2026-09-21T20:35:32Z"}"#.utf8)))
        XCTAssertEqual(iso.earliestRefreshAt, ISO8601DateFormatter().date(from: "2026-09-21T20:35:32Z"))
        XCTAssertNotNil(iso.earliestRefreshAt)
        XCTAssertNil(iso.refreshToken)

        XCTAssertNil(TokenResponse(data: Data(#"{"error":"invalid_grant"}"#.utf8)))
    }

    func testServerErrorBodyUnderstandsEveryShape() {
        XCTAssertEqual(
            ServerErrorBody(data: Data(#"{"error":"invalid_grant","error_description":"expired"}"#.utf8)),
            ServerErrorBody(code: "invalid_grant", message: "expired")
        )
        XCTAssertEqual(
            ServerErrorBody(data: Data(#"{"error":{"code":"subscription_sharing_unsupported_capability","message":"no","param":"tools"}}"#.utf8)),
            ServerErrorBody(code: "subscription_sharing_unsupported_capability", message: "no", param: "tools")
        )
        XCTAssertEqual(
            ServerErrorBody(data: Data(#"{"detail":"Direct routing unavailable"}"#.utf8)),
            ServerErrorBody(message: "Direct routing unavailable")
        )
        XCTAssertEqual(ServerErrorBody(data: Data("Bad Gateway".utf8)), ServerErrorBody(message: "Bad Gateway"))
    }

    func testModelCatalogKeepsListedModelsInServerOrder() throws {
        let json = #"{"models":[{"slug":"gpt-b","display_name":"GPT B","visibility":"list"},{"slug":"gpt-hidden","display_name":"Hidden","visibility":"hide"},{"slug":"gpt-a","display_name":"GPT A","visibility":"list"}]}"#
        XCTAssertEqual(try XCTUnwrap(ModelCatalog.parse(Data(json.utf8))), [
            ChatModelInfo(slug: "gpt-b", displayName: "GPT B"),
            ChatModelInfo(slug: "gpt-a", displayName: "GPT A"),
        ])
        XCTAssertNil(ModelCatalog.parse(Data("[]".utf8)))
    }

    func testResponsesBodyFollowsPlanUsageRules() throws {
        let body = ResponsesRequest.body(
            model: "gpt-a",
            turns: [ChatTurn(role: .user, text: "你好"), ChatTurn(role: .assistant, text: "你好！"), ChatTurn(role: .user, text: "再说一次")],
            instructions: "Be brief."
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "gpt-a")
        XCTAssertEqual(object["store"] as? Bool, false)
        XCTAssertEqual(object["stream"] as? Bool, true)
        XCTAssertEqual(object["instructions"] as? String, "Be brief.")
        let input = try XCTUnwrap(object["input"] as? [[String: String]])
        XCTAssertEqual(input.map { $0["role"] }, ["user", "assistant", "user"])
        XCTAssertEqual(input.last?["content"], "再说一次")
        // Fields this flow rejects must never be sent.
        for forbidden in ["previous_response_id", "max_output_tokens", "temperature", "metadata", "user", "truncation"] {
            XCTAssertNil(object[forbidden], forbidden)
        }
    }

    func testSSEDecoding() {
        XCTAssertEqual(SSE.decode(line: #"data: {"type":"response.output_text.delta","delta":"你"}"#), .textDelta("你"))
        XCTAssertEqual(SSE.decode(line: #"data:{"type":"response.completed","response":{}}"#), .completed)
        XCTAssertEqual(
            SSE.decode(line: #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}}"#),
            .failed(ServerErrorBody(code: "subscription_sharing_usage_limit_exceeded", message: "limit"))
        )
        XCTAssertEqual(
            SSE.decode(line: #"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#),
            .incomplete(reason: "max_output_tokens")
        )
        XCTAssertEqual(SSE.decode(line: #"data: {"type":"response.created"}"#), .other("response.created"))
        XCTAssertNil(SSE.decode(line: "event: response.completed"))
        XCTAssertNil(SSE.decode(line: "data: [DONE]"))
        XCTAssertNil(SSE.decode(line: ""))
    }

    func testPairingPayloadsRoundTripAndHideTheVerifier() throws {
        let attempt = LoginAttempt(
            id: "a1", state: "s", nonce: "n", codeVerifier: "super-secret-verifier", hostID: "urn:uuid:x",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000), existingClientID: nil, expectedSubject: nil,
            idTokenHint: nil, loginHint: nil, forceConsent: false
        )
        let data = try XCTUnwrap(PairingMessage.encode(attempt.request))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("super-secret-verifier"))
        let decoded = try XCTUnwrap(PairingMessage.decode(LoginRequest.self, from: data))
        XCTAssertEqual(decoded, attempt.request)
        XCTAssertEqual(decoded.codeChallenge, PKCE.challenge(for: "super-secret-verifier"))
        XCTAssertNil(PairingMessage.decode(LoginRequest.self, from: "not data"))
    }
}
