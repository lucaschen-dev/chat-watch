import WatchKit

/// Opens the system's text entry for a spoken question.
///
/// watchOS has no speech-recognition API for apps, so dictation has to go
/// through the system input screen. Asking WatchKit for plain text with no
/// suggestions is the form that lets the system start in dictation where it
/// supports that; otherwise the usual input screen appears, with its
/// microphone button.
@MainActor
enum VoiceInput {
    static var isAvailable: Bool {
        WKApplication.shared().visibleInterfaceController != nil
    }

    /// Returns false if there is nothing to present from, so the caller can fall back.
    @discardableResult
    static func present(onText: @escaping @MainActor (String) -> Void) -> Bool {
        guard let controller = WKApplication.shared().visibleInterfaceController else { return false }
        controller.presentTextInputController(withSuggestions: nil, allowedInputMode: .plain) { results in
            guard let text = results?.first as? String else { return } // nil when cancelled
            Task { @MainActor in onText(text) }
        }
        return true
    }
}
