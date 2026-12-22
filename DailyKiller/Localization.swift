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

    // Resolving the lproj bundle on every lookup costs a path search plus a
    // Bundle allocation; cache it per selected language code and rebuild only
    // when the runtime language changes.
    private static var cachedCode: String?
    private static var cachedBundle: Bundle?

    private static var bundle: Bundle {
        let selected = code
        if cachedCode != selected {
            cachedCode = selected
            cachedBundle = Bundle.main.path(forResource: selected, ofType: "lproj")
                .flatMap(Bundle.init(path:)) ?? .main
        }
        return cachedBundle ?? .main
    }

    static func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
