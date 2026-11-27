import Foundation

public enum AppLanguage {
    public static let supported = ["en", "zh-Hans", "zh-Hant"]

    public static func preferred() -> String {
        let language = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
        let tag = Locale.Language(identifier: language)
        guard tag.languageCode?.identifier == "zh" else { return "en" }
        return tag.maximalIdentifier.contains("Hant") ? "zh-Hant" : "zh-Hans"
    }

    public static func text(_ key: String) -> String {
        #if os(watchOS)
        if let language = UserDefaults.standard.string(forKey: "pairedPhoneLanguage"),
           supported.contains(language),
           let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle.localizedString(forKey: key, value: key, table: nil)
        }
        #endif
        return Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }
}
