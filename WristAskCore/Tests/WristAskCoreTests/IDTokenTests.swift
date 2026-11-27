import XCTest
@testable import WristAskCore

final class IDTokenTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func claims(_ overrides: [String: Any] = [:]) -> [String: Any] {
        var claims: [String: Any] = [
            "iss": "https://auth.test",
            "aud": "oaiapp_1",
            "sub": "user-123",
            "email": "user@example.com",
            "nonce": "nonce-1",
            "iat": now.timeIntervalSince1970,
            "exp": now.timeIntervalSince1970 + 3600,
        ]
        for (key, value) in overrides { claims[key] = value }
        return claims
    }

    private func validate(_ token: String, keys: JWKSet) throws -> IDTokenClaims {
        try IDTokenValidator.validate(
            token, keys: keys, issuer: "https://auth.test", audience: "oaiapp_1", nonce: "nonce-1", now: now
        )
    }

    func testAcceptsAProperlySignedToken() throws {
        let signer = try TestSigner()
        let result = try validate(try signer.token(claims: claims()), keys: signer.keySet)
        XCTAssertEqual(result.subject, "user-123")
        XCTAssertEqual(result.email, "user@example.com")
    }

    func testAcceptsAudienceArray() throws {
        let signer = try TestSigner()
        XCTAssertNoThrow(try validate(try signer.token(claims: claims(["aud": ["other", "oaiapp_1"]])), keys: signer.keySet))
    }

    func testRejectsTokenSignedByAnotherKey() throws {
        let signer = try TestSigner()
        let impostor = try TestSigner() // same kid, different key
        XCTAssertThrowsError(try validate(try impostor.token(claims: claims()), keys: signer.keySet)) {
            XCTAssertEqual($0 as? IDTokenError, .badSignature)
        }
    }

    func testRejectsTamperedPayload() throws {
        let signer = try TestSigner()
        let parts = try signer.token(claims: claims()).split(separator: ".").map(String.init)
        let forgedPayload = try JSONSerialization.data(withJSONObject: claims(["sub": "someone-else"])).base64URLEncodedString()
        XCTAssertThrowsError(try validate("\(parts[0]).\(forgedPayload).\(parts[2])", keys: signer.keySet)) {
            XCTAssertEqual($0 as? IDTokenError, .badSignature)
        }
    }

    func testRejectsUnsignedAndUnknownKeyTokens() throws {
        let signer = try TestSigner()
        XCTAssertThrowsError(try validate(try signer.token(claims: claims(), algorithm: "none"), keys: signer.keySet)) {
            XCTAssertEqual($0 as? IDTokenError, .unsupportedAlgorithm)
        }
        let other = try TestSigner(kid: "rotated-key")
        XCTAssertThrowsError(try validate(try other.token(claims: claims()), keys: signer.keySet)) {
            XCTAssertEqual($0 as? IDTokenError, .unknownKey)
        }
        XCTAssertThrowsError(try validate("not-a-jwt", keys: signer.keySet)) {
            XCTAssertEqual($0 as? IDTokenError, .malformed)
        }
    }

    func testRejectsWrongIssuerAudienceNonceAndExpiry() throws {
        let signer = try TestSigner()
        let cases: [([String: Any], IDTokenError)] = [
            (["iss": "https://evil.test"], .wrongIssuer),
            (["aud": "oaiapp_other"], .wrongAudience),
            (["nonce": "replayed"], .nonceMismatch),
            (["exp": now.timeIntervalSince1970 - 600], .expired),
            (["sub": ""], .missingSubject),
        ]
        for (overrides, expected) in cases {
            XCTAssertThrowsError(try validate(try signer.token(claims: claims(overrides)), keys: signer.keySet)) {
                XCTAssertEqual($0 as? IDTokenError, expected)
            }
        }
    }

    func testValidatesAgainstOpenAIStyleKeyEncoding() throws {
        // A modulus whose top bit is set needs a leading zero in DER; make sure the wrapper adds it.
        let encoded = DER.integer(Data([0x80, 0x01]))
        XCTAssertEqual(Array(encoded), [0x02, 0x03, 0x00, 0x80, 0x01])
        XCTAssertEqual(Array(DER.length(300)), [0x82, 0x01, 0x2C])
    }
}
