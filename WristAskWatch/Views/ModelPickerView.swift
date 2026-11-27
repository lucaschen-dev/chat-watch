import SwiftUI
import WristAskCore

struct WatchChatActionsView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @AppStorage(InputPreference.usePinyinKeyboard) private var usePinyinKeyboard = false
    let openPinyin: () -> Void
    let startChat: () -> Void
    let onResume: () -> Void

    var body: some View {
        List {
            Section {
                if !model.messages.isEmpty {
                    Button(action: startChat) {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isStreaming)
                    .accessibilityIdentifier("newConversation")
                }
                recentChats
                if AIProvider.allCases.count > model.connectedProviders.count {
                    Label("Manage connections on iPhone", systemImage: "iphone")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                }
            }
            .listRowBackground(palette.wash)

            Section {
                Toggle("Pinyin Keyboard", isOn: $usePinyinKeyboard)
                    .font(.footnote)
                    .tint(palette.ink)
                    .accessibilityIdentifier("pinyinKeyboardToggle")
                if usePinyinKeyboard, model.allowsChatSharing, !model.isStreaming {
                    Button(action: openPinyin) {
                        Label("Pinyin Input", systemImage: "keyboard")
                            .font(.footnote)
                    }
                    .accessibilityIdentifier("type")
                }
            }
            .listRowBackground(palette.wash)

            Section {
                NavigationLink {
                    ChatSharingView()
                } label: {
                    Label("Chat Privacy", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("chatSharingSettings")

                NavigationLink {
                    PrivacyPolicyView()
                        .watchPaper()
                } label: {
                    Label("Privacy Policy", systemImage: "doc.text")
                }
                .accessibilityIdentifier("privacyPolicy")
            }
            .font(.footnote)
            .listRowBackground(palette.wash)

            if model.isChatGPTConnected {
                Section {
                    if let email = model.accountEmail {
                        Label {
                            Text(email)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        } icon: {
                            Image(systemName: "person.crop.circle")
                                .foregroundStyle(palette.muted)
                        }
                    }
                    Button(role: .destructive) {
                        confirmSignOut = true
                    } label: {
                        Label("Sign Out of ChatGPT", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .accessibilityIdentifier("signOut")
                } header: {
                    Text("ChatGPT Account")
                }
                .font(.footnote)
                .listRowBackground(palette.wash)
            }
        }
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .watchPaper()
        .confirmationDialog("Sign out of ChatGPT?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out of ChatGPT", role: .destructive) {
                onResume()
                Task { await model.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes ChatGPT chats and sign-in from Chat Watch. Reconnect on your iPhone.")
        }
    }

    private var recentChats: some View {
        NavigationLink {
            RecentConversationsView(onOpen: onResume)
        } label: {
            Label("Recent Chats", systemImage: "clock")
        }
        .accessibilityIdentifier("recentChatsSettings")
    }
}

struct ModelOptionsView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    let onSelected: () -> Void
    let openPinyin: () -> Void
    let startChat: () -> Void
    let onResume: () -> Void

    var body: some View {
        List {
            ForEach(model.connectedProviders, id: \.self) { provider in
                modelSection(provider)
            }
        }
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .watchPaper()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    WatchChatActionsView(
                        openPinyin: openPinyin, startChat: startChat, onResume: onResume
                    )
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel(Text("Chat"))
                .accessibilityIdentifier("chatActions")
            }
        }
        .task {
            if model.models.isEmpty { await model.loadModels() }
        }
    }

    private func modelSection(_ provider: AIProvider) -> some View {
        Section {
            let options = model.models(for: provider)
            if options.isEmpty, provider == model.selectedProvider {
                modelStatus
            }
            ForEach(options) { item in
                let selected = provider == model.selectedProvider && item.slug == model.selectedModelSlug
                Button {
                    model.select(item, provider: provider)
                    onSelected()
                } label: {
                    HStack(spacing: 5) {
                        Text(item.displayName)
                            .font(.body)
                            .lineLimit(2)
                        Spacer(minLength: 1)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .medium))
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: item.displayName))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .listRowBackground(selected ? palette.wash : palette.paper)
            }
        } header: {
            Text(provider == .openAI ? "OpenAI API" : provider.displayName)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.muted)
        }
    }

    @ViewBuilder private var modelStatus: some View {
        if model.isLoadingModels {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Loading models…")
            }
            .font(.footnote)
            .foregroundStyle(palette.muted)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let error = model.modelsError {
                    Text(error)
                        .foregroundStyle(palette.muted)
                } else {
                    Text("No models available")
                        .foregroundStyle(palette.muted)
                }
                Button("Reload Models") {
                    Task { await model.loadModels() }
                }
            }
            .font(.footnote)
        }
    }
}

struct RecentConversationsView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    var onOpen: (() -> Void)?
    @State private var pendingDeletion: RecentConversation?

    var body: some View {
        Group {
            if model.recentConversations.isEmpty {
                ContentUnavailableView("No Recent Chats", systemImage: "clock")
            } else {
                List {
                    ForEach(model.recentConversations) { conversation in
                        conversationRow(conversation)
                            .accessibilityIdentifier("recentChatRow")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeletion = conversation
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .listRowBackground(palette.wash)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle("Recent Chats")
        .navigationBarTitleDisplayMode(.inline)
        .watchPaper()
        .confirmationDialog(
            "Delete this chat?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { conversation in
            Button("Delete", role: .destructive) {
                model.deleteConversation(conversation)
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        }
    }

    private func conversationRow(_ conversation: RecentConversation) -> some View {
        NavigationLink {
            RecentConversationDetail(conversation: conversation, onOpen: onOpen)
        } label: {
            rowLabel(conversation)
        }
    }

    private func rowLabel(_ conversation: RecentConversation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(conversation.title)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Text(conversation.provider.displayName)
                    Text(conversation.updatedAt, style: .date)
                }
                Text(conversation.provider.displayName)
            }
            .font(.caption2)
            .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct RecentConversationDetail: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    let conversation: RecentConversation
    let onOpen: (() -> Void)?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(conversation.messages) { message in
                    MessageRow(message: message)
                }
            }
            .padding(.horizontal, 5)
        }
        .safeAreaInset(edge: .bottom) {
            if let onOpen, model.connectedProviders.contains(conversation.provider) {
                Button {
                    model.openConversation(conversation)
                    onOpen()
                } label: {
                    WatchLineLabel("Continue Chat", systemImage: "arrow.right", prominent: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("continueRecentChat")
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(palette.paper)
            }
        }
        .navigationTitle(conversation.provider.displayName)
        .watchPaper()
    }
}

struct PlanNoticeView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Image(systemName: "bolt")
                    .font(.system(size: 24, weight: .light))
                    .accessibilityHidden(true)

                Text("ChatGPT Plan")
                    .font(.title3.weight(.light))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Questions here count toward your plan’s usage. You can manage usage in ChatGPT settings.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                model.acknowledgePlanNotice()
            } label: {
                WatchLineLabel("Got It", systemImage: "checkmark", prominent: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("planNoticeOK")
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(palette.paper)
        }
        .watchPaper()
        .interactiveDismissDisabled()
        .toolbar(.hidden, for: .navigationBar)
    }
}
