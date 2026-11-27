import Foundation
import Security
import XCTest
@testable import WristAskCore

/// A scripted network: each test decides what every request gets back.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Reply {
        var status: Int = 200
        var body: Data = Data()
        var lines: [String] = []
        var headers: [String: String] = [:]
        var error: Error?
        var delay: TimeInterval = 0

        static func json(_ object: Any, status: Int = 200) -> Reply {
            Reply(status: status, body: try! JSONSerialization.data(withJSONObject: object))
        }

        static func stream(_ lines: [String], status: Int = 200) -> Reply {
            Reply(status: status, lines: lines)
        }

        static func failure(_ error: Error) -> Reply {
            Reply(error: error)
        }
    }

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var handler: @Sendable (URLRequest, Int) -> Reply

    /// `handler` receives the request and how many requests came before it.
    init(_ handler: @escaping @Sendable (URLRequest, Int) -> Reply = { _, _ in Reply(status: 500) }) {
        self.handler = handler
    }

    /// Replaces the script, e.g. once a test knows the nonce it has to echo.
    func respond(_ handler: @escaping @Sendable (URLRequest, Int) -> Reply) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func requests(to path: String) -> [URLRequest] {
        requests.filter { $0.url?.path.hasSuffix(path) == true }
    }

    private func next(_ request: URLRequest) -> Reply {
        lock.lock()
        let index = recorded.count
        recorded.append(request)
        let handler = self.handler
        lock.unlock()
        return handler(request, index)
    }

    private func response(_ request: URLRequest, _ reply: Reply) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = next(request)
        if reply.delay > 0 { try await Task.sleep(nanoseconds: UInt64(reply.delay * 1_000_000_000)) }
        if let error = reply.error { throw error }
        return (reply.body, response(request, reply))
    }

    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        let reply = next(request)
        if let error = reply.error { throw error }
        let lines = reply.lines.isEmpty && !reply.body.isEmpty
            ? String(decoding: reply.body, as: UTF8.self).components(separatedBy: "\n")
            : reply.lines
        let stream = AsyncThrowingStream<String, Error> { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        return (stream, response(request, reply))
    }
}

func formFields(_ request: URLRequest) -> [String: String] {
    guard let body = request.httpBody, let text = String(data: body, encoding: .utf8) else { return [:] }
    var fields: [String: String] = [:]
    for pair in text.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        fields[FormEncoding.decode(String(kv[0]))] = kv.count > 1 ? FormEncoding.decode(String(kv[1])) : ""
    }
    return fields
}

/// A throwaway RSA key that signs ID tokens the way OpenAI's issuer does (RS256).
struct TestSigner {
    let privateKey: SecKey
    let kid: String
    let jwk: JWK

    init(kid: String = "test-key-1") throws {
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(key),
              let der = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?
        else { throw error!.takeRetainedValue() as Error }

        // PKCS#1: SEQUENCE { INTEGER modulus, INTEGER exponent }
        var reader = DERReader(Data(der))
        var sequence = try reader.read(tag: 0x30)
        let modulus = try sequence.read(tag: 0x02).data
        let exponent = try sequence.read(tag: 0x02).data

        self.privateKey = key
        self.kid = kid
        self.jwk = JWK(
            kty: "RSA", kid: kid, alg: "RS256", use: "sig",
            n: DER.stripLeadingZeros(modulus).base64URLEncodedString(),
            e: DER.stripLeadingZeros(exponent).base64URLEncodedString()
        )
    }

    var keySet: JWKSet { JWKSet(keys: [jwk]) }

    var keySetJSON: Any {
        ["keys": [["kty": "RSA", "kid": kid, "alg": "RS256", "use": "sig", "n": jwk.n!, "e": jwk.e!]]]
    }

    func token(claims: [String: Any], algorithm: String = "RS256") throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": algorithm, "kid": kid, "typ": "JWT"])
        let payload = try JSONSerialization.data(withJSONObject: claims)
        let signingInput = "\(header.base64URLEncodedString()).\(payload.base64URLEncodedString())"
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey, .rsaSignatureMessagePKCS1v15SHA256, Data(signingInput.utf8) as CFData, &error
        ) as Data? else { throw error!.takeRetainedValue() as Error }
        return "\(signingInput).\(signature.base64URLEncodedString())"
    }
}

struct DERReader {
    struct Malformed: Error {}

    private(set) var data: Data

    init(_ data: Data) {
        self.data = data
    }

    mutating func read(tag: UInt8) throws -> DERReader {
        guard data.count >= 2, data[data.startIndex] == tag else { throw Malformed() }
        var index = data.startIndex + 1
        var length = Int(data[index])
        index += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(data[index])
                index += 1
            }
        }
        let end = index + length
        guard end <= data.endIndex else { throw Malformed() }
        let content = Data(data[index..<end])
        data = Data(data[end...])
        return DERReader(content)
    }
}

/// A clock tests can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

let testConfig = ServiceConfig.custom(
    authBase: URL(string: "https://auth.test")!,
    apiBase: URL(string: "https://api.test/v1")!
)
