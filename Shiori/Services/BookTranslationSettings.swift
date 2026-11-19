import Foundation
import Observation

/// Per-book target language, configured on the novel detail page.
/// The preference is independent of the shelf so it can be chosen before the
/// first chapter is opened.
@MainActor
@Observable
final class BookTranslationSettings {
    private static let storageKey = "translation.bookLanguages"
    private static let fallbackKey = "translation.language"

    private(set) var languages: [String: String]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.languages = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    func language(for novelCode: String) -> TranslationLanguage {
        if let raw = languages[novelCode],
           let language = TranslationLanguage(rawValue: raw) {
            return language
        }
        if let raw = defaults.string(forKey: Self.fallbackKey),
           let language = TranslationLanguage(rawValue: raw) {
            return language
        }
        return .simplifiedChinese
    }

    func set(_ language: TranslationLanguage, for novelCode: String) {
        guard languages[novelCode] != language.rawValue else { return }
        languages[novelCode] = language.rawValue
        defaults.set(languages, forKey: Self.storageKey)
    }

    func remove(for novelCode: String) {
        guard languages.removeValue(forKey: novelCode) != nil else { return }
        defaults.set(languages, forKey: Self.storageKey)
    }
}
