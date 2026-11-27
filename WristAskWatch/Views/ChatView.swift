import SwiftUI
import WristAskCore

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: Destination?
    @State private var keyboardDraft = ""
    @State private var isNearBottom = true
    @State private var composerHeight: CGFloat = 49

    private enum Destination: String, Identifiable {
        case models, keyboard, consent

        var id: Self { self }
    }

    private static let bottomID = "conversation-bottom"

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            chatLayout
            .watchPaper()
            .toolbarVisibility(.hidden, for: .navigationBar)
            .sheet(item: $sheet) { destination in
                switch destination {
                case .models:
                    NavigationStack {
                        ModelOptionsView(
                            onSelected: { sheet = nil },
                            openPinyin: { sheet = .keyboard },
                            startChat: {
                                model.newConversation()
                                keyboardDraft = ""
                                sheet = nil
                            },
                            onResume: { sheet = nil }
                        )
                    }
                case .keyboard:
                    let provider = model.selectedProvider
                    KeyboardView(draft: $keyboardDraft) { text in
                        guard model.selectedProvider == provider else { return }
                        model.send(text)
                    }
                case .consent:
                    NavigationStack {
                        ChatSharingView()
                    }
                }
            }
            .sheet(isPresented: $model.showPlanNotice) {
                PlanNoticeView()
            }
            .onChange(of: model.selectedProvider) {
                keyboardDraft = ""
            }
            #if DEBUG
            .task {
                if UserDefaults.standard.bool(forKey: "showKeyboard") { sheet = .keyboard }
            }
            #endif
        }
        .persistentSystemOverlays(.hidden)
    }

    private var chatLayout: some View {
        GeometryReader { geometry in
            Group {
                if model.messages.isEmpty, model.chatError == nil {
                    Color.clear
                } else {
                    // Keep the ends readable while letting the transcript scroll behind the glass.
                    conversation(
                        topClearance: geometry.safeAreaInsets.top + 5,
                        bottomClearance: geometry.safeAreaInsets.bottom + composerHeight + 5
                    )
                }
            }
            .ignoresSafeArea(.container, edges: .vertical)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                Composer(showModels: { sheet = .models }, showConsent: { sheet = .consent })
                    .accessibilityHidden(sheet != nil || model.showPlanNotice)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { composerHeight = $0 }
            }
        }
    }

    private func conversation(topClearance: CGFloat, bottomClearance: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.messages) { message in
                        MessageRow(message: message)
                            .padding(.horizontal, 5)
                    }
                    if let error = model.chatError {
                        ErrorCard(error: error)
                            .padding(.horizontal, 5)
                    }
                    Color.clear.frame(height: bottomClearance)
                        .id(Self.bottomID)
                        .accessibilityHidden(true)
                }
                .padding(.top, topClearance)
            }
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY <= 28
            } action: { _, isNearBottom in
                self.isNearBottom = isNearBottom
            }
            .onChange(of: model.messages.last?.text) {
                if isNearBottom { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: model.messages.last?.id) {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
            .onChange(of: model.chatError) {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }
}

struct MessageRow: View {
    private var palette = WatchPalette()
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 16)
                Text(message.text)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.wash, in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(palette.rule, lineWidth: 0.75)
                    }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 5) {
                if message.text.isEmpty {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Answering")
                } else {
                    Text(MarkdownLite.render(message.text))
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if message.status == .interrupted {
                    Label("Answer interrupted", systemImage: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                }
            }
            .padding(.leading, 9)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                Rectangle().fill(palette.rule).frame(width: 1)
            }
        }
    }
}

private struct ErrorCard: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    let error: UserFacingError

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label {
                Text(error.message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            switch error.action {
            case .retry, .pickAnotherModel, .manageUsage:
                Button {
                    model.retry()
                } label: {
                    WatchLineLabel("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .disabled(!model.allowsChatSharing)
                .accessibilityIdentifier("retry")
            case .reconnect:
                Button {
                    Task { await model.reconnect() }
                } label: {
                    WatchLineLabel("Reconnect", systemImage: "iphone.and.arrow.forward")
                }
                .buttonStyle(.plain)
            case .none:
                EmptyView()
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.wash, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct Composer: View {
    @Environment(AppModel.self) private var model
    let showModels: () -> Void
    let showConsent: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: showModels) {
                Text(verbatim: "M")
                    .font(.caption.weight(.medium))
                    .frame(width: 36, height: 36)
                    .modifier(GlassControlSurface(shape: Circle()))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Model: \(model.selectedModelName)"))
            .accessibilityIdentifier("modelPicker")

            input
        }
        .padding(.horizontal, 9)
        .padding(.top, 2)
        .padding(.bottom, 3)
    }

    @ViewBuilder
    private var input: some View {
        if model.isStreaming {
            action("Stop", identifier: "stop") { model.stop() }
        } else if !model.allowsChatSharing {
            action("Enable Chat", identifier: "chatSharingPrompt", showConsent)
        } else {
            let provider = model.selectedProvider
            TextFieldLink(prompt: Text("Ask a question")) {
                label("Ask a question")
            } onSubmit: { text in
                guard model.selectedProvider == provider else { return }
                model.send(text)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ask")
        }
    }

    private func action(_ title: LocalizedStringKey, identifier: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            label(title)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func label(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.light))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 36)
            .modifier(GlassControlSurface(shape: Capsule()))
            .frame(height: 44)
            .contentShape(Rectangle())
    }
}

private struct GlassControlSurface<Surface: Shape>: ViewModifier {
    private var palette = WatchPalette()
    let shape: Surface

    func body(content: Content) -> some View {
        let control = content.foregroundStyle(palette.ink)

        if #available(watchOS 26, *) {
            control
                .glassEffect(.clear.tint(palette.paper.opacity(0.36)), in: shape)
        } else {
            control
                .background(palette.wash, in: shape)
                .overlay { shape.stroke(palette.rule, lineWidth: 0.75).allowsHitTesting(false) }
        }
    }
}

struct WatchLineLabel: View {
    private var palette = WatchPalette()
    let title: LocalizedStringKey
    let systemImage: String
    let prominent: Bool

    static let height: CGFloat = 40

    init(_ title: LocalizedStringKey, systemImage: String, prominent: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.prominent = prominent
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                icon
                Text(title)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 5)
            icon
        }
        .accessibilityLabel(Text(title))
        .foregroundStyle(prominent ? palette.paper : palette.ink)
        .frame(maxWidth: .infinity, minHeight: Self.height)
        .background(prominent ? palette.ink : palette.paper, in: Capsule())
        .overlay {
            Capsule().strokeBorder(prominent ? palette.ink : palette.rule, lineWidth: 0.75)
        }
        .contentShape(Capsule())
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
    }
}
