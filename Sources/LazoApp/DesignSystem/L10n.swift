import Foundation
import LazoCore

@MainActor
enum L10n {
    private static var cachedBundle: Bundle = resolveBundle(language: LazoConfigLoader.loadOrEmpty().config.language)

    static func reload(language: String?) {
        cachedBundle = resolveBundle(language: language)
    }

    private static func resolveBundle(language: String?) -> Bundle {
        let configured = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lang: String
        if let configured, !configured.isEmpty, configured != "auto" {
            lang = configured.hasPrefix("zh") ? "zh-Hans" : "en"
        } else {
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            lang = preferred.hasPrefix("zh") ? "zh-Hans" : "en"
        }
        if let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        return .main
    }

    static func tr(_ key: String) -> String {
        cachedBundle.localizedString(forKey: key, value: nil, table: nil)
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = tr(key)
        return String(format: format, locale: Locale.current, arguments: args)
    }
}
