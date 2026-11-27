import AuthenticationServices
import UIKit
import WristAskCore

/// Presents the OpenAI sign-in page in the system's web authentication sheet.
@MainActor
final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// Returns false if the sheet could not be shown.
    func start(url: URL, completion: @escaping @MainActor (Result<URL, Error>) -> Void) -> Bool {
        let session = ASWebAuthenticationSession(
            url: url, callback: .customScheme(AppIdentity.webAuthCallbackScheme)
        ) { callbackURL, error in
            Task { @MainActor in
                if let callbackURL {
                    completion(.success(callbackURL))
                } else {
                    completion(.failure(error ?? URLError(.cancelled)))
                }
            }
        }
        session.presentationContextProvider = self
        // Share Safari's cookies so an existing ChatGPT login can be reused.
        session.prefersEphemeralWebBrowserSession = false
        #if DEBUG
        // Scripted runs: an ephemeral session skips the system's consent alert.
        if UserDefaults.standard.bool(forKey: "ephemeralLogin") {
            session.prefersEphemeralWebBrowserSession = true
        }
        #endif
        self.session = session
        return session.start()
    }

    func cancel() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let window = scene?.keyWindow ?? scene?.windows.first {
            return window
        }
        return scene.map { ASPresentationAnchor(windowScene: $0) } ?? ASPresentationAnchor()
    }

    static func isUserCancellation(_ error: Error) -> Bool {
        (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    }
}
