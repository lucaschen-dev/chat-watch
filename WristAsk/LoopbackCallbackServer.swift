import Foundation
import Network
import WristAskCore

/// A tiny HTTP listener on 127.0.0.1 that receives the OAuth redirect.
/// OpenAI's open-source client flow requires a loopback callback, so the
/// browser sheet delivers the authorization result here.
final class LoopbackCallbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.wristask.loopback")
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var failed = false
    private var stopped = false
    private var callback: (@Sendable (CallbackQuery) -> Void)?
    private var expectedState: String?

    /// Called once, with the callback that carries this attempt's `state`.
    /// Anything else that reaches the port is turned away and does not end the wait.
    func onCallback(expectedState: String, _ handler: @escaping @Sendable (CallbackQuery) -> Void) {
        queue.sync {
            self.expectedState = expectedState
            callback = handler
        }
    }

    /// Starts listening, preferring `preferredPort` and falling back to any free port.
    func start(preferredPort: UInt16) async throws -> UInt16 {
        do {
            return try await listen(on: preferredPort)
        } catch {
            return try await listen(on: 0)
        }
    }

    /// Listening sockets can be reclaimed while the app is in the background
    /// (for example while the user fetches a verification code). The redirect
    /// URI is already fixed for this attempt, so come back on the same port.
    func resumeIfNeeded() async {
        let (isStopped, knownFailed, port) = queue.sync { (stopped, failed, boundPort) }
        guard !isStopped, port != 0 else { return }
        // The listener does not always report that it was reclaimed, so check
        // that the port really answers before trusting it.
        if !knownFailed, await answers(on: port) {
            Diagnostics.log("loopback: still listening on \(port)")
            return
        }
        Diagnostics.log("loopback: not answering on \(port) (reported failed=\(knownFailed)), restarting")
        queue.sync {
            listener?.cancel()
            listener = nil
        }
        do {
            _ = try await listen(on: port)
            Diagnostics.log("loopback: listening again on \(port)")
        } catch {
            Diagnostics.log("loopback: restart failed, \(Diagnostics.describe(error))")
        }
    }

    /// Whether something accepts a connection on the loopback port right now.
    private func answers(on port: UInt16) async -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let gate = ResumeOnce<Bool> { continuation.resume(returning: $0) }
            let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: .tcp)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.cancel()
                    gate.fire(true)
                case .failed, .waiting:
                    connection.cancel()
                    gate.fire(false)
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
                connection.cancel()
                gate.fire(false)
            }
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            callback = nil
            listener?.cancel()
            listener = nil
        }
    }

    private func listen(on port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Bound to the loopback address only, so nothing off this device can reach it.
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        let listener = try NWListener(using: parameters)

        return try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeOnce<Result<UInt16, Error>> { continuation.resume(with: $0) }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let actual = listener.port?.rawValue ?? port
                    self.listener = listener
                    self.boundPort = actual
                    self.failed = false
                    gate.fire(.success(actual))
                case .failed(let error):
                    Diagnostics.log("loopback: listener failed, \(Diagnostics.describe(error))")
                    listener.cancel()
                    if self.listener === listener {
                        self.listener = nil
                        self.failed = true
                    }
                    gate.fire(.failure(error))
                case .cancelled:
                    gate.fire(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                connection.start(queue: self.queue)
                self.receive(on: connection, buffer: Data())
            }
            listener.start(queue: queue)
        }
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            let headEnd = buffer.range(of: Data("\r\n\r\n".utf8))
            if headEnd != nil || isComplete || error != nil || buffer.count > 64 * 1024 {
                let head = String(decoding: buffer.prefix(upTo: headEnd?.lowerBound ?? buffer.endIndex), as: UTF8.self)
                self.respond(on: connection, head: head)
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(on connection: NWConnection, head: String) {
        guard let query = CallbackQuery(requestHead: head), query.isCallbackPath else {
            // An empty head is this app's own check that the port still answers.
            if !head.isEmpty {
                Diagnostics.log("loopback: request for another path, answered 404")
            }
            send("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", on: connection)
            return
        }
        guard let expectedState, query.items["state"] == expectedState else {
            Diagnostics.log("loopback: callback with a different state, parameters \(query.items.keys.sorted()), answered 400")
            send("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", on: connection)
            return
        }
        Diagnostics.log("loopback: callback received, parameters \(query.items.keys.sorted())")
        let handler = callback
        callback = nil
        handler?(query)

        // Redirecting to the app's callback scheme lets the sign-in sheet close itself.
        let body = "<!doctype html><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\">"
            + "<body style=\"font:17px -apple-system;text-align:center;padding:48px 24px\">授权已完成，可以回到 Chat Watch。</body>"
        let response = "HTTP/1.1 302 Found\r\n"
            + "Location: \(AppIdentity.webAuthCallbackScheme)://done\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
            + body
        send(response, on: connection)
    }

    private func send(_ response: String, on connection: NWConnection) {
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
