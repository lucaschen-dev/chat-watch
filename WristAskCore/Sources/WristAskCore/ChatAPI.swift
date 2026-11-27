import Foundation

public struct ChatModelInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let slug: String
    public let displayName: String

    public var id: String { slug }

    public init(slug: String, displayName: String) {
        self.slug = slug
        self.displayName = displayName
    }
}

public enum ModelCatalog {
    /// Reads the account's model list, keeping only models meant to be shown
    /// (`visibility == "list"`) and preserving the server's order.
    public static func parse(_ data: Data) -> [ChatModelInfo]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let models = object["models"] as? [[String: Any]] {
            return models.compactMap { entry in
                guard let slug = entry["slug"] as? String, !slug.isEmpty else { return nil }
                if let visibility = entry["visibility"] as? String, visibility != "list" { return nil }
                let name = (entry["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug
                return ChatModelInfo(slug: slug, displayName: name)
            }
        }
        // The standard API list shape, in case the endpoint answers with it.
        if let models = object["data"] as? [[String: Any]] {
            return models.compactMap { entry in
                guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
                return ChatModelInfo(slug: id, displayName: id)
            }
        }
        return nil
    }
}

public struct ChatTurn: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let role: Role
    public let text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

public enum ResponsesRequest {
    /// Resends history on each request without opting into stored Responses API
    /// conversation state. The provider's other data-retention policies still apply.
    public static func body(model: String, turns: [ChatTurn], instructions: String?) -> Data {
        var payload: [String: Any] = [
            "model": model,
            "input": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
            "store": false,
            "stream": true,
        ]
        if let instructions, !instructions.isEmpty {
            payload["instructions"] = instructions
        }
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
    }

    public static func make(
        config: ServiceConfig, accessToken: String, model: String, turns: [ChatTurn], instructions: String?
    ) -> URLRequest {
        var request = URLRequest(url: config.responsesURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = body(model: model, turns: turns, instructions: instructions)
        return request
    }
}

public enum StreamEvent: Sendable, Equatable {
    case textDelta(String)
    case completed
    case failed(ServerErrorBody)
    case incomplete(reason: String?)
    case other(String)
}

public enum SSE {
    /// Decodes one line of a Responses event stream. Each `data:` line carries a
    /// complete JSON event with its own `type`, so lines can be read independently.
    public static func decode(line: String) -> StreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]",
              let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let type = object["type"] as? String
        else { return nil }

        switch type {
        case "response.output_text.delta":
            guard let delta = object["delta"] as? String else { return .other(type) }
            return .textDelta(delta)
        case "response.completed":
            return .completed
        case "response.failed":
            let error = (object["response"] as? [String: Any])?["error"] as? [String: Any]
            return .failed(ServerErrorBody(
                code: error?["code"] as? String,
                message: error?["message"] as? String,
                param: error?["param"] as? String
            ))
        case "response.incomplete":
            let details = (object["response"] as? [String: Any])?["incomplete_details"] as? [String: Any]
            return .incomplete(reason: details?["reason"] as? String)
        case "error":
            let nested = object["error"] as? [String: Any]
            return .failed(ServerErrorBody(
                code: (object["code"] as? String) ?? (nested?["code"] as? String),
                message: (object["message"] as? String) ?? (nested?["message"] as? String),
                param: (object["param"] as? String) ?? (nested?["param"] as? String)
            ))
        default:
            return .other(type)
        }
    }
}

public enum ChatAPIError: Error, Equatable {
    /// The server refused the request before or during the stream.
    case server(status: Int?, body: ServerErrorBody, requestID: String?)
    /// The stream ended without `response.completed`.
    case interrupted
    case incomplete(reason: String?)
    case network(String)
    case badResponse
}

/// Lists the account's models and streams answers, renewing the session as needed.
public struct ChatAPI: Sendable {
    private let config: ServiceConfig
    private let transport: HTTPTransport
    private let auth: AuthService

    public init(config: ServiceConfig, transport: HTTPTransport, auth: AuthService) {
        self.config = config
        self.transport = transport
        self.auth = auth
    }

    public func listModels() async throws -> [ChatModelInfo] {
        var token = try await auth.validAccessToken()
        for pass in 0..<2 {
            var request = URLRequest(url: config.modelsURL)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 45
            let (data, response): (Data, HTTPURLResponse)
            do {
                (data, response) = try await transport.data(for: request)
            } catch {
                throw ChatAPIError.network(error.localizedDescription)
            }
            if response.statusCode == 401, pass == 0 {
                token = try await auth.validAccessToken(rejecting: token)
                continue
            }
            guard response.statusCode == 200 else {
                throw ChatAPIError.server(
                    status: response.statusCode, body: ServerErrorBody(data: data), requestID: requestID(response)
                )
            }
            guard let models = ModelCatalog.parse(data) else { throw ChatAPIError.badResponse }
            return models
        }
        throw ChatAPIError.badResponse
    }

    /// Streams the answer's text. The stream finishes normally only after
    /// `response.completed`; anything else surfaces as an error.
    public func streamReply(model: String, turns: [ChatTurn], instructions: String?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(model: model, turns: turns, instructions: instructions) { delta in
                        continuation.yield(delta)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        model: String, turns: [ChatTurn], instructions: String?, onDelta: (String) -> Void
    ) async throws {
        var token = try await auth.validAccessToken()
        for pass in 0..<2 {
            try Task.checkCancellation()
            let request = ResponsesRequest.make(
                config: config, accessToken: token, model: model, turns: turns, instructions: instructions
            )
            let (lines, response): (AsyncThrowingStream<String, Error>, HTTPURLResponse)
            do {
                (lines, response) = try await transport.lines(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ChatAPIError.network(error.localizedDescription)
            }

            if response.statusCode == 401, pass == 0 {
                token = try await auth.validAccessToken(rejecting: token)
                continue
            }

            guard (200..<300).contains(response.statusCode) else {
                var text = ""
                do {
                    for try await line in lines where text.count < 4000 {
                        text += line + "\n"
                    }
                } catch {}
                throw ChatAPIError.server(
                    status: response.statusCode, body: ServerErrorBody(data: Data(text.utf8)), requestID: requestID(response)
                )
            }

            var completed = false
            do {
                for try await line in lines {
                    switch SSE.decode(line: line) {
                    case .textDelta(let delta):
                        onDelta(delta)
                    case .completed:
                        completed = true
                    case .failed(let body):
                        throw ChatAPIError.server(status: nil, body: body, requestID: requestID(response))
                    case .incomplete(let reason):
                        throw ChatAPIError.incomplete(reason: reason)
                    case .other, .none:
                        break
                    }
                }
            } catch let error as ChatAPIError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw ChatAPIError.network(error.localizedDescription)
            }
            try Task.checkCancellation()
            guard completed else { throw ChatAPIError.interrupted }
            return
        }
        throw ChatAPIError.badResponse
    }

    private func requestID(_ response: HTTPURLResponse) -> String? {
        response.value(forHTTPHeaderField: "x-request-id")
    }
}
