import SwiftUI
import WristAskCore

private let switchTrackTint = Color(white: 0.43)

struct ContentView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    masthead
                    services
                    options
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .foregroundStyle(Theme.ink)
            .background(Theme.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Theme.ink)
    }

    private var masthead: some View {
        HStack(alignment: .center, spacing: 16) {
            Text("Chat Watch")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Image(systemName: "applewatch")
                .font(.system(size: 39, weight: .ultraLight))
                .foregroundStyle(Theme.ink)
                .accessibilityHidden(true)
        }
    }

    private var services: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Services")
                .font(.title2.weight(.light))
                .accessibilityAddTraits(.isHeader)

            ChatGPTConnection(model: model)
                .padding(15)
                .background {
                    RoundedRectangle(cornerRadius: 17).strokeBorder(Theme.rule)
                }

            VStack(spacing: 0) {
                ForEach(AIProvider.allCases.filter { $0.usesAPIKey }, id: \.self) { provider in
                    NavigationLink {
                        APIKeyView(model: model, provider: provider)
                    } label: {
                        PhoneRow(
                            title: Text(provider.displayName),
                            detail: model.hasAPIKey(for: provider) ? Text("Key saved") : Text("API key"),
                            symbol: "key.horizontal"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("provider-\(provider.rawValue)")

                    Divider().overlay(Theme.rule)
                }
            }
        }
    }

    private var options: some View {
        VStack(spacing: 0) {
            NavigationLink {
                PhoneHistoryView(model: model)
            } label: {
                PhoneRow(title: Text("Recent chats"), symbol: "clock.arrow.circlepath")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("recentChats")

            Divider().overlay(Theme.rule)

            NavigationLink {
                PrivacyPolicyView()
            } label: {
                PhoneRow(title: Text("Privacy policy"), symbol: "lock")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("privacyPolicy")
        }
    }
}

private struct PhoneRow: View {
    let title: Text
    var detail: Text?
    let symbol: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .light))
                .frame(width: 22)
                .accessibilityHidden(true)
            title.font(.body)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            detail?
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Theme.ink)
        .padding(.vertical, 10)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

private struct ChatGPTConnection: View {
    let model: PhoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("ChatGPT")
                    .font(.headline)
                Spacer(minLength: 12)
                if model.isConnected {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                        Text("Watch connected")
                            .accessibilityIdentifier("connectedTitle")
                    }
                    .font(.footnote)
                } else {
                    Text("Your ChatGPT plan")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
            }

            if model.isConnected {
                if let email = model.connectedEmail {
                    Text(email)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Chat Watch uses the account ID and email provided by OpenAI to connect your watch.")
                    watchStatus
                        .accessibilityIdentifier("watchReadyStatus")
                }
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            }

            switch model.step {
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            case .waitingForWatch:
                Text("Open Chat Watch on your watch to finish connecting.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }

            Button {
                Task { await model.connect() }
            } label: {
                HStack(spacing: 8) {
                    if model.isBusy {
                        ProgressView().tint(Theme.paper)
                    }
                    connectTitle
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(model.isConnected && !model.isBusy ? Theme.ink : Theme.paper)
                .background {
                    if model.isConnected && !model.isBusy {
                        RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.rule)
                    } else {
                        RoundedRectangle(cornerRadius: 11).fill(Theme.ink)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .accessibilityIdentifier(model.isConnected ? "reconnect" : "continueWithChatGPT")
            .accessibilityHint(Text("Opens the OpenAI sign-in page."))
        }
        .foregroundStyle(Theme.ink)
    }

    @ViewBuilder
    private var watchStatus: some View {
        if !model.watch.isSupported {
            Text("This device can’t connect to Apple Watch.")
        } else if model.isWatchReady {
            Text("Your watch is ready.")
        } else if !model.watch.isPaired {
            Text("Pair an Apple Watch to continue.")
        } else if !model.watch.isWatchAppInstalled {
            Text("Install Chat Watch on your watch.")
        } else {
            Text("Open Chat Watch on your watch once to begin.")
        }
    }

    @ViewBuilder
    private var connectTitle: some View {
        switch model.step {
        case .preparing: Text("Contacting your watch…")
        case .authorizing: Text("Waiting for sign-in…")
        case .handingOff: Text("Connecting your watch…")
        case .idle, .waitingForWatch, .failed:
            if model.isConnected {
                Text("Reconnect")
            } else {
                Text("Continue with ChatGPT")
            }
        }
    }
}

private struct APIKeyView: View {
    let model: PhoneModel
    let provider: AIProvider

    @State private var key = ""
    @State private var confirmsMinimumAge = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var showRemoveConfirmation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("API key")
                    .font(.largeTitle.weight(.light))
                    .accessibilityAddTraits(.isHeader)

                Text("Open Chat Watch on your Apple Watch before saving or removing a key. Your watch stores the key in Keychain. The provider bills API usage to your account.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)

                if provider == .openAI {
                    Text("Manage API usage and keys on the OpenAI API platform.")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }

                if requiresMinimumAge {
                    Toggle("I confirm I’m 18 or older.", isOn: $confirmsMinimumAge)
                        .font(.footnote)
                        .tint(switchTrackTint)
                        .disabled(isWorking)
                        .accessibilityIdentifier("apiAgeConfirmation")
                }

                if model.hasAPIKey(for: provider) {
                    Label("Key saved on Apple Watch", systemImage: "checkmark")
                        .font(.subheadline)
                }

                SecureField("Paste API key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .padding(12)
                    .frame(minHeight: 46)
                    .background {
                        RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.rule)
                    }
                    .onSubmit(save)
                    .disabled(isWorking)
                    .accessibilityIdentifier("apiKeyField")

                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .accessibilityIdentifier("apiKeyError")
                }

                Button(action: save) {
                    HStack(spacing: 8) {
                        if isWorking {
                            ProgressView().tint(Theme.paper)
                        }
                        Text("Save key")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.paper)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(canSave || isWorking ? Theme.ink : Theme.muted, in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityIdentifier("saveAPIKey")

                if model.hasAPIKey(for: provider) {
                    Button("Remove key", role: .destructive) { showRemoveConfirmation = true }
                        .font(.subheadline)
                        .buttonStyle(.plain)
                        .disabled(isWorking)
                        .accessibilityIdentifier("removeAPIKey")
                }

                if let url = provider.apiKeyURL {
                    Link(destination: url) {
                        Label("API key settings", systemImage: "arrow.up.right")
                            .font(.footnote.weight(.medium))
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle(provider.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onDisappear {
            key = ""
            confirmsMinimumAge = false
        }
        .confirmationDialog("Remove this key from your watch?", isPresented: $showRemoveConfirmation) {
            Button("Remove key", role: .destructive, action: remove)
        }
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var requiresMinimumAge: Bool { provider == .gemini || provider == .grok }
    private var canSave: Bool { !isWorking && !trimmedKey.isEmpty && (!requiresMinimumAge || confirmsMinimumAge) }

    private func save() {
        guard canSave else { return }
        let enteredKey = trimmedKey
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await model.saveAPIKey(enteredKey, for: provider)
                key = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func remove() {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await model.removeAPIKey(for: provider)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct PhoneHistoryView: View {
    let model: PhoneModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Toggle(isOn: Binding(
                    get: { model.isHistorySyncEnabled },
                    set: { model.setHistorySyncEnabled($0) }
                )) {
                    Text("Sync recent chats")
                        .font(.headline)
                }
                .tint(switchTrackTint)
                .accessibilityIdentifier("syncRecentChats")

                Text("Copies recent chats from your Apple Watch to this iPhone using the paired connection. Turn off sync to clear this iPhone’s copies.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)

                if model.isHistorySyncEnabled {
                    if model.recentConversations.isEmpty {
                        Label("No recent chats yet", systemImage: "bubble.left")
                            .font(.subheadline)
                            .padding(.top, 12)
                    } else {
                        conversations
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle("Recent chats")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var conversations: some View {
        VStack(spacing: 0) {
            ForEach(model.recentConversations) { conversation in
                NavigationLink {
                    PhoneConversationView(model: model, conversationID: conversation.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        PhoneRow(
                            title: Text(conversation.title),
                            symbol: "bubble.left"
                        )
                        HStack {
                            Text(conversation.provider.displayName)
                            Spacer()
                            Text(conversation.updatedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .padding(.leading, 35)
                        .padding(.bottom, 11)
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                Divider().overlay(Theme.rule)
            }
        }
    }
}

private struct PhoneConversationView: View {
    let model: PhoneModel
    let conversationID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var showDeleteConfirmation = false

    private var conversation: RecentConversation? {
        model.recentConversations.first { $0.id == conversationID }
    }

    var body: some View {
        ScrollView {
            if let conversation {
                VStack(alignment: .leading, spacing: 20) {
                    Text(conversation.title)
                        .font(.largeTitle.weight(.light))
                        .accessibilityAddTraits(.isHeader)

                    ForEach(conversation.messages) { message in
                        VStack(alignment: .leading, spacing: 7) {
                            if message.role == .user {
                                Text("You")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.muted)
                                Text(message.text)
                            } else {
                                Text(conversation.provider.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.muted)
                                Text(MarkdownLite.render(message.text))
                            }
                        }
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Divider().overlay(Theme.rule)
                    }
                }
                .padding(24)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle("Conversation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if conversation != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Delete chat", systemImage: "trash") { showDeleteConfirmation = true }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .confirmationDialog("Delete this chat from your watch and iPhone?", isPresented: $showDeleteConfirmation) {
            Button("Delete chat", role: .destructive) {
                if let conversation { model.deleteConversation(conversation) }
                dismiss()
            }
        }
        .onChange(of: conversation == nil) { _, removed in
            if removed { dismiss() }
        }
    }
}
