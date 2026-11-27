import SwiftUI

struct ChatSharingView: View {
    private var palette = WatchPalette()
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let provider = model.selectedProvider
        let recipient = provider.recipientName

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Chat Watch sends your typed or dictated question and up to 24 recent messages to \(recipient) to generate an answer. Apple processes dictation. Chat Watch receives the transcribed text.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatSharingDisclosure")

                if provider == .gemini {
                    Text("Google may review and use prompts and replies from its free tier to improve its services. Keep personal, confidential, and sensitive information out of free-tier requests.")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else if provider == .grok {
                    Text("xAI keeps API prompts and replies for 30 days by default. Send personal data only with a Zero Data Retention–enabled API key.")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.allowsChatSharing(for: provider) {
                    Button(role: .destructive) {
                        guard model.selectedProvider == provider else { return }
                        model.withdrawChatSharing()
                        dismiss()
                    } label: {
                        WatchLineLabel("Withdraw Consent", systemImage: "lock")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chatSharingWithdraw")
                } else {
                    Button {
                        guard model.selectedProvider == provider else { return }
                        model.allowChatSharing()
                        dismiss()
                    } label: {
                        Text("Allow Sending to \(recipient)")
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(palette.paper)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(palette.ink, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chatSharingAllow")

                    Button("Not Now") { dismiss() }
                        .font(.footnote)
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .accessibilityIdentifier("chatSharingLater")
                }

                NavigationLink {
                    PrivacyPolicyView()
                        .watchPaper()
                } label: {
                    Label("Privacy Policy", systemImage: "doc.text")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("privacyPolicy")
            }
            .padding(.horizontal, 5)
            .padding(.bottom, 8)
        }
        .navigationTitle("Chat Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .watchPaper()
    }
}
