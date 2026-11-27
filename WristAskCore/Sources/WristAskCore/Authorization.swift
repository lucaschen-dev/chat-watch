import Foundation

public enum AuthorizeURL {
    /// Builds the OpenAI authorization URL for a first registration or a re-authorization.
    public static func make(config: ServiceConfig, request: LoginRequest, redirectURI: String) -> URL {
        var items: [(String, String)] = []
        if let clientID = request.clientID {
            items.append(("client_id", clientID))
        } else {
            items.append(("client_id", AppIdentity.registrationClientID))
            items.append(("agent_name_hint", AppIdentity.agentName))
        }
        items.append(("ext_agent_host_id", request.hostID))
        if request.clientID != nil {
            if let hint = request.idTokenHint { items.append(("id_token_hint", hint)) }
            if let login = request.loginHint { items.append(("login_hint", login)) }
        }
        items.append(contentsOf: [
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", AppIdentity.scopes),
            ("resource", config.resource),
            ("state", request.state),
            ("nonce", request.nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", request.codeChallenge),
        ])
        if request.forceConsent {
            items.append(("prompt", "consent"))
        }
        var components = URLComponents(url: config.authorizeURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = FormEncoding.query(items)
        return components.url!
    }
}

/// The query the browser delivers to the loopback callback.
public struct CallbackQuery: Sendable, Equatable {
    public let path: String
    public let items: [String: String]

    public init(path: String, items: [String: String]) {
        self.path = path
        self.items = items
    }

    /// Parses the first line of an HTTP request, e.g. `GET /auth/callback?code=… HTTP/1.1`.
    public init?(requestHead: String) {
        guard let firstLine = requestHead.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).first else { return nil }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        self.init(target: String(parts[1]))
    }

    public init?(target: String) {
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let rawPath = pieces.first, rawPath.hasPrefix("/") else { return nil }
        var items: [String: String] = [:]
        if pieces.count > 1 {
            for pair in pieces[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = FormEncoding.decode(String(kv[0]))
                let value = kv.count > 1 ? FormEncoding.decode(String(kv[1])) : ""
                if items[key] == nil { items[key] = value }
            }
        }
        self.init(path: String(rawPath), items: items)
    }

    public var isCallbackPath: Bool { path == AppIdentity.callbackPath }
}

public enum CallbackOutcome: Sendable, Equatable {
    case authorized(code: String, clientID: String?, scope: String?)
    case denied(error: String, description: String?)
}

public enum CallbackError: Error, Equatable {
    case stateMismatch
    case missingCode
}

public enum CallbackEvaluator {
    /// Validates `state` first, then reports either the authorization code or the OAuth error.
    public static func evaluate(_ query: CallbackQuery, expectedState: String) throws -> CallbackOutcome {
        guard let state = query.items["state"], state == expectedState else {
            throw CallbackError.stateMismatch
        }
        if let error = query.items["error"], !error.isEmpty {
            return .denied(error: error, description: query.items["error_description"])
        }
        guard let code = query.items["code"], !code.isEmpty else {
            throw CallbackError.missingCode
        }
        let clientID = query.items["client_id"].flatMap { $0.isEmpty ? nil : $0 }
        return .authorized(code: code, clientID: clientID, scope: query.items["scope"])
    }
}
