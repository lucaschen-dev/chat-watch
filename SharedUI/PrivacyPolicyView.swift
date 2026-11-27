import SwiftUI

struct PrivacyPolicyView: View {
    #if os(watchOS)
    private var watchPalette = WatchPalette()
    #endif

    private var colors: (paper: Color, ink: Color, muted: Color) {
        #if os(watchOS)
        (watchPalette.paper, watchPalette.ink, watchPalette.muted)
        #else
        (Theme.paper, Theme.ink, Theme.muted)
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section(
                    "Sign-in and accounts",
                    "Sign in to your ChatGPT plan on OpenAI’s website. Apple’s paired-device connection passes the authorization result to your watch. Chat Watch uses the account ID and email provided by OpenAI to connect your watch. Your iPhone shows the connected email. Your watch stores ChatGPT credentials in Keychain."
                )
                section(
                    "Provider API keys",
                    "Enter OpenAI, Gemini, Claude, or Grok API keys on your iPhone while Chat Watch is open on the paired watch. The iPhone transfers each key to the watch, where it is stored in Keychain. The iPhone does not keep a copy of the key. API usage is billed by the corresponding provider."
                )
                section(
                    "Questions and dictation",
                    "Choose which AI service to use and agree to share with that service before sending a question. Your watch sends up to 24 messages from the current conversation directly to the selected provider to generate an answer. Apple handles system dictation. Chat Watch receives only the resulting text. The provider’s terms and privacy policy govern how it processes and retains requests."
                )
                section(
                    "Gemini unpaid usage",
                    "Google may use your messages and the generated answers to improve products and technologies when you use unpaid Gemini services. Do not send personal, sensitive, or confidential information with unpaid Gemini usage."
                )
                section(
                    "Recent chats",
                    "Chat Watch keeps recent chats on your watch. If you turn on sync on your iPhone, up to 20 recent conversations from Chat Watch are copied to the paired iPhone. You can turn off sync to clear the copies on that iPhone. Deleting a synced chat on your iPhone also deletes it from the watch when the devices reconnect. Chat Watch sync uses the paired-device connection and does not import conversation history from provider accounts."
                )
                section(
                    "Withdrawal and deletion",
                    "Revoke consent for a provider or delete your chats from the watch. Signing out of ChatGPT clears its credentials and chats on your watch and requests revocation from OpenAI. Removing another provider’s API key keeps that provider’s chats available for manual deletion. You can also revoke keys from your provider’s account settings. Deletion from Chat Watch applies to copies in the app. Requests already sent to a provider follow its own retention and deletion policies."
                )

                VStack(alignment: .leading, spacing: 9) {
                    Text("Provider privacy information")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    policyLink("OpenAI privacy policy", "https://openai.com/policies/privacy-policy/")
                    policyLink("Gemini API data terms", "https://ai.google.dev/gemini-api/terms")
                    policyLink("Google privacy policy", "https://policies.google.com/privacy")
                    policyLink("Anthropic API data retention", "https://privacy.claude.com/en/articles/7996866-how-long-do-you-store-my-organization-s-data")
                    policyLink("Grok API data practices", "https://docs.x.ai/developers/faq/security")
                }
            }
            .padding()
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .foregroundStyle(colors.ink)
        }
        .background(colors.paper.ignoresSafeArea())
        .navigationTitle("Privacy policy")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
    }

    private func section(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.footnote)
                .foregroundStyle(colors.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func policyLink(_ title: LocalizedStringKey, _ address: String) -> some View {
        Link(destination: URL(string: address)!) {
            Text(title)
                .font(.footnote.weight(.medium))
                .underline()
        }
        .tint(colors.ink)
    }
}
