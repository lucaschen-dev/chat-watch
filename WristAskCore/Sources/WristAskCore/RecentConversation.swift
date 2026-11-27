import Foundation

public struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case complete
        case streaming
        case interrupted
    }

    public let id: UUID
    public let role: ChatTurn.Role
    public var text: String
    public var status: Status

    public init(id: UUID = UUID(), role: ChatTurn.Role, text: String, status: Status = .complete) {
        self.id = id
        self.role = role
        self.text = text
        self.status = status
    }
}

public struct RecentConversation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var provider: AIProvider
    public var modelSlug: String?
    public var updatedAt: Date
    public var messages: [ChatMessage]

    public init(id: UUID = UUID(), provider: AIProvider, modelSlug: String?, updatedAt: Date = .now, messages: [ChatMessage]) {
        self.id = id
        self.provider = provider
        self.modelSlug = modelSlug
        self.updatedAt = updatedAt
        self.messages = messages
    }

    public var title: String {
        let first = messages.first(where: { $0.role == .user })?.text ?? ""
        return String(first.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(96))
    }
}

public struct RecentHistory: Codable, Equatable, Sendable {
    public var activeID: UUID?
    public var conversations: [RecentConversation]

    public init(activeID: UUID? = nil, conversations: [RecentConversation] = []) {
        self.activeID = activeID
        self.conversations = conversations
    }

    public mutating func update(_ conversation: RecentConversation) {
        conversations.removeAll { $0.id == conversation.id }
        conversations.insert(conversation, at: 0)
        if conversations.count > 20 {
            conversations.removeLast(conversations.count - 20)
        }
    }

    public mutating func remove(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if activeID == id { activeID = nil }
    }
}

/// Uses each app's own protected container. The only device transfer is through WatchConnectivity.
public struct RecentHistoryStore: Sendable {
    private let url: URL

    public init(fileName: String) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(fileName)
    }

    public func load() -> RecentHistory? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RecentHistory.self, from: data)
    }

    public func save(_ history: RecentHistory) throws {
        try ProtectedConversationFile.write(JSONEncoder().encode(history), to: url)
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

public enum ProtectedConversationFile {
    public static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }
}
