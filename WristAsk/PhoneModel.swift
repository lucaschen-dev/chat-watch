import Foundation
import Observation
import UIKit
import WristAskCore

/// Manages pairing, service setup and the opt-in mirror of recent Watch chats.
@MainActor
@Observable
final class PhoneModel {
    enum Step: Equatable {
        case idle
        case preparing
        case authorizing
        case handingOff
        /// The result is queued; the watch finishes when its app is opened.
        case waitingForWatch
        case failed(String)
    }

    private(set) var step: Step = .idle
    private(set) var watch = PhoneLink.Snapshot()
    private(set) var recentConversations: [RecentConversation] = []
    private(set) var historySyncID: UUID?
    var isHistorySyncEnabled: Bool { historySyncID != nil }

    @ObservationIgnored private let historyStore = RecentHistoryStore(fileName: "watch-recent-conversations.json")
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var deletedConversationIDs: [UUID] = []
    @ObservationIgnored private var historyRevision: Date = .distantPast
    @ObservationIgnored private var keyChangeInProgress = false
    @ObservationIgnored private var appearance: PairedAppearance?

    private enum HistoryKey {
        static let syncID = "historySyncID"
        static let deletedIDs = "historySyncDeletedIDs"
        static let revision = "historySyncRevision"
    }

    @ObservationIgnored private let link = PhoneLink()
    @ObservationIgnored private let config = ServiceConfig.current()
    private var usedAttemptIDs: Set<String> = []
    @ObservationIgnored private var activeAttemptID: String?
    @ObservationIgnored private var queuedHandoff: AuthHandoff?
    @ObservationIgnored private var isResending = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var presenter: WebAuthPresenter?
    @ObservationIgnored private var server: LoopbackCallbackServer?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private enum FlowError: Error {
        case cancelled
        case couldNotStart
        case noCallback
    }

    var isBusy: Bool {
        switch step {
        case .preparing, .authorizing, .handingOff: true
        case .idle, .waitingForWatch, .failed: false
        }
    }

    var isConnected: Bool { watch.status?.connected == true }

    /// A sign-in request the watch published earlier and that has not been used.
    /// With one in hand the sign-in can start even if the watch app is closed:
    /// the system wakes it in the background to receive the result.
    private var standingRequest: LoginRequest? {
        guard let offered = watch.loginRequest, !usedAttemptIDs.contains(offered.attemptID),
              Date().timeIntervalSince(offered.createdAt) < 50 * 60
        else { return nil }
        return offered
    }

    /// Whether tapping the button can work right now.
    var isWatchReady: Bool { watch.isReachable || standingRequest != nil }
    var connectedEmail: String? { isConnected ? watch.status?.email : nil }

    func start() {
        guard !started else { return }
        started = true
        Diagnostics.log("phone: start, auth host \(config.authorizeURL.host ?? "?")")
        historySyncID = defaults.string(forKey: HistoryKey.syncID).flatMap(UUID.init(uuidString:))
        historyRevision = defaults.object(forKey: HistoryKey.revision) as? Date ?? .distantPast
        deletedConversationIDs = defaults.stringArray(forKey: HistoryKey.deletedIDs)?.compactMap(UUID.init(uuidString:)) ?? []
        if isHistorySyncEnabled {
            recentConversations = historyStore.load()?.conversations ?? []
            recentConversations.removeAll { deletedConversationIDs.contains($0.id) }
        } else {
            try? historyStore.clear()
        }
        link.onChange = { [weak self] snapshot in self?.apply(snapshot) }
        link.onHistory = { [weak self] history in self?.receiveHistory(history) }
        link.activate()
        apply(link.snapshot())
        #if DEBUG
        // Scripted runs: `-autoConnect YES` starts the sign-in once the watch is reachable.
        if UserDefaults.standard.bool(forKey: "autoConnect") {
            Task {
                for _ in 0..<60 where !watch.isReachable {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                await connect()
            }
        }
        #endif
    }

    private func apply(_ snapshot: PhoneLink.Snapshot) {
        if snapshot != watch {
            Diagnostics.log(
                "phone: watch paired=\(snapshot.isPaired) installed=\(snapshot.isWatchAppInstalled) "
                    + "reachable=\(snapshot.isReachable) "
                    + "status=\(snapshot.status.map { "connected=\($0.connected) attempt=\(Diagnostics.short($0.attemptID)) error=\($0.errorMessage ?? "-")" } ?? "none") "
                    + "request=\(Diagnostics.short(snapshot.loginRequest?.attemptID))"
            )
        }
        watch = snapshot
        publishSettings()
        guard step == .waitingForWatch else { return }

        // The watch reports the outcome of a queued handoff through its published status.
        if let status = snapshot.status, status.attemptID == activeAttemptID {
            finishQueued(status)
            return
        }
        // And as soon as the watch app is on screen, hand the result over directly.
        if snapshot.isReachable, let handoff = queuedHandoff, !isResending {
            isResending = true
            Task {
                let status = await link.sendDirectly(handoff)
                isResending = false
                if let status, step == .waitingForWatch {
                    watch.status = status
                    finishQueued(status)
                }
            }
        }
    }

    private func finishQueued(_ status: WatchStatus) {
        Diagnostics.log("phone: queued result settled, connected=\(status.connected) error=\(status.errorMessage ?? "-")")
        queuedHandoff = nil
        link.clearQueuedHandoff()
        step = status.connected ? .idle : .failed(status.errorMessage ?? AppLanguage.text("The watch did not finish connecting. Try again."))
    }

    func becameActive() async {
        Diagnostics.log("phone: became active, step=\(step)")
        apply(link.snapshot())
        if step == .authorizing {
            await server?.resumeIfNeeded()
        }
    }

    func enteredBackground() {
        Diagnostics.log("phone: entered background, step=\(step)")
        guard step == .authorizing, backgroundTask == .invalid else { return }
        // Keep the callback listener alive for a moment, e.g. while the user
        // switches apps to read a verification code.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ChatGPT sign-in") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Provider keys

    func hasAPIKey(for provider: AIProvider) -> Bool {
        watch.connectedProviders.contains(provider)
    }

    func saveAPIKey(_ key: String, for provider: AIProvider) async throws {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw SetupError.invalidKey }
        try await changeKey(ProviderKeyChange(provider: provider, key: cleanKey))
    }

    func removeAPIKey(for provider: AIProvider) async throws {
        try await changeKey(ProviderKeyChange(provider: provider, key: nil))
    }

    private func changeKey(_ change: ProviderKeyChange) async throws {
        guard change.provider.usesAPIKey, !keyChangeInProgress else { throw SetupError.unavailable }
        guard link.snapshot().isReachable else { throw SetupError.openWatch }
        keyChangeInProgress = true
        defer { keyChangeInProgress = false }
        switch await link.changeProviderKey(change) {
        case .saved:
            if !watch.connectedProviders.contains(change.provider) { watch.connectedProviders.append(change.provider) }
        case .removed:
            watch.connectedProviders.removeAll { $0 == change.provider }
        case .invalid: throw SetupError.invalidKey
        case .unavailable: throw SetupError.unavailable
        case .keychain: throw SetupError.secureStorage
        case nil: throw SetupError.openWatch
        }
    }

    private enum SetupError: LocalizedError {
        case openWatch
        case invalidKey
        case unavailable
        case secureStorage

        var errorDescription: String? {
            switch self {
            case .openWatch:
                AppLanguage.text("Open Chat Watch on your Apple Watch and try again.")
            case .invalidKey:
                AppLanguage.text("This API key was not accepted. Check its value and permissions.")
            case .unavailable:
                AppLanguage.text("Could not verify a model for this provider. Check your connection and API access, then try again.")
            case .secureStorage:
                AppLanguage.text("The watch could not update its Keychain. Unlock it and try again.")
            }
        }
    }

    // MARK: Paired conversation history

    func setHistorySyncEnabled(_ enabled: Bool) {
        guard enabled != isHistorySyncEnabled else { return }
        if enabled {
            historySyncID = UUID()
        } else {
            historySyncID = nil
            recentConversations = []
            try? historyStore.clear()
        }
        defaults.set(historySyncID?.uuidString, forKey: HistoryKey.syncID)
        historyRevision = .distantPast
        defaults.removeObject(forKey: HistoryKey.revision)
        publishSettings()
    }

    func deleteConversation(_ conversation: RecentConversation) {
        guard isHistorySyncEnabled, recentConversations.contains(where: { $0.id == conversation.id }) else { return }
        if !deletedConversationIDs.contains(conversation.id) {
            deletedConversationIDs.append(conversation.id)
            defaults.set(deletedConversationIDs.map(\.uuidString), forKey: HistoryKey.deletedIDs)
        }
        recentConversations.removeAll { $0.id == conversation.id }
        try? historyStore.save(RecentHistory(conversations: recentConversations))
        publishSettings()
    }

    func setAppearance(_ newValue: PairedAppearance) {
        guard appearance != newValue else { return }
        appearance = newValue
        publishSettings()
    }

    private func publishSettings() {
        link.publish(settings: PairedSettings(
            language: AppLanguage.preferred(),
            historySyncID: historySyncID,
            deletedConversationIDs: deletedConversationIDs,
            appearance: appearance
        ))
    }

    private func receiveHistory(_ history: HistoryTransfer) {
        guard history.syncID == historySyncID, history.revision > historyRevision else { return }
        let conversations = history.conversations.filter { !deletedConversationIDs.contains($0.id) }
        do {
            try historyStore.save(RecentHistory(conversations: conversations))
            historyRevision = history.revision
            defaults.set(historyRevision, forKey: HistoryKey.revision)
            recentConversations = conversations
        } catch {
            Diagnostics.log("phone: could not save the paired conversation archive")
        }
    }

    // MARK: The sign-in flow

    func connect() async {
        guard !isBusy else { return }
        step = .preparing

        // The PKCE secret is created and kept on the watch, so the attempt comes from there.
        var request = await link.requestFreshAttempt()
        var source = "fresh"
        if request == nil {
            watch = link.snapshot()
            request = standingRequest
            source = "standing"
        }
        guard let request else {
            Diagnostics.log("phone: connect, no sign-in request from the watch")
            step = .failed(AppLanguage.text("Open Chat Watch on your Apple Watch and try again."))
            return
        }
        Diagnostics.log(
            "phone: connect, \(source) request attempt=\(Diagnostics.short(request.attemptID)) "
                + "reauthorization=\(request.isReauthorization)"
        )
        usedAttemptIDs.insert(request.attemptID)
        activeAttemptID = request.attemptID

        let server = LoopbackCallbackServer()
        self.server = server
        defer {
            server.stop()
            self.server = nil
            endBackgroundTask()
        }

        do {
            let port = try await server.start(preferredPort: AppIdentity.preferredCallbackPort)
            let redirectURI = AppIdentity.redirectURI(port: port)
            let url = AuthorizeURL.make(config: config, request: request, redirectURI: redirectURI)
            Diagnostics.log("phone: listening on port \(port), opening \(url.host ?? "?")\(url.path)")

            step = .authorizing
            let query = try await authorize(url: url, state: request.state, server: server)
            Diagnostics.log("phone: callback parameters \(query.items.keys.sorted())")

            switch try CallbackEvaluator.evaluate(query, expectedState: request.state) {
            case .denied(let error, _):
                Diagnostics.log("phone: authorization denied, error=\(error)")
                step = .failed(
                    error == "access_denied"
                        ? AppLanguage.text("Allow the app to use your ChatGPT plan to finish connecting.")
                        : AppLanguage.text("Authorization was not completed. Try again.")
                )
            case .authorized(let code, let clientID, let scope):
                step = .handingOff
                let handoff = AuthHandoff(
                    attemptID: request.attemptID, code: code, state: request.state,
                    clientID: clientID, redirectURI: redirectURI, scope: scope
                )
                Diagnostics.log("phone: authorized, client id returned=\(clientID != nil), handing to the watch")
                switch await link.deliver(handoff) {
                case .answered(let status):
                    Diagnostics.log("phone: watch answered, connected=\(status.connected) error=\(status.errorMessage ?? "-")")
                    watch.status = status
                    step = status.connected ? .idle : .failed(status.errorMessage ?? AppLanguage.text("The watch did not finish connecting. Try again."))
                case .queued:
                    Diagnostics.log("phone: watch not reachable, result queued")
                    queuedHandoff = handoff
                    step = .waitingForWatch
                    apply(link.snapshot())
                }
            }
        } catch FlowError.cancelled {
            // Closing the sheet by hand looks the same as a sign-in page that never
            // came back to the app, so say what happened instead of going quiet.
            Diagnostics.log("phone: sign-in sheet closed before any callback")
            step = .failed(AppLanguage.text("The sign-in window closed before OpenAI authorization was received."))
        } catch FlowError.couldNotStart {
            Diagnostics.log("phone: sign-in sheet could not start")
            step = .failed(AppLanguage.text("Could not open the sign-in page. Try again."))
        } catch FlowError.noCallback {
            Diagnostics.log("phone: sheet finished without a callback")
            step = .failed(AppLanguage.text("The sign-in page closed without returning a result. Try again."))
        } catch CallbackError.stateMismatch {
            Diagnostics.log("phone: callback state mismatch")
            step = .failed(AppLanguage.text("The sign-in response did not match the request. Try again."))
        } catch CallbackError.missingCode {
            Diagnostics.log("phone: callback without a code")
            step = .failed(AppLanguage.text("The sign-in response was missing an authorization code. Try again."))
        } catch {
            Diagnostics.log("phone: flow failed, \(Diagnostics.describe(error))")
            step = .failed(AppLanguage.text("Could not complete sign-in. Try again."))
        }
    }

    /// Shows the sign-in sheet and waits for the redirect to reach the local listener.
    private func authorize(url: URL, state: String, server: LoopbackCallbackServer) async throws -> CallbackQuery {
        let presenter = WebAuthPresenter()
        self.presenter = presenter

        let query: CallbackQuery = try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeOnce<Result<CallbackQuery, Error>> { continuation.resume(with: $0) }
            server.onCallback(expectedState: state) { query in
                gate.fire(.success(query))
            }
            let started = presenter.start(url: url) { result in
                switch result {
                case .success: Diagnostics.log("phone: sign-in sheet finished on the app's callback")
                case .failure(let error): Diagnostics.log("phone: sign-in sheet ended, \(Diagnostics.describe(error))")
                }
                switch result {
                case .success:
                    // The sheet closed on our redirect; the listener already has the query.
                    // If it somehow does not, give up shortly after instead of hanging.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { gate.fire(.failure(FlowError.noCallback)) }
                case .failure(let error):
                    gate.fire(.failure(WebAuthPresenter.isUserCancellation(error) ? FlowError.cancelled : error))
                }
            }
            if !started {
                gate.fire(.failure(FlowError.couldNotStart))
            }
        }

        // The sheet normally dismisses itself; close it if it is still up.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            presenter.cancel()
            if self?.presenter === presenter { self?.presenter = nil }
        }
        return query
    }

    func dismissError() {
        if case .failed = step { step = .idle }
    }
}
