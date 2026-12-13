import Foundation

enum L10n {
    private static let activeBundle: Bundle = {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        let lang = preferred.hasPrefix("zh") ? "zh-Hans" : "en"
        if let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        return .main
    }()

    static func tr(_ key: String) -> String {
        activeBundle.localizedString(forKey: key, value: nil, table: nil)
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = tr(key)
        return String(format: format, locale: Locale.current, arguments: args)
    }
}
