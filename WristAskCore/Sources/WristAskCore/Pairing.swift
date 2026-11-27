import Foundation

/// One sign-in attempt. Lives only on the watch: the PKCE verifier never leaves it.
public struct LoginAttempt: Codable, Sendable, Equatable {
    public let id: String
    public let state: String
    public let nonce: String
    public let codeVerifier: String
    public let hostID: String
    public let createdAt: Date
    /// Set when re-authorizing an account this watch already registered.
    public let existingClientID: String?
    public let expectedSubject: String?
    public let idTokenHint: String?
    public let loginHint: String?
    public let forceConsent: Bool

    /// The part that is safe to hand to the iPhone.
    public var request: LoginRequest {
        LoginRequest(
            attemptID: id,
            state: state,
            nonce: nonce,
            codeChallenge: PKCE.challenge(for: codeVerifier),
            hostID: hostID,
            clientID: existingClientID,
            idTokenHint: idTokenHint,
            loginHint: loginHint,
            forceConsent: forceConsent,
            createdAt: createdAt
        )
    }
}

/// What the iPhone needs to open the OpenAI authorization page for the watch.
public struct LoginRequest: Codable, Sendable, Equatable {
    public let attemptID: String
    public let state: String
    public let nonce: String
    public let codeChallenge: String
    public let hostID: String
    public let clientID: String?
    public let idTokenHint: String?
    public let loginHint: String?
    public let forceConsent: Bool
    public let createdAt: Date

    public var isReauthorization: Bool { clientID != nil }
}

/// The one-time authorization result the iPhone passes back to the watch.
/// Useless on its own: redeeming the code needs the verifier held by the watch.
public struct AuthHandoff: Codable, Sendable, Equatable {
    public let attemptID: String
    public let code: String
    public let state: String
    public let clientID: String?
    public let redirectURI: String
    public let scope: String?

    public init(attemptID: String, code: String, state: String, clientID: String?, redirectURI: String, scope: String?) {
        self.attemptID = attemptID
        self.code = code
        self.state = state
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scope = scope
    }
}

/// The watch's answer to a handoff, and the status it keeps published for the iPhone.
public struct WatchStatus: Codable, Sendable, Equatable {
    public var connected: Bool
    public var email: String?
    /// The attempt this status reports on, if it is the result of a handoff.
    public var attemptID: String?
    public var errorMessage: String?
    public var updatedAt: Date

    public init(connected: Bool, email: String? = nil, attemptID: String? = nil, errorMessage: String? = nil, updatedAt: Date = Date()) {
        self.connected = connected
        self.email = email
        self.attemptID = attemptID
        self.errorMessage = errorMessage
        self.updatedAt = updatedAt
    }
}

/// Dictionary keys and helpers for WatchConnectivity payloads.
public enum PairingMessage {
    public static let kindKey = "kind"
    public static let payloadKey = "payload"
    public static let errorKey = "error"

    public static let freshAttempt = "freshAttempt"
    public static let authHandoff = "authHandoff"

    public static let contextLoginRequest = "loginRequest"
    public static let contextStatus = "status"
    /// iPhone → watch: an authorization result waiting for the watch app to open.
    public static let contextHandoff = "handoff"

    public static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from any: Any?) -> T? {
        guard let data = any as? Data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }
}
