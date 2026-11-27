import Foundation

/// Where the OpenAI sign-in and API endpoints live.
///
/// Production values come from OpenAI's "Sign in with ChatGPT" docs for
/// open-source clients. `custom` exists so debug builds can point at a local
/// mock server.
public struct ServiceConfig: Sendable, Equatable {
    public var authorizeURL: URL
    public var tokenURL: URL
    public var revocationURL: URL
    public var jwksURL: URL
    public var issuer: String
    public var apiBaseURL: URL
    /// The OAuth `resource` the access token is issued for.
    public var resource: String

    public static let production = ServiceConfig(
        authorizeURL: URL(string: "https://auth.openai.com/api/accounts/authorize")!,
        tokenURL: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!,
        revocationURL: URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!,
        jwksURL: URL(string: "https://auth.openai.com/.well-known/jwks.json")!,
        issuer: "https://auth.openai.com",
        apiBaseURL: URL(string: "https://api.openai.com/v1")!,
        resource: "https://api.openai.com/v1"
    )

    public static func custom(authBase: URL, apiBase: URL) -> ServiceConfig {
        ServiceConfig(
            authorizeURL: authBase.appendingPathComponent("api/accounts/authorize"),
            tokenURL: authBase.appendingPathComponent("api/accounts/oauth/token"),
            revocationURL: authBase.appendingPathComponent("api/accounts/oauth/revoke"),
            jwksURL: authBase.appendingPathComponent(".well-known/jwks.json"),
            issuer: authBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            apiBaseURL: apiBase,
            resource: ServiceConfig.production.resource
        )
    }

    public var modelsURL: URL { apiBaseURL.appendingPathComponent("models") }
    public var responsesURL: URL { apiBaseURL.appendingPathComponent("responses") }
}

public enum AppIdentity {
    /// Sent as `agent_name_hint` on first registration. Keep it stable across installs.
    public static let agentName = "Chat Watch"
    public static let registrationClientID = "dynamic_agent_client"
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    public static let planScope = "chatgpt.tokens.use.direct"
    public static let callbackHost = "127.0.0.1"
    public static let callbackPath = "/auth/callback"
    public static let preferredCallbackPort: UInt16 = 1455
    public static let webAuthCallbackScheme = "wristask-auth"
    public static let usageSettingsURL = URL(string: "https://chatgpt.com/settings/usage")!

    public static func redirectURI(port: UInt16) -> String {
        "http://\(callbackHost):\(port)\(callbackPath)"
    }
}

public extension ServiceConfig {
    #if DEBUG
    /// Debug builds can be pointed at the local mock in `Tools/mock_openai.py`,
    /// which is only ever reached on 127.0.0.1, in either of two ways:
    /// - the launch argument `-mockPort 8787`
    /// - the environment variable `WRISTASK_MOCK_PORT=8787`. Setting it for a whole
    ///   simulator (`xcrun simctl spawn <device> launchctl setenv …`) also covers
    ///   launches the system makes on its own, such as waking the watch app in
    ///   the background to receive a sign-in result.
    static func current(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ServiceConfig {
        var port = defaults.integer(forKey: "mockPort")
        if port == 0, let value = environment["WRISTASK_MOCK_PORT"] {
            port = Int(value) ?? 0
        }
        if (1...65535).contains(port),
           let auth = URL(string: "http://127.0.0.1:\(port)"),
           let api = URL(string: "http://127.0.0.1:\(port)/v1") {
            return .custom(authBase: auth, apiBase: api)
        }
        return .production
    }
    #else
    static func current() -> ServiceConfig { .production }
    #endif
}
