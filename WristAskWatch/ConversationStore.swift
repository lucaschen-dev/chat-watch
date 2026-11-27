import Foundation
import WristAskCore

/// The previous app stored one conversation. Preserve it on the first successful
/// write of the multi-conversation archive.
struct ConversationStore {
    private let archive: RecentHistoryStore
    private let legacyURL: URL

    init(fileName: String = "conversation.json") {
        archive = RecentHistoryStore(fileName: "recent-" + fileName)
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        legacyURL = directory.appendingPathComponent(fileName)
    }

    func load() -> RecentHistory {
        if var history = archive.load() {
            for index in history.conversations.indices {
                history.conversations[index].messages = Self.recover(history.conversations[index].messages)
            }
            return history
        }
        guard let data = try? Data(contentsOf: legacyURL),
              let messages = try? JSONDecoder().decode([ChatMessage].self, from: data),
              !messages.isEmpty else { return RecentHistory() }

        let date = (try? legacyURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let conversation = RecentConversation(
            provider: .chatGPT, modelSlug: UserDefaults.standard.string(forKey: "selectedModel"),
            updatedAt: date ?? .now, messages: Self.recover(messages)
        )
        let history = RecentHistory(activeID: conversation.id, conversations: [conversation])
        save(history)
        return history
    }

    func save(_ history: RecentHistory) {
        do {
            try archive.save(history)
            if FileManager.default.fileExists(atPath: legacyURL.path) {
                try FileManager.default.removeItem(at: legacyURL)
            }
        } catch {
            Diagnostics.log("watch: unable to write local conversation archive")
        }
    }

    func clear() {
        try? archive.clear()
        try? FileManager.default.removeItem(at: legacyURL)
    }

    private static func recover(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.compactMap { message in
            guard message.role != .assistant || !message.text.isEmpty else { return nil }
            var recovered = message
            if recovered.status == .streaming { recovered.status = .interrupted }
            return recovered
        }
    }
}
