import Foundation
import Security

public struct JWK: Decodable, Sendable, Equatable {
    public let kty: String
    public let kid: String?
    public let alg: String?
    public let use: String?
    public let n: String?
    public let e: String?

    public init(kty: String, kid: String?, alg: String?, use: String?, n: String?, e: String?) {
        self.kty = kty
        self.kid = kid
        self.alg = alg
        self.use = use
        self.n = n
        self.e = e
    }
}

public struct JWKSet: Decodable, Sendable, Equatable {
    public let keys: [JWK]

    public init(keys: [JWK]) {
        self.keys = keys
    }
}

public struct IDTokenClaims: Sendable, Equatable {
    public let subject: String
    public let email: String?
    public let name: String?
    public let issuer: String
    public let expiresAt: Date
}

public enum IDTokenError: Error, Equatable {
    case malformed
    case unsupportedAlgorithm
    case unknownKey
    case badSignature
    case wrongIssuer
    case wrongAudience
    case expired
    case nonceMismatch
    case missingSubject
}

public enum IDTokenValidator {
    /// Verifies the RS256 signature against the given key set, then the issuer,
    /// audience, expiry and nonce. Returns the claims only if all of it holds.
    public static func validate(
        _ token: String,
        keys: JWKSet,
        issuer: String,
        audience: String,
        nonce: String,
        now: Date = Date(),
        leeway: TimeInterval = 120
    ) throws -> IDTokenClaims {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              let headerData = Data(base64URLEncoded: String(segments[0])),
              let payloadData = Data(base64URLEncoded: String(segments[1])),
              let signature = Data(base64URLEncoded: String(segments[2])),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else { throw IDTokenError.malformed }

        guard (header["alg"] as? String) == "RS256" else { throw IDTokenError.unsupportedAlgorithm }

        let kid = header["kid"] as? String
        let candidates = keys.keys.filter { key in
            guard key.kty == "RSA", key.use == nil || key.use == "sig" else { return false }
            guard let kid else { return true }
            return key.kid == kid
        }
        guard !candidates.isEmpty else { throw IDTokenError.unknownKey }

        let signedData = Data("\(segments[0]).\(segments[1])".utf8)
        let verified = candidates.contains { key in
            guard let secKey = rsaPublicKey(from: key) else { return false }
            return SecKeyVerifySignature(
                secKey, .rsaSignatureMessagePKCS1v15SHA256, signedData as CFData, signature as CFData, nil
            )
        }
        guard verified else { throw IDTokenError.badSignature }

        guard (payload["iss"] as? String) == issuer else { throw IDTokenError.wrongIssuer }

        let audiences: [String]
        if let single = payload["aud"] as? String {
            audiences = [single]
        } else {
            audiences = (payload["aud"] as? [String]) ?? []
        }
        guard audiences.contains(audience) else { throw IDTokenError.wrongAudience }

        guard let exp = (payload["exp"] as? NSNumber)?.doubleValue else { throw IDTokenError.malformed }
        let expiresAt = Date(timeIntervalSince1970: exp)
        guard expiresAt.addingTimeInterval(leeway) > now else { throw IDTokenError.expired }

        guard (payload["nonce"] as? String) == nonce else { throw IDTokenError.nonceMismatch }

        guard let subject = payload["sub"] as? String, !subject.isEmpty else { throw IDTokenError.missingSubject }

        return IDTokenClaims(
            subject: subject,
            email: payload["email"] as? String,
            name: payload["name"] as? String,
            issuer: issuer,
            expiresAt: expiresAt
        )
    }

    /// Reads the claims of a JWT without verifying it. Only for display or hints.
    public static func unverifiedPayload(_ token: String) -> [String: Any]? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, let data = Data(base64URLEncoded: String(segments[1])) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func rsaPublicKey(from jwk: JWK) -> SecKey? {
        guard let n = jwk.n.flatMap({ Data(base64URLEncoded: $0) }),
              let e = jwk.e.flatMap({ Data(base64URLEncoded: $0) })
        else { return nil }
        let modulus = DER.stripLeadingZeros(n)
        guard modulus.count >= 256 else { return nil } // refuse keys under 2048 bits
        let der = DER.sequence(DER.integer(modulus) + DER.integer(e))
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: modulus.count * 8,
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }
}

/// Just enough DER to wrap an RSA modulus and exponent as a PKCS#1 public key.
enum DER {
    static func stripLeadingZeros(_ data: Data) -> Data {
        var bytes = Data(data)
        while bytes.count > 1, bytes.first == 0 { bytes.removeFirst() }
        return bytes
    }

    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func integer(_ raw: Data) -> Data {
        var bytes = stripLeadingZeros(raw)
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
        return Data([0x02]) + length(bytes.count) + bytes
    }

    static func sequence(_ content: Data) -> Data {
        Data([0x30]) + length(content.count) + content
    }
}
