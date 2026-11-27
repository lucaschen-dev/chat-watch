import Foundation

public enum AIProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case chatGPT = "chatgpt"
    case openAI = "openai"
    case gemini
    case claude
    case grok

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .claude: "Claude"
        case .grok: "Grok"
        }
    }

    public var usesAPIKey: Bool { self != .chatGPT }

    public var recipientName: String {
        switch self {
        case .chatGPT, .openAI: "OpenAI"
        case .gemini: "Google"
        case .claude: "Anthropic"
        case .grok: "xAI"
        }
    }

    public var apiKeyURL: URL? {
        switch self {
        case .chatGPT: nil
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .claude: URL(string: "https://platform.claude.com/settings/keys")
        case .grok: URL(string: "https://console.x.ai/")
        }
    }
}

/// Direct requests with a key belonging to the user. ChatGPT plan requests still use ChatAPI.
public struct ProviderChatAPI: Sendable {
    private let provider: AIProvider
    private let apiKey: String
    private let transport: HTTPTransport

    public init(provider: AIProvider, apiKey: String, transport: HTTPTransport? = nil) {
        self.provider = provider
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport ?? URLSessionTransport(session: ProviderSession.shared)
    }

    public func listModels() async throws -> [ChatModelInfo] {
        var cursor: String?
        var seenCursors = Set<String>()
        var seenModels = Set<String>()
        var models: [ChatModelInfo] = []
        repeat {
            let request = try modelRequest(cursor: cursor)
            let (data, response): (Data, HTTPURLResponse)
            do {
                (data, response) = try await transport.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw ChatAPIError.network("Provider request failed")
            }
            guard (200..<300).contains(response.statusCode) else {
                throw failure(response.statusCode, payload: try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
            let page = try modelsPage(data)
            models.append(contentsOf: page.models.filter { seenModels.insert($0.slug).inserted })
            cursor = page.cursor
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw ChatAPIError.badResponse
            }
            try Task.checkCancellation()
        } while cursor != nil
        return models
    }

    public func streamReply(
        model: String, turns: [ChatTurn], instructions: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try replyRequest(model: model, turns: turns, instructions: instructions)
                    try await stream(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func modelRequest(cursor: String?) throws -> URLRequest {
        let url: URL
        switch provider {
        case .chatGPT:
            throw ChatAPIError.badResponse
        case .openAI:
            url = URL(string: "https://api.openai.com/v1/models")!
        case .gemini:
            var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            components.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
            if let cursor { components.queryItems?.append(URLQueryItem(name: "pageToken", value: cursor)) }
            url = components.url!
        case .claude:
            var components = URLComponents(string: "https://api.anthropic.com/v1/models")!
            components.queryItems = [
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "lifecycle", value: "active"),
            ]
            if let cursor { components.queryItems?.append(URLQueryItem(name: "after_id", value: cursor)) }
            url = components.url!
        case .grok:
            url = URL(string: "https://api.x.ai/v1/language-models")!
        }
        var request = try authenticatedRequest(url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 45
        return request
    }

    private func replyRequest(model: String, turns: [ChatTurn], instructions: String?) throws -> URLRequest {
        let url: URL
        let body: Data
        switch provider {
        case .chatGPT:
            throw ChatAPIError.badResponse
        case .openAI:
            url = URL(string: "https://api.openai.com/v1/responses")!
            body = ResponsesRequest.body(model: model, turns: turns, instructions: instructions)
        case .gemini:
            guard !model.isEmpty, model.utf8.allSatisfy({ byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 46 || byte == 95
            }) else { throw ChatAPIError.badResponse }
            var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            components.path += "/\(model):streamGenerateContent"
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            url = components.url!
            var payload: [String: Any] = [
                "contents": turns.map { turn in
                    [
                        "role": turn.role == .assistant ? "model" : "user",
                        "parts": [["text": turn.text]],
                    ]
                },
            ]
            if let instructions, !instructions.isEmpty {
                payload["systemInstruction"] = ["parts": [["text": instructions]]]
            }
            body = try JSONSerialization.data(withJSONObject: payload)
        case .claude:
            url = URL(string: "https://api.anthropic.com/v1/messages")!
            var payload: [String: Any] = [
                "model": model,
                "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
                "max_tokens": 4096,
                "stream": true,
            ]
            if let instructions, !instructions.isEmpty {
                payload["system"] = instructions
            }
            body = try JSONSerialization.data(withJSONObject: payload)
        case .grok:
            url = URL(string: "https://api.x.ai/v1/responses")!
            var input = turns.map { ["role": $0.role.rawValue, "content": $0.text] }
            if let instructions, !instructions.isEmpty {
                input.insert(["role": "system", "content": instructions], at: 0)
            }
            body = try JSONSerialization.data(withJSONObject: [
                "model": model, "input": input, "store": false, "stream": true,
            ])
        }
        var request = try authenticatedRequest(url)
        request.httpMethod = "POST"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return request
    }

    private func authenticatedRequest(_ url: URL) throws -> URLRequest {
        // Secrets appear only in headers. Reject control characters to keep a pasted key
        // from being interpreted as multiple header values.
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw failure(401)
        }
        var request = URLRequest(url: url)
        switch provider {
        case .chatGPT:
            throw ChatAPIError.badResponse
        case .gemini:
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .claude:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openAI, .grok:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func modelsPage(_ data: Data) throws -> (models: [ChatModelInfo], cursor: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ChatAPIError.badResponse
        }
        switch provider {
        case .chatGPT:
            throw ChatAPIError.badResponse
        case .openAI:
            guard let entries = object["data"] as? [[String: Any]] else { throw ChatAPIError.badResponse }
            let models = entries.compactMap { entry -> ChatModelInfo? in
                guard let id = entry["id"] as? String, Self.isOpenAITextModel(id) else { return nil }
                return ChatModelInfo(slug: id, displayName: id)
            }
            return (models, nil)
        case .gemini:
            guard let entries = object["models"] as? [[String: Any]] else {
                if object.isEmpty { return ([], nil) }
                throw ChatAPIError.badResponse
            }
            let models = entries.compactMap { entry -> ChatModelInfo? in
                guard let resourceName = entry["name"] as? String, resourceName.hasPrefix("models/"),
                      let methods = entry["supportedGenerationMethods"] as? [String],
                      methods.contains("generateContent")
                else { return nil }
                let slug = String(resourceName.dropFirst("models/".count))
                let nonTextVariants = ["-image", "-tts", "-native-audio", "-live"]
                guard !slug.isEmpty, !nonTextVariants.contains(where: { slug.contains($0) }) else { return nil }
                return ChatModelInfo(slug: slug, displayName: entry["displayName"] as? String ?? slug)
            }
            return (models, object["nextPageToken"] as? String)
        case .claude:
            guard let entries = object["data"] as? [[String: Any]] else { throw ChatAPIError.badResponse }
            let models = entries.compactMap { entry -> ChatModelInfo? in
                guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
                return ChatModelInfo(slug: id, displayName: entry["display_name"] as? String ?? id)
            }
            let cursor = object["last_id"] as? String
            if object["has_more"] as? Bool == true {
                guard let cursor, !cursor.isEmpty else { throw ChatAPIError.badResponse }
                return (models, cursor)
            }
            return (models, nil)
        case .grok:
            guard let entries = object["models"] as? [[String: Any]] else { throw ChatAPIError.badResponse }
            let models = entries.compactMap { entry -> ChatModelInfo? in
                guard let id = entry["id"] as? String, !id.isEmpty,
                      let output = entry["output_modalities"] as? [String], output.contains("text")
                else { return nil }
                return ChatModelInfo(slug: id, displayName: id)
            }
            return (models, nil)
        }
    }

    // The OpenAI models endpoint lists IDs without modality or endpoint capabilities.
    // Limit the chat picker to known text Responses families and ordinary text variants.
    private static func isOpenAITextModel(_ id: String) -> Bool {
        if id == "chat-latest" { return true }
        let parts = id.split(separator: "-")
        guard let family = parts.first else { return false }
        if family == "gpt" {
            guard let version = parts.dropFirst().first,
                  let major = version.split(separator: ".").first,
                  ["4o", "5", "6"].contains(major) || version == "4.1" else { return false }
        } else {
            guard ["o1", "o3", "o4"].contains(family) else { return false }
        }
        let specialistVariants: Set<Substring> = [
            "audio", "computer", "cyber", "image", "instruct", "live", "realtime", "research",
            "search", "transcribe", "tts",
        ]
        guard specialistVariants.isDisjoint(with: parts) else { return false }
        // Older pro reasoning models use nonstreaming Responses.
        return !((family == "o1" || family == "o3") && parts.contains("pro"))
    }

    private func stream(_ request: URLRequest, onDelta: (String) -> Void) async throws {
        do {
            try Task.checkCancellation()
            let (lines, response) = try await transport.lines(for: request)
            guard (200..<300).contains(response.statusCode) else {
                var body = Data()
                for try await line in lines {
                    guard body.count + line.utf8.count < 4096 else { break }
                    body.append(contentsOf: line.utf8)
                    body.append(10)
                }
                throw failure(response.statusCode, payload: try? JSONSerialization.jsonObject(with: body) as? [String: Any])
            }
            var receivedText = false
            for try await line in lines {
                try Task.checkCancellation()
                for event in events(line) {
                    switch event {
                    case .textDelta(let delta):
                        if !delta.isEmpty {
                            receivedText = receivedText || delta.contains { !$0.isWhitespace }
                            onDelta(delta)
                        }
                    case .completed:
                        guard receivedText else { throw ChatAPIError.incomplete(reason: "empty_reply") }
                        return
                    case .incomplete(let reason):
                        throw ChatAPIError.incomplete(reason: reason)
                    case .failed:
                        throw failure(nil)
                    case .other:
                        break
                    }
                }
            }
            try Task.checkCancellation()
            throw ChatAPIError.interrupted
        } catch let error as ChatAPIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw ChatAPIError.network("Provider request failed")
        }
    }

    private func events(_ line: String) -> [StreamEvent] {
        if provider == .openAI || provider == .grok {
            return SSE.decode(line: line).map { [$0] } ?? []
        }
        guard line.hasPrefix("data:"),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
        else { return [] }
        if object["error"] != nil {
            return [.failed(ServerErrorBody(code: nil, message: nil, param: nil))]
        }
        switch provider {
        case .gemini:
            return geminiEvents(object)
        case .claude:
            return claudeEvents(object)
        case .chatGPT, .openAI, .grok:
            return []
        }
    }

    private func geminiEvents(_ object: [String: Any]) -> [StreamEvent] {
        if let feedback = object["promptFeedback"] as? [String: Any],
           let block = feedback["blockReason"] as? String, block != "BLOCK_REASON_UNSPECIFIED" {
            return [.incomplete(reason: block)]
        }
        guard let candidates = object["candidates"] as? [[String: Any]], let candidate = candidates.first else {
            return []
        }
        let content = candidate["content"] as? [String: Any]
        let parts = (content?["parts"] as? [[String: Any]]) ?? []
        var results = parts.compactMap { part -> StreamEvent? in
            guard part["thought"] as? Bool != true, let text = part["text"] as? String else { return nil }
            return .textDelta(text)
        }
        if let finish = candidate["finishReason"] as? String, finish != "FINISH_REASON_UNSPECIFIED" {
            results.append(finish == "STOP" ? .completed : .incomplete(reason: finish))
        }
        return results
    }

    private func claudeEvents(_ object: [String: Any]) -> [StreamEvent] {
        switch object["type"] as? String {
        case "content_block_start":
            if let block = object["content_block"] as? [String: Any],
               block["type"] as? String == "text", let text = block["text"] as? String {
                return [.textDelta(text)]
            }
        case "content_block_delta":
            if let delta = object["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                return [.textDelta(text)]
            }
        case "message_delta":
            if let delta = object["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String,
               !["end_turn", "stop_sequence"].contains(reason) {
                return [.incomplete(reason: reason)]
            }
        case "message_stop":
            return [.completed]
        case "error":
            return [.failed(ServerErrorBody(code: nil, message: nil, param: nil))]
        default:
            break
        }
        return []
    }

    /// A provider's error text may echo request details. Expose only known categories to the app.
    private func failure(_ status: Int?, payload: [String: Any]? = nil) -> ChatAPIError {
        let error = payload?["error"] as? [String: Any]
        let details = error?["details"] as? [[String: Any]] ?? []
        let code: String
        if status == 401 || details.contains(where: { ($0["reason"] as? String)?.hasPrefix("API_KEY_") == true }) {
            code = "provider_key_rejected"
        } else {
            switch status {
            case 403: code = "provider_permission_denied"
            case 402, 429: code = "provider_quota_exceeded"
            case 404: code = "provider_model_unavailable"
            case .some(let status) where status >= 500: code = "provider_unavailable"
            default: code = "provider_request_failed"
            }
        }
        return .server(status: status, body: ServerErrorBody(code: code, message: nil, param: nil), requestID: nil)
    }
}

private final class ProviderSession: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 900
        return URLSession(configuration: config, delegate: ProviderSession(), delegateQueue: nil)
    }()

    // Custom Gemini credentials must never be forwarded to a redirected host.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
