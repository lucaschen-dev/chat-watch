import Foundation

/// What to tell the user about a failure, and what they can do about it.
public struct UserFacingError: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case retry
        case reconnect
        case manageUsage
        case pickAnotherModel
        case none
    }

    public let message: String
    public let action: Action

    public init(message: String, action: Action) {
        self.message = message
        self.action = action
    }

    public static func describe(_ error: Error) -> UserFacingError {
        if error is CancellationError {
            return UserFacingError(message: AppLanguage.text("Stopped"), action: .none)
        }
        if let auth = error as? AuthError {
            return describe(auth)
        }
        if let api = error as? ChatAPIError {
            return describe(api)
        }
        return UserFacingError(message: AppLanguage.text("Something went wrong. Try again."), action: .retry)
    }

    public static func describe(_ error: AuthError) -> UserFacingError {
        switch error {
        case .notSignedIn:
            return UserFacingError(message: AppLanguage.text("Connect ChatGPT on your iPhone first."), action: .reconnect)
        case .reconnectRequired:
            return UserFacingError(message: AppLanguage.text("Your sign-in expired. Reconnect on your iPhone."), action: .reconnect)
        case .unknownAttempt:
            return UserFacingError(message: AppLanguage.text("This connection attempt expired. Try again on your iPhone."), action: .reconnect)
        case .stateMismatch, .clientMismatch, .registrationIncomplete:
            return UserFacingError(message: AppLanguage.text("The authorization could not be verified. Reconnect on your iPhone."), action: .reconnect)
        case .codeRejected:
            return UserFacingError(message: AppLanguage.text("The authorization code expired. Reconnect on your iPhone."), action: .reconnect)
        case .planUsageNotGranted:
            return UserFacingError(message: AppLanguage.text("Allow ChatGPT plan access when reconnecting on your iPhone."), action: .reconnect)
        case .identityMismatch:
            return UserFacingError(message: AppLanguage.text("To switch accounts, remove the current account on your watch first."), action: .reconnect)
        case .invalidIDToken:
            return UserFacingError(message: AppLanguage.text("Your sign-in could not be verified. Reconnect on your iPhone."), action: .reconnect)
        case .oauth(_, _, let status):
            if status >= 500 {
                return UserFacingError(message: AppLanguage.text("OpenAI sign-in is temporarily unavailable. Try again later."), action: .retry)
            }
            return UserFacingError(message: AppLanguage.text("The sign-in service returned an error. Try again."), action: .retry)
        case .network:
            return UserFacingError(message: AppLanguage.text("You’re offline. Try again when connected."), action: .retry)
        }
    }

    public static func describe(_ error: ChatAPIError) -> UserFacingError {
        switch error {
        case .interrupted:
            return UserFacingError(message: AppLanguage.text("The reply was interrupted. You can retry."), action: .retry)
        case .incomplete:
            return UserFacingError(message: AppLanguage.text("The reply is incomplete. You can retry."), action: .retry)
        case .network:
            return UserFacingError(message: AppLanguage.text("You’re offline. Your question is saved. Try again when connected."), action: .retry)
        case .badResponse:
            return UserFacingError(message: AppLanguage.text("The service returned an unreadable response. Try again later."), action: .retry)
        case .server(let status, let body, _):
            switch body.code {
            case "provider_key_rejected":
                return UserFacingError(message: AppLanguage.text("This provider rejected the API key. Update it on your iPhone."), action: .none)
            case "provider_permission_denied":
                return UserFacingError(message: AppLanguage.text("The provider denied access. Check the key permissions and account region."), action: .none)
            case "provider_quota_exceeded":
                return UserFacingError(message: AppLanguage.text("Check your API quota or billing with this provider."), action: .retry)
            case "provider_model_unavailable":
                return UserFacingError(message: AppLanguage.text("No reply is available from this model. Choose an available model."), action: .pickAnotherModel)
            case "provider_unavailable", "provider_request_failed":
                return UserFacingError(message: AppLanguage.text("The service is temporarily unavailable. Try again later."), action: .retry)
            case "subscription_sharing_usage_limit_exceeded":
                return UserFacingError(
                    message: AppLanguage.text("You reached your usage limit. Check chatgpt.com/settings/usage."), action: .manageUsage
                )
            case "subscription_sharing_user_not_eligible":
                return UserFacingError(message: AppLanguage.text("This account or workspace cannot use the ChatGPT plan in this app."), action: .none)
            case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
                return UserFacingError(message: AppLanguage.text("Plan usage is temporarily unavailable. Try again later."), action: .retry)
            case "subscription_sharing_unsupported_capability":
                return UserFacingError(message: AppLanguage.text("This model cannot handle the request. Try another model."), action: .pickAnotherModel)
            case "subscription_sharing_route_not_supported":
                return UserFacingError(message: AppLanguage.text("This type of request is unavailable."), action: .none)
            case "subscription_sharing_invalid_user":
                return UserFacingError(message: AppLanguage.text("Account verification failed. Reconnect on your iPhone."), action: .reconnect)
            case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
                return UserFacingError(message: AppLanguage.text("This action needs authorization. Reconnect on your iPhone."), action: .reconnect)
            default:
                break
            }
            switch status {
            case 401:
                return UserFacingError(message: AppLanguage.text("Sign-in was not accepted. Reconnect on your iPhone."), action: .reconnect)
            case 403:
                return UserFacingError(message: AppLanguage.text("The service denied access. Check region and permissions."), action: .none)
            case 429:
                return UserFacingError(message: AppLanguage.text("You reached a rate or usage limit. Try again later."), action: .manageUsage)
            case 503:
                return UserFacingError(message: AppLanguage.text("The service is temporarily unavailable. Try again later."), action: .retry)
            case .some(let code) where code >= 500:
                return UserFacingError(message: AppLanguage.text("The service returned an error. Try again later."), action: .retry)
            default:
                return UserFacingError(message: AppLanguage.text("The request failed. Try again."), action: .retry)
            }
        }
    }
}
