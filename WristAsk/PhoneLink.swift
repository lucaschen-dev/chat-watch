import Foundation
import WatchConnectivity
import WristAskCore

/// Resumes exactly once, whichever of several callbacks gets there first.
final class ResumeOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((Value) -> Void)?

    init(_ handler: @escaping (Value) -> Void) {
        self.handler = handler
    }

    func fire(_ value: Value) {
        lock.lock()
        let handler = self.handler
        self.handler = nil
        lock.unlock()
        handler?(value)
    }
}

/// The iPhone's side of the link to the watch.
final class PhoneLink: NSObject, WCSessionDelegate {
    struct Snapshot: Equatable {
        var isSupported = false
        var isPaired = false
        var isWatchAppInstalled = false
        var isReachable = false
        var status: WatchStatus?
        var loginRequest: LoginRequest?
        var connectedProviders: [AIProvider] = []
    }

    enum Delivery: Equatable {
        /// The watch answered right away.
        case answered(WatchStatus)
        /// Queued for the watch; it will finish when its app next runs.
        case queued
    }

    var onChange: (@MainActor (Snapshot) -> Void)?
    var onHistory: (@MainActor (HistoryTransfer) -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func snapshot() -> Snapshot {
        guard WCSession.isSupported() else { return Snapshot() }
        let session = WCSession.default
        guard session.activationState == .activated else { return Snapshot(isSupported: true) }
        let context = session.receivedApplicationContext
        return Snapshot(
            isSupported: true,
            isPaired: session.isPaired,
            isWatchAppInstalled: session.isWatchAppInstalled,
            isReachable: session.isReachable,
            status: PairingMessage.decode(WatchStatus.self, from: context[PairingMessage.contextStatus]),
            loginRequest: PairingMessage.decode(LoginRequest.self, from: context[PairingMessage.contextLoginRequest]),
            connectedProviders: PairingMessage.decode(
                [AIProvider].self, from: context[PairingMessage.contextConnectedProviders]
            ) ?? []
        )
    }

    private func notify() {
        let snapshot = snapshot()
        Task { @MainActor in self.onChange?(snapshot) }
    }

    private func send(_ message: [String: Any], timeout: TimeInterval) async -> [String: Any]? {
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        let kind = message[PairingMessage.kindKey] as? String ?? "?"
        guard session.activationState == .activated, session.isReachable else {
            Diagnostics.log("link: \(kind) not sent, watch not reachable")
            return nil
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any]?, Never>) in
            let gate = ResumeOnce<[String: Any]?> { continuation.resume(returning: $0) }
            session.sendMessage(message, replyHandler: { reply in
                Diagnostics.log("link: \(kind) answered, error=\(reply[PairingMessage.errorKey] as? String ?? "-")")
                gate.fire(reply)
            }, errorHandler: { error in
                Diagnostics.log("link: \(kind) failed, \(Diagnostics.describe(error))")
                gate.fire(nil)
            })
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { gate.fire(nil) }
        }
    }

    /// Asks the watch for a brand-new sign-in attempt. Needs the watch app on screen.
    func requestFreshAttempt(timeout: TimeInterval = 4) async -> LoginRequest? {
        let reply = await send([PairingMessage.kindKey: PairingMessage.freshAttempt], timeout: timeout)
        return PairingMessage.decode(LoginRequest.self, from: reply?[PairingMessage.payloadKey])
    }

    /// Hands the authorization result to the watch: directly if it is reachable,
    /// otherwise by leaving it where the watch app will find it when it opens.
    @MainActor
    func deliver(_ handoff: AuthHandoff) async -> Delivery {
        if let status = await sendDirectly(handoff) {
            return .answered(status)
        }
        queue(handoff)
        return .queued
    }

    /// Needs the watch app on screen. Returns nil if it could not be reached.
    func sendDirectly(_ handoff: AuthHandoff) async -> WatchStatus? {
        guard let data = PairingMessage.encode(handoff) else { return nil }
        let message: [String: Any] = [
            PairingMessage.kindKey: PairingMessage.authHandoff,
            PairingMessage.payloadKey: data,
        ]
        let reply = await send(message, timeout: 75)
        return PairingMessage.decode(WatchStatus.self, from: reply?[PairingMessage.payloadKey])
    }

    /// Two independent queues: the transfer queue delivers in the background, and
    /// the application context is read by the watch app as soon as it starts.
    /// The code is single-use and worthless without the key held by the watch.
    @MainActor
    private func queue(_ handoff: AuthHandoff) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = PairingMessage.encode(handoff)
        else { return }
        WCSession.default.transferUserInfo([
            PairingMessage.kindKey: PairingMessage.authHandoff,
            PairingMessage.payloadKey: data,
        ])
        do {
            try updateContext(key: PairingMessage.contextHandoff, data: data)
            Diagnostics.log("link: result queued for the watch")
        } catch {
            Diagnostics.log("link: result queued by transfer only, context failed: \(Diagnostics.describe(error))")
        }
    }

    /// Removes a delivered result from the application context.
    @MainActor
    func clearQueuedHandoff() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        try? updateContext(key: PairingMessage.contextHandoff, data: nil)
    }

    @MainActor
    func publish(settings: PairedSettings) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = PairingMessage.encode(settings),
              PairingMessage.decode(
                  PairedSettings.self, from: WCSession.default.applicationContext[PairingMessage.contextSettings]
              ) != settings
        else { return }
        try? updateContext(key: PairingMessage.contextSettings, data: data)
    }

    @MainActor
    private func updateContext(key: String, data: Data?) throws {
        let session = WCSession.default
        var context = session.applicationContext
        context[key] = data
        try session.updateApplicationContext(context)
    }

    func changeProviderKey(_ change: ProviderKeyChange) async -> ProviderKeyResult? {
        guard let payload = PairingMessage.encode(change) else { return .invalid }
        let reply = await send([PairingMessage.kindKey: PairingMessage.providerKeyChange, PairingMessage.payloadKey: payload], timeout: 45)
        return PairingMessage.decode(ProviderKeyResult.self, from: reply?[PairingMessage.payloadKey])
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard file.metadata?[PairingMessage.kindKey] as? String == PairingMessage.conversationArchive,
              let data = try? Data(contentsOf: file.fileURL),
              let history = PairingMessage.decode(HistoryTransfer.self, from: data)
        else { return }
        // WatchConnectivity removes the delivered file after this delegate returns.
        Task { @MainActor in self.onHistory?(history) }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Diagnostics.log("link: activation state=\(activationState.rawValue) error=\(Diagnostics.describe(error))")
        notify()
    }

    func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        Diagnostics.log("link: queued transfer finished, error=\(Diagnostics.describe(error))")
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // a different watch was paired or switched to
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        notify()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        notify()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        notify()
    }
}
