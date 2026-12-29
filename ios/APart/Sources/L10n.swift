import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case en, es, pt, ru
    var id: String { rawValue }
    var title: String {
        switch self {
        case .en: "English"
        case .es: "Español"
        case .pt: "Português"
        case .ru: "Русский"
        }
    }

    static var system: AppLanguage {
        for code in Locale.preferredLanguages {
            if let l = AppLanguage(rawValue: String(code.prefix(2))) { return l }
        }
        return .en
    }
}

enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bundle = Bundle.main

    static func use(_ language: AppLanguage) {
        let b = Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        lock.withLock { bundle = b }
    }

    static func text(_ key: S, _ args: [String]) -> String {
        let format = lock.withLock { bundle }.localizedString(forKey: key.rawValue, value: nil, table: nil)
        return args.isEmpty ? format : String(format: format, arguments: args)
    }
}

func L(_ key: S, _ args: String...) -> String { L10n.text(key, args) }
