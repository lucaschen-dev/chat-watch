import Foundation
import WatchConnectivity
import WristAskCore

/// The watch's side of the link to the iPhone. It publishes what the iPhone needs
/// to start a sign-in, and receives the one-time authorization result back.
final class WatchLink: NSObject, WCSessionDelegate {
    /// Asked when the iPhone wants a brand-new sign-in attempt.
    var freshAttemptProvider: (@MainActor () async -> LoginRequest?)?
    /// Called with the authorization result; returns the status to report back.
    var handoffHandler: (@MainActor (AuthHandoff) async -> WatchStatus)?
    /// Called with a result that waited in a queue because the watch app was not
    /// reachable when the iPhone finished. It may be old, so the receiver checks it.
    var queuedHandoffHandler: (@MainActor (AuthHandoff) async -> Void)?

    var settingsHandler: (@MainActor (PairedSettings) -> Void)?
    var providerKeyHandler: (@MainActor (ProviderKeyChange) async -> ProviderKeyResult)?

    private let lock = NSLock()
    private var latestContext: [String: Any] = [:]

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Keeps the iPhone informed. Application context survives either app being
    /// closed, so the iPhone sees the latest state whenever it next runs.
    func publish(status: WatchStatus, loginRequest: LoginRequest?) {
        var context: [String: Any] = [:]
        if let data = PairingMessage.encode(status) {
            context[PairingMessage.contextStatus] = data
        }
        if let loginRequest, let data = PairingMessage.encode(loginRequest) {
            context[PairingMessage.contextLoginRequest] = data
        }
        lock.lock()
        context[PairingMessage.contextConnectedProviders] = latestContext[PairingMessage.contextConnectedProviders]
        latestContext = context
        lock.unlock()
        push()
    }

    func publish(providers: [AIProvider]) {
        lock.lock()
        latestContext[PairingMessage.contextConnectedProviders] = PairingMessage.encode(providers)
        lock.unlock()
        push()
    }

    /// Each archive is a complete snapshot. Drop a still-queued older snapshot
    /// so a long offline session does not accumulate copies of the conversation.
    func publish(history: HistoryTransfer?) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        for transfer in session.outstandingFileTransfers
        where transfer.file.metadata?[PairingMessage.kindKey] as? String == PairingMessage.conversationArchive {
            transfer.cancel()
            try? FileManager.default.removeItem(at: transfer.file.fileURL)
        }
        guard let history, session.isCompanionAppInstalled, let data = PairingMessage.encode(history) else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recent-chats-" + UUID().uuidString + ".json")
        do {
            try ProtectedConversationFile.write(data, to: url)
            session.transferFile(url, metadata: [PairingMessage.kindKey: PairingMessage.conversationArchive])
        } catch {
            try? FileManager.default.removeItem(at: url)
            Diagnostics.log("link: could not queue recent chats")
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard fileTransfer.file.metadata?[PairingMessage.kindKey] as? String == PairingMessage.conversationArchive else { return }
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    }

    private func push() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        lock.lock()
        let context = latestContext
        lock.unlock()
        guard !context.isEmpty else { return }
        do {
            try session.updateApplicationContext(context)
            Diagnostics.log(
                "link: published status and request=\(context[PairingMessage.contextLoginRequest] != nil), "
                    + "companion installed=\(session.isCompanionAppInstalled) reachable=\(session.isReachable)"
            )
        } catch {
            Diagnostics.log("link: publish failed, \(Diagnostics.describe(error))")
        }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Diagnostics.log("link: activation state=\(activationState.rawValue) error=\(Diagnostics.describe(error))")
        push()
        processQueued(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Diagnostics.log("link: context from iPhone, keys \(applicationContext.keys.sorted())")
        processQueued(applicationContext)
    }

    private func processQueued(_ payload: [String: Any]) {
        if let settings = PairingMessage.decode(PairedSettings.self, from: payload[PairingMessage.contextSettings]) {
            Task { @MainActor in self.settingsHandler?(settings) }
        }
        guard let handoff = PairingMessage.decode(AuthHandoff.self, from: payload[PairingMessage.contextHandoff]) else { return }
        Diagnostics.log("link: queued result in context, attempt=\(Diagnostics.short(handoff.attemptID))")
        Task { @MainActor in
            await self.queuedHandoffHandler?(handoff)
        }
    }

    // Publishing fails while the iPhone app is missing or was only just installed,
    // so offer the current state again whenever the link changes.
    func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        push()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        push()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Diagnostics.log("link: message from iPhone, kind=\(message[PairingMessage.kindKey] as? String ?? "?")")
        switch message[PairingMessage.kindKey] as? String {
        case PairingMessage.freshAttempt:
            Task { @MainActor in
                if let request = await self.freshAttemptProvider?(), let data = PairingMessage.encode(request) {
                    replyHandler([PairingMessage.payloadKey: data])
                } else {
                    replyHandler([PairingMessage.errorKey: "unavailable"])
                }
            }
        case PairingMessage.authHandoff:
            guard let handoff = PairingMessage.decode(AuthHandoff.self, from: message[PairingMessage.payloadKey]) else {
                replyHandler([PairingMessage.errorKey: "malformed"])
                return
            }
            Task { @MainActor in
                if let status = await self.handoffHandler?(handoff), let data = PairingMessage.encode(status) {
                    replyHandler([PairingMessage.payloadKey: data])
                } else {
                    replyHandler([PairingMessage.errorKey: "unavailable"])
                }
            }
        case PairingMessage.providerKeyChange:
            guard let change = PairingMessage.decode(ProviderKeyChange.self, from: message[PairingMessage.payloadKey]) else {
                replyHandler([PairingMessage.errorKey: "malformed"])
                return
            }
            Task { @MainActor in
                let result = await self.providerKeyHandler?(change) ?? .unavailable
                replyHandler([PairingMessage.payloadKey: PairingMessage.encode(result) ?? Data()])
            }
        default:
            replyHandler([PairingMessage.errorKey: "unknown"])
        }
    }

    /// The guaranteed-delivery queue, the other way a waiting result can arrive.
    /// The outcome goes back to the iPhone through the published status.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard userInfo[PairingMessage.kindKey] as? String == PairingMessage.authHandoff,
              let handoff = PairingMessage.decode(AuthHandoff.self, from: userInfo[PairingMessage.payloadKey])
        else { return }
        Diagnostics.log("link: queued result by transfer, attempt=\(Diagnostics.short(handoff.attemptID))")
        Task { @MainActor in
            await self.queuedHandoffHandler?(handoff)
        }
    }
}
