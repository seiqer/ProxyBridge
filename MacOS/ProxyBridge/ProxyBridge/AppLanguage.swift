import Foundation

// Only the GUI uses this preference. Profiles, network messages and CLI output
// keep their original values regardless of the language used to display them.
enum AppLanguage: String {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    static let key = "interfaceLanguage"

    static func preferred(_ languages: [String]) -> AppLanguage {
        guard let first = languages.first else { return .english }
        return Locale.Language(identifier: first).languageCode == "zh" ? .simplifiedChinese : .english
    }

    // Resolve once per launch, never once per row in the connection log.
    private static let systemLanguage = preferred(Locale.preferredLanguages)

    private var resolved: AppLanguage {
        self == .system ? Self.systemLanguage : self
    }

    var locale: Locale { Locale(identifier: resolved.rawValue) }

    // SwiftUI resolves literals via the environment locale. AppKit, Commands
    // and formatted values need the same explicitly selected localization.
    private static func resourceBundle(_ name: String) -> Bundle? {
        Bundle.main.url(forResource: name, withExtension: "lproj").flatMap(Bundle.init(url:))
    }

    private static let englishBundle = resourceBundle(english.rawValue)
    private static let chineseBundle = resourceBundle(simplifiedChinese.rawValue)

    func text(_ key: String) -> String {
        let bundle = resolved == .simplifiedChinese ? Self.chineseBundle : Self.englishBundle
        return bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), arguments: arguments)
    }
}
