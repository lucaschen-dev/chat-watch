import Foundation
import Observation
import WatchKit
import WristAskCore

/// Everything the watch UI shows: whether an account is connected, the model
/// list, and the current conversation.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case loading
        case signedOut
        /// Redeeming the authorization the iPhone just handed over.
        case connecting
        case signedIn
    }

    private(set) var phase: Phase = .loading
    private(set) var accountEmail: String?
    /// An account this watch registered before and will reuse on the next sign-in.
    private(set) var rememberedEmail: String?
    private(set) var connectError: String?
    private(set) var canRetryConnect = false
    var showPlanNotice = false
    private(set) var messages: [ChatMessage] = []
    private(set) var isStreaming = false
    private(set) var chatError: UserFacingError?
    private(set) var selectedProvider: AIProvider = .chatGPT
    private(set) var isChatGPTConnected = false
    private(set) var signOutNote: String?
    private(set) var phoneLanguage: String?
    private(set) var phoneAppearance: PairedAppearance

    private var keyProviders: Set<AIProvider> = []
    private var modelLists: [AIProvider: [ChatModelInfo]] = [:]
    private var selectedSlugs: [AIProvider: String] = [:]
    private var loadingProviders: Set<AIProvider> = []
    private var modelErrors: [AIProvider: String] = [:]
    private var sharingProviders: Set<AIProvider>
    private var archive = RecentHistory()
    private var historySyncID: UUID?

    @ObservationIgnored private let auth: AuthService
    @ObservationIgnored private let api: ChatAPI
    @ObservationIgnored private let link = WatchLink()
    @ObservationIgnored private let store: ConversationStore
    @ObservationIgnored private let keychain = KeychainStorage(service: "app.wristask.provider-keys")
    @ObservationIgnored private let isDemo: Bool
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamingReplyID: UUID?
    @ObservationIgnored private var pendingHandoff: AuthHandoff?
    @ObservationIgnored private var lastStatus = WatchStatus(connected: false)
    @ObservationIgnored private var modelsLoadedAt: [AIProvider: Date] = [:]
    @ObservationIgnored private var keyChangesInProgress: Set<AIProvider> = []
    @ObservationIgnored private var started = false

    private enum Key {
        static let selectedModel = "selectedModel"
        static let cachedModels = "cachedModels"
        static let planNoticeShown = "planNoticeShown"
        static let chatSharingConsentVersion = "chatSharingConsentVersion"
        static let providerSharing = "providerSharing"
        static let selectedProvider = "selectedProvider"
        static let providerModels = "providerModels"
        static let phoneLanguage = "pairedPhoneLanguage"
        static let phoneAppearance = "pairedPhoneAppearance"
        static let historySyncID = "pairedHistorySyncID"
    }

    private static let chatSharingConsentVersion = 1

    private static let instructions = """
    You are answering on an Apple Watch. Reply in the language the user writes in. \
    Lead with the answer and keep it short: a few sentences unless the user asks for more. \
    Use plain text. Avoid tables, headings and long code blocks. \
    The watch keyboard has no Chinese input method, so a message in Latin letters may be \
    Mandarin written as pinyin without tone marks (for example "mingtian hui xiayu ma"). \
    When it reads as pinyin, understand it as Chinese and reply in Chinese; do not comment on the pinyin.
    """

    init() {
        let storedProviders = UserDefaults.standard.stringArray(forKey: Key.providerSharing) ?? []
        var providers = Set(storedProviders.compactMap(AIProvider.init(rawValue:)))
        if UserDefaults.standard.integer(forKey: Key.chatSharingConsentVersion) == Self.chatSharingConsentVersion {
            providers.insert(.chatGPT)
        }
        sharingProviders = providers
        phoneLanguage = UserDefaults.standard.string(forKey: Key.phoneLanguage)
        phoneAppearance = UserDefaults.standard.string(forKey: Key.phoneAppearance)
            .flatMap(PairedAppearance.init(rawValue:)) ?? .light
        #if DEBUG
        if DemoMode.isOn {
            let transport = DemoTransport()
            auth = AuthService(config: .production, storage: InMemoryStorage(), transport: transport)
            api = ChatAPI(config: .production, transport: transport, auth: auth)
            store = ConversationStore(fileName: "demo-conversation.json")
            isDemo = true
            return
        }
        #endif
        let config = ServiceConfig.current()
        let transport = URLSessionTransport()
        auth = AuthService(
            config: config,
            storage: KeychainStorage(service: "app.wristask.session"),
            transport: transport
        )
        api = ChatAPI(config: config, transport: transport, auth: auth)
        store = ConversationStore()
        isDemo = false
    }

    var connectedProviders: [AIProvider] {
        AIProvider.allCases.filter { $0 == .chatGPT ? isChatGPTConnected : keyProviders.contains($0) }
    }

    var recentConversations: [RecentConversation] { archive.conversations }
    var historySyncEnabled: Bool { historySyncID != nil }
    var allowsChatSharing: Bool { allowsChatSharing(for: selectedProvider) }
    var models: [ChatModelInfo] { models(for: selectedProvider) }
    var selectedModelSlug: String? { selectedModel?.slug }
    var isLoadingModels: Bool { loadingProviders.contains(selectedProvider) }
    var modelsError: String? { modelErrors[selectedProvider] }

    var selectedModel: ChatModelInfo? {
        models.first { $0.slug == selectedSlugs[selectedProvider] } ?? models.first
    }

    var selectedModelName: String {
        selectedModel?.displayName ?? (isLoadingModels ? AppLanguage.text("Loading…") : AppLanguage.text("Choose Model"))
    }

    func models(for provider: AIProvider) -> [ChatModelInfo] { modelLists[provider] ?? [] }

    func allowsChatSharing(for provider: AIProvider) -> Bool { sharingProviders.contains(provider) }

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true

        #if DEBUG
        if isDemo {
            try? await auth.installDemoSession(email: DemoMode.email)
            store.clear()
            showPlanNotice = !defaults.bool(forKey: Key.planNoticeShown)
        }
        #endif
        #if DEBUG
        // Scripted runs: `-resetAccount YES` starts from a clean, signed-out state.
        if !isDemo, defaults.bool(forKey: "resetAccount") {
            await auth.forgetAccount()
            store.clear()
        }
        #endif
        archive = store.load()
        if let data = defaults.data(forKey: Key.providerModels),
           let cached = try? JSONDecoder().decode([AIProvider: [ChatModelInfo]].self, from: data) {
            modelLists = cached
        } else if let data = defaults.data(forKey: Key.cachedModels),
                  let cached = try? JSONDecoder().decode([ChatModelInfo].self, from: data) {
            modelLists[.chatGPT] = cached
        }
        for provider in AIProvider.allCases {
            selectedSlugs[provider] = defaults.string(forKey: modelKey(provider))
            if !isDemo, provider.usesAPIKey, readKey(for: provider) != nil { keyProviders.insert(provider) }
        }
        if let provider = defaults.string(forKey: Key.selectedProvider).flatMap(AIProvider.init(rawValue:)) {
            selectedProvider = provider
        }
        if let active = archive.conversations.first(where: { $0.id == archive.activeID }) {
            selectedProvider = active.provider
            selectedSlugs[active.provider] = active.modelSlug ?? selectedSlugs[active.provider]
            messages = active.messages
        }
        if !isDemo {
            historySyncID = defaults.string(forKey: Key.historySyncID).flatMap(UUID.init(uuidString:))
            link.freshAttemptProvider = { [weak self] in await self?.makeLoginRequest() }
            link.handoffHandler = { [weak self] handoff in
                await self?.handle(handoff) ?? WatchStatus(connected: false)
            }
            link.queuedHandoffHandler = { [weak self] handoff in
                await self?.handleQueued(handoff)
            }
            link.settingsHandler = { [weak self] settings in self?.apply(settings) }
            link.providerKeyHandler = { [weak self] change in await self?.changeKey(change) ?? .unavailable }
            link.activate()
        }

        let snapshot = await auth.snapshot()
        rememberedEmail = snapshot.registration?.email
        if let credentials = snapshot.credentials {
            accountEmail = credentials.email
            isChatGPTConnected = true
            lastStatus = WatchStatus(connected: true, email: credentials.email)
            link.publish(status: lastStatus, loginRequest: nil)
        } else {
            await publishSignedOut()
        }
        updateAvailability()
        for provider in connectedProviders { await loadModels(for: provider) }
        #if DEBUG
        if let question = defaults.string(forKey: "autoAsk") { send(question) }
        #endif
    }

    func becameActive() async {
        guard started, phase != .loading, phase != .connecting else { return }
        if !isChatGPTConnected { await publishSignedOut() }
        for provider in connectedProviders {
            let stale = modelsLoadedAt[provider].map { Date().timeIntervalSince($0) > 1800 } ?? true
            if stale { await loadModels(for: provider) }
        }
        publishHistory()
    }

    private func updateAvailability() {
        let providers = connectedProviders
        if !providers.contains(selectedProvider), let first = providers.first {
            beginConversation()
            selectedProvider = first
        }
        phase = providers.isEmpty ? .signedOut : .signedIn
        link.publish(providers: providers)
    }

    // MARK: Connecting

    private func makeLoginRequest() async -> LoginRequest? {
        try? await auth.makeLoginAttempt()
    }

    /// While signed out, always keep a fresh attempt on offer to the iPhone.
    private func publishSignedOut(status: WatchStatus? = nil) async {
        if let status { lastStatus = status }
        if lastStatus.connected { lastStatus = WatchStatus(connected: false) }
        link.publish(status: lastStatus, loginRequest: await makeLoginRequest())
    }

    private func handle(_ handoff: AuthHandoff) async -> WatchStatus {
        let wasSignedIn = isChatGPTConnected
        if connectedProviders.isEmpty { phase = .connecting }
        connectError = nil
        canRetryConnect = false
        Diagnostics.log(
            "watch: redeeming attempt=\(Diagnostics.short(handoff.attemptID)), "
                + "client id supplied=\(handoff.clientID != nil), already signed in=\(wasSignedIn)"
        )

        do {
            let record = try await auth.complete(handoff)
            Diagnostics.log("watch: signed in")
            pendingHandoff = nil
            accountEmail = record.email
            rememberedEmail = record.email
            isChatGPTConnected = true
            updateAvailability()
            chatError = nil
            WKInterfaceDevice.current().play(.success)
            if !defaults.bool(forKey: Key.planNoticeShown) {
                showPlanNotice = true
            }
            lastStatus = WatchStatus(connected: true, email: record.email, attemptID: handoff.attemptID)
            link.publish(status: lastStatus, loginRequest: nil)
            Task { await self.loadModels(for: .chatGPT) }
            return lastStatus
        } catch {
            let described = UserFacingError.describe(error)
            Diagnostics.log("watch: sign-in failed, \(error)")
            if wasSignedIn {
                // A stale or duplicate handoff must not disturb a working session.
                return WatchStatus(
                    connected: true, email: accountEmail, attemptID: handoff.attemptID, errorMessage: described.message
                )
            }
            if case AuthError.network = error {
                pendingHandoff = handoff
                canRetryConnect = true
            }
            rememberedEmail = await auth.snapshot().registration?.email
            connectError = described.message
            updateAvailability()
            WKInterfaceDevice.current().play(.failure)
            let status = WatchStatus(connected: false, attemptID: handoff.attemptID, errorMessage: described.message)
            await publishSignedOut(status: status)
            return status
        }
    }

    /// A result that sat in a queue can arrive more than once, or long after it
    /// stopped mattering. Only act on it if its attempt is still open.
    private func handleQueued(_ handoff: AuthHandoff) async {
        guard await auth.hasPendingAttempt(handoff.attemptID) else {
            Diagnostics.log("watch: queued result ignored, attempt=\(Diagnostics.short(handoff.attemptID)) is not open")
            return
        }
        _ = await handle(handoff)
    }

    func retryConnect() async {
        guard let handoff = pendingHandoff else { return }
        _ = await handle(handoff)
    }

    func acknowledgePlanNotice() {
        defaults.set(true, forKey: Key.planNoticeShown)
        showPlanNotice = false
    }

    // MARK: Providers and models

    private func modelKey(_ provider: AIProvider) -> String {
        provider == .chatGPT ? Key.selectedModel : Key.selectedModel + "." + provider.rawValue
    }

    private func readKey(for provider: AIProvider) -> String? {
        guard let data = try? keychain.read(provider.rawValue) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func changeKey(_ change: ProviderKeyChange) async -> ProviderKeyResult {
        let provider = change.provider
        guard provider.usesAPIKey, keyChangesInProgress.insert(provider).inserted else { return .unavailable }
        defer { keyChangesInProgress.remove(provider) }

        if let key = change.key {
            guard !key.isEmpty, key.utf8.count <= 4096,
                  !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return .invalid }
            do {
                let fetched = try await ProviderChatAPI(provider: provider, apiKey: key).listModels()
                guard !fetched.isEmpty else { return .unavailable }
                try keychain.write(Data(key.utf8), for: provider.rawValue)
                keyProviders.insert(provider)
                setModels(fetched, for: provider)
                updateAvailability()
                return .saved
            } catch let ChatAPIError.server(status, body, _) {
                return status == 401 || status == 403 || body.code == "provider_key_rejected" ? .invalid : .unavailable
            } catch is KeychainError {
                return .keychain
            } catch {
                return .unavailable
            }
        }

        do {
            try keychain.delete(provider.rawValue)
            keyProviders.remove(provider)
            modelLists[provider] = nil
            modelsLoadedAt[provider] = nil
            if selectedProvider == provider { closeActiveConversation() }
            sharingProviders.remove(provider)
            saveSharing()
            saveModelLists()
            updateAvailability()
            return .removed
        } catch {
            return .keychain
        }
    }

    func loadModels() async {
        for provider in connectedProviders { await loadModels(for: provider) }
    }

    private func loadModels(for provider: AIProvider) async {
        guard connectedProviders.contains(provider), loadingProviders.insert(provider).inserted else { return }
        defer { loadingProviders.remove(provider) }
        do {
            let fetched: [ChatModelInfo]
            if provider == .chatGPT {
                fetched = try await api.listModels()
            } else if let key = readKey(for: provider) {
                fetched = try await ProviderChatAPI(provider: provider, apiKey: key).listModels()
                guard readKey(for: provider) == key else { return }
            } else {
                return
            }
            guard connectedProviders.contains(provider) else { return }
            setModels(fetched, for: provider)
        } catch {
            modelErrors[provider] = UserFacingError.describe(error).message
            if provider == .chatGPT { await sessionEndedIfNeeded(error) }
        }
    }

    private func setModels(_ fetched: [ChatModelInfo], for provider: AIProvider) {
        modelLists[provider] = fetched
        modelErrors[provider] = nil
        modelsLoadedAt[provider] = .now
        saveModelLists()
    }

    private func saveModelLists() {
        if let data = try? JSONEncoder().encode(modelLists) {
            defaults.set(data, forKey: Key.providerModels)
        }
    }

    func select(_ model: ChatModelInfo) {
        select(model, provider: selectedProvider)
    }

    func select(_ model: ChatModelInfo, provider: AIProvider) {
        guard connectedProviders.contains(provider) else { return }
        if selectedProvider != provider {
            closeActiveConversation()
            selectedProvider = provider
            defaults.set(provider.rawValue, forKey: Key.selectedProvider)
        }
        selectedSlugs[provider] = model.slug
        defaults.set(model.slug, forKey: modelKey(provider))
        if !isStreaming { saveActiveConversation() }
    }

    // MARK: Chat

    func allowChatSharing() {
        guard connectedProviders.contains(selectedProvider) else { return }
        sharingProviders.insert(selectedProvider)
        saveSharing()
    }

    func withdrawChatSharing() {
        sharingProviders.remove(selectedProvider)
        saveSharing()
        stop()
    }

    private func saveSharing() {
        defaults.set(sharingProviders.map(\.rawValue), forKey: Key.providerSharing)
        if sharingProviders.contains(.chatGPT) {
            defaults.set(Self.chatSharingConsentVersion, forKey: Key.chatSharingConsentVersion)
        } else {
            defaults.removeObject(forKey: Key.chatSharingConsentVersion)
        }
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase == .signedIn, allowsChatSharing, !isStreaming else { return }
        // A reply that never finished is dropped before the next question.
        if let last = messages.last, last.role == .assistant, last.status != .complete, last.text.isEmpty {
            messages.removeLast()
        }
        messages.append(ChatMessage(role: .user, text: text))
        WKInterfaceDevice.current().play(.click)
        generate()
    }

    /// Asks again for the last question, replacing a failed or partial answer.
    func retry() {
        guard phase == .signedIn, allowsChatSharing, !isStreaming else { return }
        if let last = messages.last, last.role == .assistant {
            messages.removeLast()
        }
        guard messages.last?.role == .user else { return }
        generate()
    }

    func stop() {
        streamTask?.cancel()
    }

    func newConversation() {
        closeActiveConversation()
    }

    private func beginConversation() {
        archive.activeID = nil
        messages = []
        chatError = nil
    }

    private func closeActiveConversation() {
        streamTask?.cancel()
        streamTask = nil
        streamingReplyID = nil
        isStreaming = false
        if let index = messages.indices.last, messages[index].status == .streaming {
            if messages[index].text.isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].status = .interrupted
            }
        }
        saveActiveConversation()
        beginConversation()
        store.save(archive)
    }

    func openConversation(_ selected: RecentConversation) {
        guard let conversation = archive.conversations.first(where: { $0.id == selected.id }),
              connectedProviders.contains(conversation.provider), archive.activeID != conversation.id
        else { return }
        closeActiveConversation()
        selectedProvider = conversation.provider
        defaults.set(conversation.provider.rawValue, forKey: Key.selectedProvider)
        if let slug = conversation.modelSlug {
            selectedSlugs[conversation.provider] = slug
            defaults.set(slug, forKey: modelKey(conversation.provider))
        }
        archive.activeID = conversation.id
        messages = conversation.messages
        store.save(archive)
    }

    func deleteConversation(_ conversation: RecentConversation) {
        deleteConversation(id: conversation.id)
        publishHistory()
    }

    private func deleteConversation(id: UUID) {
        guard archive.conversations.contains(where: { $0.id == id }) else { return }
        if archive.activeID == id {
            streamTask?.cancel()
            streamTask = nil
            streamingReplyID = nil
            isStreaming = false
            beginConversation()
        }
        archive.remove(id)
        store.save(archive)
    }

    private func saveActiveConversation(publish: Bool = true) {
        guard messages.contains(where: { $0.role == .user }) else { return }
        let id = archive.activeID ?? UUID()
        archive.activeID = id
        archive.update(RecentConversation(
            id: id, provider: selectedProvider, modelSlug: selectedModelSlug,
            messages: messages.filter { !$0.text.isEmpty }
        ))
        store.save(archive)
        if publish { publishHistory() }
    }

    private func apply(_ settings: PairedSettings) {
        if let appearance = settings.appearance, phoneAppearance != appearance {
            phoneAppearance = appearance
            defaults.set(appearance.rawValue, forKey: Key.phoneAppearance)
        }
        if AppLanguage.supported.contains(settings.language), phoneLanguage != settings.language {
            phoneLanguage = settings.language
            defaults.set(settings.language, forKey: Key.phoneLanguage)
        }
        let previous = historySyncID
        historySyncID = settings.historySyncID
        defaults.set(historySyncID?.uuidString, forKey: Key.historySyncID)
        let count = archive.conversations.count
        for id in settings.deletedConversationIDs { deleteConversation(id: id) }
        if previous != historySyncID || count != archive.conversations.count {
            publishHistory()
        }
    }

    private func publishHistory() {
        guard !isDemo else { return }
        guard let syncID = historySyncID else {
            link.publish(history: nil)
            return
        }
        let conversations = archive.conversations.map { conversation in
            var copy = conversation
            copy.messages = copy.messages.map { message in
                var message = message
                if message.status == .streaming { message.status = .interrupted }
                return message
            }
            return copy
        }
        link.publish(history: HistoryTransfer(syncID: syncID, conversations: conversations))
    }

    private func generate() {
        chatError = nil
        isStreaming = true
        let history = messages
            .filter { !$0.text.isEmpty }
            .suffix(24)
            .map { ChatTurn(role: $0.role, text: $0.text) }
        let reply = ChatMessage(role: .assistant, text: "", status: .streaming)
        let provider = selectedProvider
        let requestedModel = selectedModel
        messages.append(reply)
        streamingReplyID = reply.id
        saveActiveConversation(publish: false)

        streamTask = Task { [weak self] in
            guard let self else { return }
            var failure: Error?
            do {
                if requestedModel == nil { await self.loadModels(for: provider) }
                try Task.checkCancellation()
                guard self.allowsChatSharing(for: provider) else { throw CancellationError() }
                guard let model = requestedModel ?? self.selectedModel else {
                    throw ChatAPIError.server(status: nil, body: ServerErrorBody(code: "provider_model_unavailable"), requestID: nil)
                }
                let stream: AsyncThrowingStream<String, Error>
                if provider == .chatGPT {
                    stream = self.api.streamReply(model: model.slug, turns: Array(history), instructions: Self.instructions)
                } else if let key = self.readKey(for: provider) {
                    stream = ProviderChatAPI(provider: provider, apiKey: key)
                        .streamReply(model: model.slug, turns: Array(history), instructions: Self.instructions)
                } else {
                    throw ChatAPIError.server(status: 401, body: ServerErrorBody(code: "provider_key_rejected"), requestID: nil)
                }
                for try await delta in stream {
                    try Task.checkCancellation()
                    self.append(delta, to: reply.id)
                }
            } catch {
                failure = error
            }
            await self.finish(reply.id, failure: failure)
        }
    }

    private func append(_ delta: String, to id: UUID) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[index].text += delta
    }

    private func finish(_ id: UUID, failure: Error?) async {
        guard streamingReplyID == id else { return }
        streamingReplyID = nil
        isStreaming = false
        streamTask = nil
        // The outcome only: never the question or the answer.
        let length = messages.last(where: { $0.id == id })?.text.count ?? 0
        if failure != nil {
            Diagnostics.log("watch: reply stopped after \(length) characters")
        } else {
            Diagnostics.log("watch: reply complete, \(length) characters")
        }
        if let index = messages.lastIndex(where: { $0.id == id }) {
            if let failure {
                let stoppedByUser = failure is CancellationError
                if messages[index].text.isEmpty {
                    messages.remove(at: index)
                } else {
                    messages[index].status = stoppedByUser ? .complete : .interrupted
                }
                if !stoppedByUser {
                    chatError = UserFacingError.describe(failure)
                    WKInterfaceDevice.current().play(.failure)
                }
            } else {
                messages[index].status = .complete
                WKInterfaceDevice.current().play(.success)
            }
        }
        saveActiveConversation()
        if let failure {
            await sessionEndedIfNeeded(failure)
        }
    }

    /// When a renewal proves the session is gone, go back to the connect screen.
    private func sessionEndedIfNeeded(_ error: Error) async {
        guard let authError = error as? AuthError,
              authError == .reconnectRequired || authError == .notSignedIn
        else { return }
        await showSignedOut(message: UserFacingError.describe(authError).message)
    }

    private func showSignedOut(message: String?) async {
        if selectedProvider == .chatGPT { closeActiveConversation() }
        accountEmail = nil
        isChatGPTConnected = false
        rememberedEmail = await auth.snapshot().registration?.email
        connectError = message
        canRetryConnect = false
        updateAvailability()
        await publishSignedOut(status: WatchStatus(connected: false, errorMessage: message))
    }

    // MARK: Account

    func reconnect() async {
        await auth.markSessionRevoked()
        chatError = nil
        await showSignedOut(message: nil)
    }

    func signOut() async {
        sharingProviders.remove(.chatGPT)
        saveSharing()
        let confirmed = await auth.signOut()
        signOutNote = confirmed ? nil : AppLanguage.text(
            "Signed out on Apple Watch. To confirm access was revoked, disconnect Chat Watch in ChatGPT Settings."
        )
        clearChatGPTData()
        await showSignedOut(message: nil)
    }

    func forgetAccount() async {
        sharingProviders.remove(.chatGPT)
        saveSharing()
        _ = await auth.signOut()
        await auth.forgetAccount()
        signOutNote = nil
        clearChatGPTData()
        await showSignedOut(message: nil)
    }

    private func clearChatGPTData() {
        for conversation in archive.conversations where conversation.provider == .chatGPT {
            deleteConversation(id: conversation.id)
        }
        modelLists[.chatGPT] = nil
        modelsLoadedAt[.chatGPT] = nil
        defaults.removeObject(forKey: Key.cachedModels)
        saveModelLists()
        publishHistory()
    }
}
