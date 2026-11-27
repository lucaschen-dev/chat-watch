import Foundation
import XCTest
@testable import WristAskCore

final class ProviderChatAPITests: XCTestCase {
    func testOpenAIListsAvailableTextModelsWithBearerKey() async throws {
        let transport = FakeTransport { _, _ in
            let ids = [
                "gpt-6.2-sol", "gpt-4.1-mini", "o4-mini", "chat-latest", "gpt-6.2-sol",
                "text-embedding-3-large", "omni-moderation-latest", "tts-1",
                "gpt-image-2", "gpt-realtime-2", "gpt-4o-audio-preview",
                "gpt-4o-mini-tts", "gpt-4o-search-preview", "o3-deep-research",
                "o1-pro", "gpt-6-cyber", "gpt-3.5-turbo", "",
            ]
            return .json(["object": "list", "data": ids.map { ["id": $0, "object": "model"] }])
        }
        let api = ProviderChatAPI(provider: .openAI, apiKey: " sample-key\n", transport: transport)
        let models = try await api.listModels()
        XCTAssertEqual(models.map(\.slug), ["gpt-6.2-sol", "gpt-4.1-mini", "o4-mini", "chat-latest"])
        XCTAssertEqual(models.map(\.displayName), models.map(\.slug))
        XCTAssertEqual(transport.requests.count, 1)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(AIProvider(rawValue: "openai"), .openAI)
        XCTAssertEqual(AIProvider.openAI.displayName, "OpenAI")
        XCTAssertTrue(AIProvider.openAI.usesAPIKey)
        XCTAssertEqual(AIProvider.openAI.apiKeyURL?.absoluteString, "https://platform.openai.com/api-keys")
    }

    func testOpenAIStreamsStatelessResponsesAndRequiresCompletion() async throws {
        let transport = FakeTransport { _, index in
            let partial = [
                #"data: {"type":"response.created"}"#,
                #"data: {"type":"response.reasoning_summary_text.delta","delta":"reasoning"}"#,
                #"data: {"type":"response.output_text.delta","delta":"你好"}"#,
                #"data: {"type":"response.output_text.delta","delta":"！"}"#,
                #"data: {"type":"response.output_text.done","text":"你好！"}"#,
            ]
            return .stream(index == 0 ? partial + [#"data: {"type":"response.completed"}"#] : partial)
        }
        let api = ProviderChatAPI(provider: .openAI, apiKey: "sample-key", transport: transport)
        let parts = try await response(from: api, model: "gpt-6.2-sol")
        XCTAssertEqual(parts, ["你好", "！"])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        let payload = try requestBody(request)
        XCTAssertEqual(payload["model"] as? String, "gpt-6.2-sol")
        XCTAssertEqual(payload["instructions"] as? String, "Keep it short.")
        XCTAssertEqual(payload["store"] as? Bool, false)
        XCTAssertEqual(payload["stream"] as? Bool, true)
        XCTAssertNil(payload["previous_response_id"])
        XCTAssertEqual(payload["input"] as? [[String: String]], [
            ["role": "user", "content": "Say hello"],
            ["role": "assistant", "content": "Hello"],
            ["role": "user", "content": "Say it again"],
        ])
        do {
            _ = try await response(from: api, model: "gpt-6.2-sol")
            XCTFail("Expected interrupted reply")
        } catch let error as ChatAPIError {
            XCTAssertEqual(error, .interrupted)
        }
    }

    func testGeminiFiltersModelsAndFollowsPages() async throws {
        let transport = FakeTransport { _, index in
            if index == 0 {
                return .json([
                    "models": [
                        ["name": "models/gemini-flash", "displayName": "Gemini Flash", "supportedGenerationMethods": ["generateContent"]],
                        ["name": "models/gemini-image", "supportedGenerationMethods": ["generateContent"]],
                        ["name": "models/gemini-embedding", "supportedGenerationMethods": ["embedContent"]],
                    ],
                    "nextPageToken": "page/2",
                ])
            }
            return .json(["models": [
                ["name": "models/gemini-flash", "supportedGenerationMethods": ["generateContent"]],
                ["name": "models/gemini-pro", "supportedGenerationMethods": ["generateContent"]],
            ]])
        }
        let api = ProviderChatAPI(provider: .gemini, apiKey: "sample-key", transport: transport)
        let models = try await api.listModels()
        XCTAssertEqual(models.map(\.slug), ["gemini-flash", "gemini-pro"])
        XCTAssertEqual(models.first?.displayName, "Gemini Flash")
        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "x-goog-api-key"), "sample-key")
        XCTAssertFalse(requests[0].url?.absoluteString.contains("sample-key") ?? true)
        let url = try XCTUnwrap(requests[1].url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first(where: { $0.name == "pageToken" })?.value, "page/2")
    }

    func testGeminiStreamsOnlyVisibleTextAndMapsHistoryRoles() async throws {
        let transport = FakeTransport { _, _ in
            .stream([
                #"data: {"candidates":[{"content":{"parts":[{"text":"private thought","thought":true},{"text":"你好"}]}}]}"#,
                #"data: {"candidates":[{"content":{"parts":[{"text":"！"}]},"finishReason":"STOP"}]}"#,
            ])
        }
        let api = ProviderChatAPI(provider: .gemini, apiKey: "sample-key", transport: transport)
        let parts = try await response(from: api, model: "gemini-flash")
        XCTAssertEqual(parts, ["你好", "！"])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(request.url?.path, "/v1beta/models/gemini-flash:streamGenerateContent")
        XCTAssertEqual(request.url?.query, "alt=sse")
        let payload = try requestBody(request)
        let contents = try XCTUnwrap(payload["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.compactMap { $0["role"] as? String }, ["user", "model", "user"])
        XCTAssertNotNil(payload["systemInstruction"])
    }

    func testClaudePaginatesWithScopedBearerKeyAndVersion() async throws {
        let transport = FakeTransport { _, index in
            switch index {
            case 0:
                .json([
                    "data": [["id": "claude-opus", "display_name": "Claude Opus"]],
                    "has_more": true,
                    "last_id": "claude-opus",
                ])
            default:
                .json([
                    "data": [["id": "claude-haiku", "display_name": "Claude Haiku"]],
                    "has_more": false,
                ])
            }
        }
        let api = ProviderChatAPI(provider: .claude, apiKey: "sample-key", transport: transport)
        let models = try await api.listModels()
        XCTAssertEqual(models.map(\.displayName), ["Claude Opus", "Claude Haiku"])
        let requests = transport.requests
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer sample-key")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        let url = try XCTUnwrap(requests[1].url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first(where: { $0.name == "after_id" })?.value, "claude-opus")
    }

    func testClaudeStreamsTextAndRequiresMessageStop() async throws {
        let transport = FakeTransport { _, index in
            let partial = [
                "event: content_block_delta",
                #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}"#,
                #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}"#,
                #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
            ]
            return .stream(index == 0 ? partial + [#"data: {"type":"message_stop"}"#] : partial)
        }
        let api = ProviderChatAPI(provider: .claude, apiKey: "sample-key", transport: transport)
        let parts = try await response(from: api, model: "claude-haiku")
        XCTAssertEqual(parts, ["Hello"])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/v1/messages")
        let payload = try requestBody(request)
        XCTAssertEqual(payload["system"] as? String, "Keep it short.")
        XCTAssertEqual(payload["max_tokens"] as? Int, 4096)
        XCTAssertEqual((payload["messages"] as? [[String: String]])?.map { $0["role"] }, ["user", "assistant", "user"])
        do {
            _ = try await response(from: api, model: "claude-haiku")
            XCTFail("Expected interrupted reply")
        } catch let error as ChatAPIError {
            XCTAssertEqual(error, .interrupted)
        }
    }

    func testGrokUsesLanguageModelsAndStatelessResponses() async throws {
        let transport = FakeTransport { request, _ in
            if request.url?.path == "/v1/language-models" {
                return .json(["models": [
                    ["id": "grok-chat", "output_modalities": ["text"]],
                    ["id": "grok-image", "output_modalities": ["image"]],
                ]])
            }
            return .stream([
                #"data: {"type":"response.output_text.delta","delta":"Hello"}"#,
                #"data: {"type":"response.completed"}"#,
            ])
        }
        let api = ProviderChatAPI(provider: .grok, apiKey: "sample-key", transport: transport)
        let models = try await api.listModels()
        XCTAssertEqual(models.map(\.slug), ["grok-chat"])
        let parts = try await response(from: api, model: "grok-chat")
        XCTAssertEqual(parts, ["Hello"])
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(request.url?.host, "api.x.ai")
        XCTAssertEqual(request.url?.path, "/v1/responses")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample-key")
        let payload = try requestBody(request)
        XCTAssertEqual(payload["store"] as? Bool, false)
        XCTAssertEqual(payload["stream"] as? Bool, true)
        XCTAssertEqual((payload["input"] as? [[String: String]])?.map { $0["role"] }, ["system", "user", "assistant", "user"])
    }

    func testServerCredentialErrorsDoNotExposeRawPayload() async throws {
        let transport = FakeTransport { _, _ in
            .json([
                "error": [
                    "message": "Invalid: sample-secret-key",
                    "details": [["reason": "API_KEY_INVALID"]],
                ],
            ], status: 400)
        }
        let api = ProviderChatAPI(provider: .gemini, apiKey: "sample-secret-key", transport: transport)
        do {
            _ = try await api.listModels()
            XCTFail("Expected rejection")
        } catch let error as ChatAPIError {
            guard case let .server(status, body, _) = error else { return XCTFail("Unexpected error type") }
            XCTAssertEqual(status, 400)
            XCTAssertEqual(body.code, "provider_key_rejected")
            XCTAssertNil(body.message)
        }
    }

    func testMultilineCredentialIsRejectedBeforeSending() async throws {
        let transport = FakeTransport()
        let api = ProviderChatAPI(provider: .claude, apiKey: "sample-key\nother-header", transport: transport)
        do {
            _ = try await api.listModels()
            XCTFail("Expected credential rejection")
        } catch let error as ChatAPIError {
            guard case let .server(_, body, _) = error else { return XCTFail("Unexpected error type") }
            XCTAssertEqual(body.code, "provider_key_rejected")
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    private func response(from api: ProviderChatAPI, model: String) async throws -> [String] {
        let turns = [
            ChatTurn(role: .user, text: "Say hello"),
            ChatTurn(role: .assistant, text: "Hello"),
            ChatTurn(role: .user, text: "Say it again"),
        ]
        var parts: [String] = []
        for try await delta in api.streamReply(model: model, turns: turns, instructions: "Keep it short.") {
            parts.append(delta)
        }
        return parts
    }

    private func requestBody(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
