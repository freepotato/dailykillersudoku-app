import Foundation

// Runtime language resolution. The app ships English and Simplified Chinese
// resources; "system" follows the device language, otherwise the user's choice wins.
enum Loc {
    static let system = "system"
    static let english = "en"
    static let chinese = "zh-Hans"

    static var selected: String {
        UserDefaults.standard.string(forKey: "language") ?? system
    }

    static var code: String {
        let value = selected
        if value != system { return value }
        // AppleLanguages reflects both the device language and a per-app language override.
        let languages = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        return languages.contains(where: { $0.hasPrefix("zh") }) ? chinese : english
    }

    private static var bundle: Bundle {
        Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }

    static func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
