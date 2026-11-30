import Foundation
import Observation

/// Shared, live view of which chapters of a work are cached on disk and which
/// already have a translation for a given language.
///
/// Both tables of contents — the work page's inline list / expanded page and the
/// reader's drawer — used to keep private snapshots that only refreshed when
/// that screen appeared again. A chapter translated inside the reader therefore
/// kept its untranslated look on the work page behind it, and a chapter cached
/// by the reader's prefetch never showed up anywhere else at all. Every surface
/// now reads this store, and every writer feeds it as it goes, so a chapter
/// cached or translated anywhere lights up everywhere immediately.
@MainActor
@Observable
final class ChapterStatusStore {
    private struct BookLanguage: Hashable {
        var book: String
        var language: TranslationLanguage
    }

    private let cache: ChapterCache
    private let translations: TranslationStore

    private var cachedByBook: [String: Set<Int>] = [:]
    private var translatedByBook: [String: [TranslationLanguage: Set<Int>]] = [:]
    private var titlesByBook: [String: [TranslationLanguage: [Int: String]]] = [:]

    /// Books / book-language pairs whose on-disk state has been read once.
    /// Notes keep them current after that; `reload` forces a fresh read after a
    /// bulk operation that can also evict files (LRU trimming).
    private var cachedLoaded: Set<String> = []
    private var translationsLoaded: Set<BookLanguage> = []
    private var cachedLoads: [String: Task<Void, Never>] = [:]
    private var translationLoads: [BookLanguage: Task<Void, Never>] = [:]

    init(cache: ChapterCache, translations: TranslationStore) {
        self.cache = cache
        self.translations = translations
    }

    private static func bookKey(_ code: String) -> String {
        AppFiles.safeCode(code)
    }

    // MARK: - Reads

    func cachedIndexes(book code: String) -> Set<Int> {
        cachedByBook[Self.bookKey(code)] ?? []
    }

    func cachedCount(book code: String) -> Int {
        cachedIndexes(book: code).count
    }

    func isCached(_ index: Int, book code: String) -> Bool {
        cachedByBook[Self.bookKey(code)]?.contains(index) == true
    }

    func isTranslated(_ index: Int, book code: String, language: TranslationLanguage) -> Bool {
        translatedByBook[Self.bookKey(code)]?[language]?.contains(index) == true
    }

    func translatedTitle(_ index: Int,
                         book code: String,
                         language: TranslationLanguage) -> String? {
        let title = titlesByBook[Self.bookKey(code)]?[language]?[index]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }

    // MARK: - Loading

    /// Reads everything both tables of contents need for one work: its cached
    /// chapter indexes plus the translated indexes and titles for `language`.
    /// Repeated calls are coalesced, and a pair already read is served from
    /// memory.
    func load(book code: String, language: TranslationLanguage) async {
        await loadCachedIndexes(book: code)
        await loadTranslations(book: code, language: language)
    }

    /// Re-reads the cached set. Only needed after an operation that may have
    /// removed chapters behind this store's back, such as LRU trimming at the
    /// end of a bulk cache run.
    func reloadCachedIndexes(book code: String) async {
        let key = Self.bookKey(code)
        cachedLoaded.remove(key)
        await loadCachedIndexes(book: key, replacing: true)
    }

    private func loadCachedIndexes(book code: String, replacing: Bool = false) async {
        let key = Self.bookKey(code)
        guard !cachedLoaded.contains(key) else { return }
        if let load = cachedLoads[key] {
            await load.value
            return
        }
        let cache = self.cache
        let load = Task { [weak self] in
            let indexes = Set(await cache.cachedIndexes(code: key))
            guard let self, !Task.isCancelled else { return }
            if replacing {
                self.cachedByBook[key] = indexes
            } else {
                // Merge: a chapter may have been saved (and noted) while this
                // first read was in flight, and that note is the newer truth.
                var cached = self.cachedByBook[key] ?? []
                cached.formUnion(indexes)
                self.cachedByBook[key] = cached
            }
            self.cachedLoaded.insert(key)
            self.cachedLoads[key] = nil
        }
        cachedLoads[key] = load
        await load.value
    }

    private func loadTranslations(book code: String, language: TranslationLanguage) async {
        let key = Self.bookKey(code)
        let slot = BookLanguage(book: key, language: language)
        guard !translationsLoaded.contains(slot) else { return }
        if let load = translationLoads[slot] {
            await load.value
            return
        }
        let translations = self.translations
        let load = Task { [weak self] in
            let indexes = Set(await translations.indexes(code: key, language: language))
            let titles = await translations.translatedTitles(code: key, language: language)
            guard let self, !Task.isCancelled else { return }
            // Merge for the same reason as chapters: a translation saved while
            // the disk read ran must not be dropped by the older snapshot.
            var translated = self.translatedByBook[key] ?? [:]
            translated[language, default: []].formUnion(indexes)
            self.translatedByBook[key] = translated
            var titlesByLanguage = self.titlesByBook[key] ?? [:]
            var merged = titles
            merged.merge(titlesByLanguage[language] ?? [:]) { _, noted in noted }
            titlesByLanguage[language] = merged
            self.titlesByBook[key] = titlesByLanguage
            self.translationsLoaded.insert(slot)
            self.translationLoads[slot] = nil
        }
        translationLoads[slot] = load
        await load.value
    }

    // MARK: - Updates

    func noteCached(book code: String, index: Int) {
        noteCached(book: code, indexes: [index])
    }

    func noteCached(book code: String, indexes: Set<Int>) {
        guard !indexes.isEmpty else { return }
        let key = Self.bookKey(code)
        var cached = cachedByBook[key] ?? []
        cached.formUnion(indexes)
        cachedByBook[key] = cached
    }

    func noteTranslationSaved(book code: String,
                              index: Int,
                              language: TranslationLanguage,
                              title: String?) {
        let key = Self.bookKey(code)
        var translated = translatedByBook[key] ?? [:]
        translated[language, default: []].insert(index)
        translatedByBook[key] = translated

        var titlesByLanguage = titlesByBook[key] ?? [:]
        var titles = titlesByLanguage[language] ?? [:]
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            titles.removeValue(forKey: index)
        } else {
            titles[index] = trimmed
        }
        titlesByLanguage[language] = titles
        titlesByBook[key] = titlesByLanguage
    }

    func noteTranslationRemoved(book code: String,
                                index: Int,
                                language: TranslationLanguage) {
        let key = Self.bookKey(code)
        if var translated = translatedByBook[key], translated[language] != nil {
            translated[language]?.remove(index)
            translatedByBook[key] = translated
        }
        if var titlesByLanguage = titlesByBook[key], titlesByLanguage[language] != nil {
            titlesByLanguage[language]?.removeValue(forKey: index)
            titlesByBook[key] = titlesByLanguage
        }
    }

    /// Drops everything remembered about one work. The next `load` reads it
    /// again, so this is safe to call after deleting its caches.
    func forget(book code: String) {
        let key = Self.bookKey(code)
        cachedByBook.removeValue(forKey: key)
        translatedByBook.removeValue(forKey: key)
        titlesByBook.removeValue(forKey: key)
        cachedLoaded.remove(key)
        translationsLoaded = translationsLoaded.filter { $0.book != key }
        cachedLoads.removeValue(forKey: key)?.cancel()
        let slots = translationLoads.keys.filter { $0.book == key }
        for slot in slots {
            translationLoads.removeValue(forKey: slot)?.cancel()
        }
    }

    /// Drops every work; used by the "clear all caches" paths.
    func forgetAll() {
        cachedByBook.removeAll()
        translatedByBook.removeAll()
        titlesByBook.removeAll()
        cachedLoaded.removeAll()
        translationsLoaded.removeAll()
        for load in cachedLoads.values { load.cancel() }
        cachedLoads.removeAll()
        for load in translationLoads.values { load.cancel() }
        translationLoads.removeAll()
    }
}
