import Foundation

public enum PairedAppearance: String, Codable, Sendable {
    case light
    case dark
}

/// The iPhone publishes non-secret settings. A new identifier on each opt-in
/// prevents a previously queued conversation file from restoring old data.
public struct PairedSettings: Codable, Equatable, Sendable {
    public var language: String
    public var appearance: PairedAppearance?
    public var historySyncID: UUID?
    public var deletedConversationIDs: [UUID]

    public init(
        language: String, historySyncID: UUID?, deletedConversationIDs: [UUID] = [], appearance: PairedAppearance? = nil
    ) {
        self.language = language
        self.appearance = appearance
        self.historySyncID = historySyncID
        self.deletedConversationIDs = deletedConversationIDs
    }
}

public struct HistoryTransfer: Codable, Sendable {
    public let syncID: UUID
    public let revision: Date
    public let conversations: [RecentConversation]

    public init(syncID: UUID, revision: Date = .now, conversations: [RecentConversation]) {
        self.syncID = syncID
        self.revision = revision
        self.conversations = conversations
    }
}

public struct ProviderKeyChange: Codable, Sendable {
    public let provider: AIProvider
    /// A nil key removes the existing credential. This payload is only sent live.
    public let key: String?

    public init(provider: AIProvider, key: String?) {
        self.provider = provider
        self.key = key
    }
}

public enum ProviderKeyResult: String, Codable, Sendable {
    case saved
    case removed
    case invalid
    case unavailable
    case keychain
}

extension PairingMessage {
    public static let providerKeyChange = "providerKeyChange"
    public static let contextConnectedProviders = "connectedProviders"
    public static let contextSettings = "settings"
    public static let conversationArchive = "recentConversationArchive"
}
