import XCTest
@testable import WristAskCore

final class ChatAPITests: XCTestCase {
    private func signedIn() async throws -> (Harness, ChatAPI) {
        let harness = try Harness()
        try await harness.signIn()
        return (harness, ChatAPI(config: testConfig, transport: harness.transport, auth: harness.auth))
    }

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
        var text = ""
        for try await delta in stream { text += delta }
        return text
    }

    private let turns = [ChatTurn(role: .user, text: "你好")]

    func testListsModelsWithTheSavedAccessToken() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in
            .json(["models": [
                ["slug": "gpt-a", "display_name": "GPT A", "visibility": "list"],
                ["slug": "gpt-internal", "display_name": "Internal", "visibility": "hide"],
            ]])
        }
        let models = try await api.listModels()
        XCTAssertEqual(models, [ChatModelInfo(slug: "gpt-a", displayName: "GPT A")])
        let request = try XCTUnwrap(harness.transport.requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://api.test/v1/models")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
    }

    func testStreamsDeltasAndFinishesOnlyAfterCompleted() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in
            .stream([
                "event: response.created",
                #"data: {"type":"response.created"}"#,
                #"data: {"type":"response.output_text.delta","delta":"你好"}"#,
                #"data: {"type":"response.output_text.delta","delta":"，手表"}"#,
                #"data: {"type":"response.completed","response":{}}"#,
            ])
        }
        let text = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: "brief"))
        XCTAssertEqual(text, "你好，手表")

        let request = try XCTUnwrap(harness.transport.requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://api.test/v1/responses")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
    }

    func testStreamThatEndsWithoutCompletedIsAnError() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in
            .stream([#"data: {"type":"response.output_text.delta","delta":"半句"}"#])
        }
        var received = ""
        do {
            for try await delta in api.streamReply(model: "gpt-a", turns: turns, instructions: nil) { received += delta }
            XCTFail("expected an interruption")
        } catch {
            XCTAssertEqual(error as? ChatAPIError, .interrupted)
        }
        XCTAssertEqual(received, "半句", "the partial text is still delivered")
    }

    func testUsageLimitArrivingMidStreamSurfacesItsCode() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in
            .stream([
                #"data: {"type":"response.output_text.delta","delta":"开头"}"#,
                #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}}"#,
            ])
        }
        do {
            _ = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: nil))
            XCTFail("expected a failure")
        } catch let error as ChatAPIError {
            guard case .server(_, let body, _) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(body.code, "subscription_sharing_usage_limit_exceeded")
            XCTAssertEqual(UserFacingError.describe(error).action, .manageUsage)
        }
    }

    func testAdmissionFailureBeforeTheStreamKeepsStatusAndDetail() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in
            var reply = FakeTransport.Reply.json(["detail": "Direct routing is not enabled"], status: 503)
            reply.headers = ["x-request-id": "req_42"]
            return reply
        }
        do {
            _ = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: nil))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ChatAPIError, .server(
                status: 503, body: ServerErrorBody(message: "Direct routing is not enabled"), requestID: "req_42"
            ))
            XCTAssertEqual(UserFacingError.describe(error).action, .retry)
        }
        let saved = await harness.auth.snapshot()
        XCTAssertTrue(saved.isSignedIn, "a temporary failure must not sign the user out")
    }

    func testA401RenewsTheSessionAndRetriesOnce() async throws {
        let (harness, api) = try await signedIn()
        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { request, _ in
            if request.url!.path.hasSuffix("oauth/token") { return .json(renewed) }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer access-1" {
                return .json(["detail": "expired"], status: 401)
            }
            return .stream([
                #"data: {"type":"response.output_text.delta","delta":"好了"}"#,
                #"data: {"type":"response.completed"}"#,
            ])
        }
        let text = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: nil))
        XCTAssertEqual(text, "好了")
        XCTAssertEqual(harness.transport.requests(to: "responses").count, 2)
        XCTAssertEqual(
            harness.transport.requests(to: "responses").last?.value(forHTTPHeaderField: "Authorization"), "Bearer access-2"
        )
    }

    func testASecond401IsReportedInsteadOfLooping() async throws {
        let (harness, api) = try await signedIn()
        let renewed = harness.tokenBody(access: "access-2", refresh: "refresh-2", idToken: nil)
        harness.transport.respond { request, _ in
            request.url!.path.hasSuffix("oauth/token") ? .json(renewed) : .json(["detail": "not accepted"], status: 401)
        }
        do {
            _ = try await api.listModels()
            XCTFail("expected a failure")
        } catch {
            guard case .server(let status, _, _)? = error as? ChatAPIError else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(status, 401)
            XCTAssertEqual(UserFacingError.describe(error).action, .reconnect)
        }
        XCTAssertEqual(harness.transport.requests(to: "models").count, 2)
    }

    func testRevokedSessionStopsBeforeCallingTheAPI() async throws {
        let (harness, api) = try await signedIn()
        harness.clock.advance(3700)
        harness.transport.respond { _, _ in .json(["error": "refresh_token_invalidated"], status: 401) }
        do {
            _ = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: nil))
            XCTFail("expected reconnectRequired")
        } catch {
            XCTAssertEqual(error as? AuthError, .reconnectRequired)
            XCTAssertEqual(UserFacingError.describe(error).action, .reconnect)
        }
        XCTAssertTrue(harness.transport.requests(to: "responses").isEmpty)
    }

    func testOfflineKeepsTheSessionAndAsksToRetry() async throws {
        let (harness, api) = try await signedIn()
        harness.transport.respond { _, _ in .failure(URLError(.notConnectedToInternet)) }
        do {
            _ = try await collect(api.streamReply(model: "gpt-a", turns: turns, instructions: nil))
            XCTFail("expected a network error")
        } catch {
            XCTAssertEqual(UserFacingError.describe(error).action, .retry)
        }
        let saved = await harness.auth.snapshot()
        XCTAssertTrue(saved.isSignedIn)
    }
}
