#if DEBUG
import Foundation
import WristAskCore

/// Debug builds only. Launching with `-demoMode YES` runs the watch app against
/// canned, in-process replies: no account, no network, nothing saved to the
/// Keychain. It exists for previews, screenshots and the UI tests.
enum DemoMode {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "demoMode") }
    static let email = "you@example.com"
}

struct DemoTransport: HTTPTransport {
    private static let models: [[String: String]] = [
        ["slug": "demo-sol", "display_name": "GPT-6.1 Sol", "visibility": "list"],
        ["slug": "demo-luna", "display_name": "GPT-6.1 Luna", "visibility": "list"],
        ["slug": "demo-mini", "display_name": "GPT-6.1 mini", "visibility": "list"],
    ]

    private func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(nanoseconds: 150_000_000)
        if request.url?.path.hasSuffix("/models") == true {
            let body = try JSONSerialization.data(withJSONObject: ["models": Self.models])
            return (body, response(request, status: 200))
        }
        return (Data(), response(request, status: 200))
    }

    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let input = (body?["input"] as? [[String: Any]]) ?? []
        let question = (input.last { $0["role"] as? String == "user" }?["content"] as? String) ?? ""

        if question.contains("断网") {
            throw URLError(.notConnectedToInternet)
        }

        let answer: String
        if question.contains("西红柿") {
            answer = "**先炒蛋。**蛋液下锅炒到七成熟就盛出来，再炒西红柿出汁，最后把蛋倒回去翻匀。这样蛋更嫩，汤汁也足。"
        } else if question.contains("为什么") {
            answer = "因为先炒的蛋不会被西红柿的水分泡老，回锅时又能吸饱汤汁。"
        } else {
            answer = "这是演示模式的示例回答。连接 ChatGPT 之后，这里显示的会是真实的回答。"
        }

        func event(_ object: [String: Any]) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return "data: " + String(decoding: data, as: UTF8.self)
        }

        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                continuation.yield(event(["type": "response.created"]))
                try? await Task.sleep(nanoseconds: 900_000_000)
                let characters = Array(answer)
                var index = 0
                while index < characters.count, !Task.isCancelled {
                    if question.contains("用量上限"), index >= 8 {
                        continuation.yield(event(["type": "response.failed", "response": ["error": [
                            "code": "subscription_sharing_usage_limit_exceeded", "message": "Usage limit reached",
                        ]]]))
                        continuation.finish()
                        return
                    }
                    if question.contains("中断"), index >= characters.count / 2 {
                        continuation.finish() // ends without response.completed
                        return
                    }
                    let piece = String(characters[index..<min(index + 3, characters.count)])
                    continuation.yield(event(["type": "response.output_text.delta", "delta": piece]))
                    index += 3
                    try? await Task.sleep(nanoseconds: 45_000_000)
                }
                if !Task.isCancelled {
                    continuation.yield(event(["type": "response.completed"]))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, response(request, status: 200))
    }
}
#endif
