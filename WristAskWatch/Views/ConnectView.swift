import SwiftUI

struct ConnectView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 9) {
                    handoff
                    Text("Connect on iPhone")
                        .font(.title3.weight(.light))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("connectTitle")
                    Text("Open Chat Watch on iPhone to connect your ChatGPT plan or add a provider API key.")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    status

                    if let error = model.connectError {
                        notice(error, icon: "exclamationmark.circle")
                    }
                    if model.canRetryConnect {
                        Button {
                            Task { await model.retryConnect() }
                        } label: {
                            WatchLineLabel("Retry", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.plain)
                    }
                    if let note = model.signOutNote {
                        notice(note, icon: "info.circle")
                    }
                    if let email = model.rememberedEmail, model.phase != .connecting {
                        account(email)
                    }

                    if !model.recentConversations.isEmpty {
                        NavigationLink {
                            RecentConversationsView()
                        } label: {
                            WatchLineLabel("Recent Chats", systemImage: "clock")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("recentChats")
                    }

                    NavigationLink {
                        PrivacyPolicyView()
                            .watchPaper()
                    } label: {
                        Label("Privacy Policy", systemImage: "doc.text")
                            .font(.footnote)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("privacyPolicy")
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 8)
            }
            .watchPaper()
            .confirmationDialog("Remove this account?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Remove Account", role: .destructive) {
                    Task { await model.forgetAccount() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can choose a different ChatGPT account next time you connect.")
            }
        }
    }

    private var handoff: some View {
        HStack(spacing: 8) {
            Image(systemName: "iphone")
                .font(.system(size: 24, weight: .light))
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .light))
                .foregroundStyle(palette.muted)
            Image(systemName: "applewatch")
                .font(.system(size: 26, weight: .light))
        }
        .frame(height: 36)
        .accessibilityHidden(true)
    }

    private var status: some View {
        HStack(spacing: 6) {
            if model.phase == .connecting {
                ProgressView()
                    .controlSize(.mini)
                Text("Connecting…")
            } else {
                Circle()
                    .strokeBorder(palette.ink, lineWidth: 1)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text("Waiting for iPhone")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .overlay { Capsule().strokeBorder(palette.rule, lineWidth: 0.75) }
    }

    private func notice(_ message: String, icon: String) -> some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon)
        }
        .font(.caption2)
        .foregroundStyle(palette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func account(_ email: String) -> some View {
        VStack(spacing: 4) {
            Text("Previous ChatGPT Account")
                .font(.caption2)
                .foregroundStyle(palette.muted)
            Text(email)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Button("Use a Different Account") {
                confirmForget = true
            }
            .font(.caption2.weight(.medium))
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(palette.wash, in: RoundedRectangle(cornerRadius: 9))
    }
}
