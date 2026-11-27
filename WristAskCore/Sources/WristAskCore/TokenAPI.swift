import Foundation

/// The token endpoint's success body.
public struct TokenResponse: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let idToken: String?
    public let tokenType: String
    public let expiresIn: Int
    public let scope: String?
    public let earliestRefreshAt: Date?

    public init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = object["access_token"] as? String, !access.isEmpty
        else { return nil }
        accessToken = access
        refreshToken = (object["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        idToken = (object["id_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        tokenType = (object["token_type"] as? String) ?? "Bearer"
        expiresIn = (object["expires_in"] as? NSNumber)?.intValue ?? 3600
        scope = object["scope"] as? String
        earliestRefreshAt = TokenResponse.date(from: object["earliest_refresh_at"])
    }

    /// Accepts Unix seconds, Unix milliseconds, or an ISO 8601 string.
    static func date(from value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            guard raw > 0 else { return nil }
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
        }
        if let string = value as? String {
            if let raw = Double(string) { return date(from: NSNumber(value: raw)) }
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return withFraction.date(from: string) ?? ISO8601DateFormatter().date(from: string)
        }
        return nil
    }
}

/// An error body from the token endpoint or the API, in any of the shapes OpenAI uses.
public struct ServerErrorBody: Sendable, Equatable {
    public var code: String?
    public var message: String?
    public var param: String?

    public init(code: String? = nil, message: String? = nil, param: String? = nil) {
        self.code = code
        self.message = message
        self.param = param
    }

    public init(data: Data) {
        self.init()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(data: data.prefix(300), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            message = (text?.isEmpty ?? true) ? nil : text
            return
        }
        if let nested = object["error"] as? [String: Any] {
            code = (nested["code"] as? String) ?? (nested["type"] as? String)
            message = nested["message"] as? String
            param = nested["param"] as? String
        } else if let flat = object["error"] as? String {
            code = flat
            message = object["error_description"] as? String
        } else if let detail = object["detail"] as? String {
            message = detail
        } else if let detail = object["detail"] as? [String: Any] {
            code = detail["code"] as? String
            message = detail["message"] as? String
        } else {
            code = object["code"] as? String
            message = object["message"] as? String
        }
    }
}

public enum TokenRequest {
    public static func authorizationCode(
        config: ServiceConfig, clientID: String, code: String, codeVerifier: String, redirectURI: String
    ) -> URLRequest {
        form(config.tokenURL, [
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("redirect_uri", redirectURI),
            ("resource", config.resource),
        ])
    }

    /// `scope` is deliberately omitted so the existing grant is kept.
    public static func refresh(config: ServiceConfig, clientID: String, refreshToken: String) -> URLRequest {
        form(config.tokenURL, [
            ("grant_type", "refresh_token"),
            ("client_id", clientID),
            ("refresh_token", refreshToken),
            ("resource", config.resource),
        ])
    }

    public static func revoke(config: ServiceConfig, clientID: String, refreshToken: String) -> URLRequest {
        form(config.revocationURL, [
            ("token", refreshToken),
            ("token_type_hint", "refresh_token"),
            ("client_id", clientID),
        ])
    }

    private static func form(_ url: URL, _ items: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(FormEncoding.query(items).utf8)
        request.timeoutInterval = 45
        return request
    }
}

/// Refresh-token failures after which the saved tokens can never work again.
public enum RefreshFailure {
    public static let terminalCodes: Set<String> = [
        "invalid_grant",
        "invalid_refresh_token",
        "token_expired",
        "refresh_token_expired",
        "refresh_token_invalidated",
        "refresh_token_reused",
    ]
}
