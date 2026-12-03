import Foundation
import os

struct TranslationCacheEntry: Identifiable, Sendable {
    let index: Int
    let language: TranslationLanguage
    let bytes: Int64
    let modifiedAt: Date

    var id: String { "\(index)-\(language.code)" }
}

actor ChapterCache {
    private let root: URL
    private let pinsURL: URL
    private let fileManager = FileManager.default
    private var pinned: [String: Set<Int>]
    private var trimTask: Task<Void, Never>?
    private var lastTrimCheck = Date.distantPast
    private var bulkCachingDepth = 0

    struct PinFile: Codable {
        var version: Int
        var books: [String: [Int]]
    }

    init(root: URL = AppFiles.chapters, pinsURL: URL = AppFiles.chapterPins) {
        self.root = root
        self.pinsURL = pinsURL
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            Self.report(error, context: "章节缓存目录创建失败")
        }
        do {
            if let file = try JSONFile.loadChecked(PinFile.self, from: pinsURL) {
                self.pinned = file.books.mapValues(Set.init)
            } else {
                self.pinned = [:]
            }
        } catch {
            JSONFile.quarantine(pinsURL)
            self.pinned = [:]
            Self.report(error, context: "离线固定标记读取失败，已移开损坏文件")
        }
    }

    private nonisolated static func report(_ error: Error, context: String) {
        let message = error.localizedDescription
        Task { @MainActor in
            AppErrorReporter.shared.report(title: context, message: message)
        }
    }

    private func directory(for code: String) -> URL {
        root.appendingPathComponent(AppFiles.safeCode(code), isDirectory: true)
    }

    private func fileURL(code: String, index: Int) -> URL {
        directory(for: code).appendingPathComponent("\(index).json")
    }

    func load(code: String, index: Int) -> Chapter? {
        let url = fileURL(code: code, index: index)
        let chapter: Chapter
        do {
            guard let loaded = try JSONFile.loadChecked(Chapter.self, from: url) else { return nil }
            chapter = loaded
        } catch {
            JSONFile.quarantine(url)
            Self.report(error, context: "章节缓存读取失败，已移开损坏文件")
            return nil
        }
        // LRU is based on access time; the write happens once per opened chapter.
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return chapter
    }

    func save(_ chapter: Chapter) throws {
        let dir = directory(for: chapter.novelCode)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONFile.save(chapter, to: fileURL(code: chapter.novelCode, index: chapter.index))
        scheduleTrim()
    }

    func has(code: String, index: Int) -> Bool {
        fileManager.fileExists(atPath: fileURL(code: code, index: index).path)
    }

    func cachedIndexes(code: String) -> [Int] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory(for: code),
            includingPropertiesForKeys: nil
        ) else { return [] }
        return contents.compactMap {
            Int($0.deletingPathExtension().lastPathComponent)
        }.sorted()
    }

    func count(code: String) -> Int {
        cachedIndexes(code: code).count
    }

    func remove(code: String, index: Int) throws {
        let url = fileURL(code: code, index: index)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        let key = AppFiles.safeCode(code)
        if pinned[key]?.remove(index) != nil {
            savePins()
        }
    }

    func removeBook(code: String) throws {
        let url = directory(for: code)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        let key = AppFiles.safeCode(code)
        if pinned.removeValue(forKey: key) != nil {
            savePins()
        }
    }

    func removeAll() throws {
        let contents = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        // Best effort: aborting on the first failure left an arbitrary subset
        // deleted while the pin map still pointed at the removed chapters.
        var firstFailure: Error?
        for item in contents {
            do { try fileManager.removeItem(at: item) }
            catch { firstFailure = firstFailure ?? error }
        }
        pinned = [:]
        savePins()
        if let firstFailure { throw firstFailure }
    }

    /// Marks chapters from an explicit full-book download as offline content.
    /// Pinned files never participate in automatic LRU eviction.
    /// Suppress automatic eviction while a deliberate full-book download is
    /// in flight, so trimming cannot remove chapters before they are pinned.
    func beginBulkCaching() {
        bulkCachingDepth += 1
    }

    func endBulkCaching() {
        bulkCachingDepth = max(0, bulkCachingDepth - 1)
    }

    func pin(code: String, indexes: Set<Int>) {
        guard !indexes.isEmpty else { return }
        let key = AppFiles.safeCode(code)
        pinned[key, default: []].formUnion(indexes)
        savePins()
    }

    func pinnedIndexes(code: String) -> Set<Int> {
        pinned[AppFiles.safeCode(code)] ?? []
    }

    func isPinned(code: String, index: Int) -> Bool {
        pinned[AppFiles.safeCode(code)]?.contains(index) == true
    }

    func totalSize() -> Int64 {
        JSONFile.directorySize(root)
    }

    func bookSize(code: String) -> Int64 {
        JSONFile.directorySize(directory(for: code))
    }

    /// Bytes per book in a single walk of the cache root. The data inventory used
    /// to enumerate every book's tree separately, doubling the file-system work on
    /// each reload — and a reload happens after every single deletion.
    func bookSizes() -> [String: Int64] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        var result: [String: Int64] = [:]
        for case let url as URL in enumerator {
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let code = url.deletingLastPathComponent().lastPathComponent
            result[code, default: 0] += Int64(values.fileSize ?? 0)
        }
        return result
    }

    /// Keeps automatically cached chapters under the automatic limit.
    /// Pinned chapters are skipped entirely.
    func trimAutomaticCache(limitBytes: Int64? = nil, force: Bool = false) {
        let limit = limitBytes ?? CachePolicy.perStoreLimitBytes
        guard limit > 0 else { return }
        // A trim scheduled before a bulk download must not evict chapters while
        // that download is in flight. Explicit end-of-download trims pass
        // force after the requested chapters have been pinned.
        guard bulkCachingDepth == 0 || force else { return }
        trimTOCDirectory()
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let date: Date
        }
        var automatic: [Entry] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "json",
                  let index = Int(url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let codeKey = url.deletingLastPathComponent().lastPathComponent
            if pinned[codeKey]?.contains(index) == true { continue }
            automatic.append(Entry(
                url: url,
                size: Int64(values.fileSize ?? 0),
                date: values.contentModificationDate ?? .distantPast
            ))
        }

        var total = automatic.reduce(Int64(0)) { $0 + $1.size }
        guard total > limit else { return }
        let target = limit * 9 / 10
        for entry in automatic.sorted(by: { $0.date < $1.date }) {
            guard total > target else { break }
            do {
                try fileManager.removeItem(at: entry.url)
                total -= entry.size
            } catch {
                // Keep the accounting accurate if the system refuses deletion.
                continue
            }
        }
    }

    /// The TOC cache lives outside the chapter tree and used to grow without any
    /// bound at all. Keep it small: a TOC is cheap to re-fetch but several hundred
    /// of them still add up on a phone.
    private func trimTOCDirectory() {
        let directory = AppFiles.toc
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        for url in contents where url.pathExtension == "json" {
            guard let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey]
            ) else { continue }
            entries.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        let cap: Int64 = 16 * 1024 * 1024
        guard total > cap else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > cap * 8 / 10 else { break }
            do {
                try fileManager.removeItem(at: entry.url)
                total -= entry.size
            } catch {
                continue
            }
        }
    }

    private func scheduleTrim() {
        guard bulkCachingDepth == 0 else { return }
        guard Date().timeIntervalSince(lastTrimCheck) > 60 else { return }
        lastTrimCheck = .now
        trimTask?.cancel()
        trimTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.trimAutomaticCache()
        }
    }

    private func savePins() {
        let file = PinFile(version: 1, books: pinned.mapValues { $0.sorted() })
        do {
            try JSONFile.save(file, to: pinsURL)
        } catch {
            Self.report(error, context: "离线固定标记保存失败")
        }
    }

    func saveTOC(_ chapters: [TOCChapter], code: String) {
        let url = AppFiles.toc.appendingPathComponent("\(AppFiles.safeCode(code)).json")
        do {
            try JSONFile.save(chapters, to: url)
        } catch {
            Self.report(error, context: "目录缓存保存失败")
        }
    }

    func loadTOC(code: String) -> [TOCChapter]? {
        let url = AppFiles.toc.appendingPathComponent("\(AppFiles.safeCode(code)).json")
        do {
            return try JSONFile.loadChecked([TOCChapter].self, from: url)
        } catch {
            JSONFile.quarantine(url)
            Self.report(error, context: "目录缓存读取失败，已移开损坏文件")
            return nil
        }
    }

    func saveMetadata(_ novel: Novel) {
        let url = AppFiles.metadata.appendingPathComponent("\(AppFiles.safeCode(novel.code)).json")
        do {
            try JSONFile.save(novel, to: url)
        } catch {
            Self.report(error, context: "作品元数据缓存保存失败")
        }
    }

    func loadMetadata(code: String) -> Novel? {
        let url = AppFiles.metadata.appendingPathComponent("\(AppFiles.safeCode(code)).json")
        do {
            return try JSONFile.loadChecked(Novel.self, from: url)
        } catch {
            JSONFile.quarantine(url)
            Self.report(error, context: "作品元数据缓存读取失败，已移开损坏文件")
            return nil
        }
    }

    func clearTOC() throws {
        let contents = try fileManager.contentsOfDirectory(at: AppFiles.toc, includingPropertiesForKeys: nil)
        for item in contents {
            try fileManager.removeItem(at: item)
        }
    }

    func clearMetadata() throws {
        let contents = try fileManager.contentsOfDirectory(at: AppFiles.metadata, includingPropertiesForKeys: nil)
        for item in contents {
            try fileManager.removeItem(at: item)
        }
    }

    func removeTOC(code: String) throws {
        let url = AppFiles.toc.appendingPathComponent("\(AppFiles.safeCode(code)).json")
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func bookCodes() -> [String] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return [] }
        return contents.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            return values?.isDirectory == true ? url.lastPathComponent : nil
        }.sorted()
    }

    func tocCodes() -> [String] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: AppFiles.toc,
            includingPropertiesForKeys: nil
        ) else { return [] }
        return contents
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    func tocSize(code: String) -> Int64 {
        let url = AppFiles.toc.appendingPathComponent("\(AppFiles.safeCode(code)).json")
        return JSONFile.size(of: url)
    }
}

/// A chapter whose translation was started but never finished. Written before the
/// model runs and removed when the run ends, so an entry that survives a restart
/// means the app was killed mid-translation.
struct PendingTranslation: Codable, Hashable, Sendable {
    let code: String
    let index: Int
    let language: String
    let startedAt: Date
}

actor TranslationStore {
    private let root: URL
    private let fileManager = FileManager.default
    private var trimTask: Task<Void, Never>?
    private var lastTrimCheck = Date.distantPast

    init(root: URL = AppFiles.translations) {
        self.root = root
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            Self.report(error, context: "译文缓存目录创建失败")
        }
    }

    private nonisolated static func report(_ error: Error, context: String) {
        let message = error.localizedDescription
        Task { @MainActor in
            AppErrorReporter.shared.report(title: context, message: message)
        }
    }

    // MARK: - Interrupted runs

    private var pendingURL: URL {
        root.appendingPathComponent("_pending.json")
    }

    private static let journalLog = Logger(subsystem: "app.shiori.narou", category: "journal")

    /// Starts (or restarts) the journal entry for one chapter.
    func beginTranslation(code: String, index: Int, language: TranslationLanguage) {
        var items = loadPending()
        items.removeAll { $0.code == code && $0.index == index && $0.language == language.code }
        items.append(PendingTranslation(
            code: code,
            index: index,
            language: language.code,
            startedAt: Date()
        ))
        savePending(items)
    }

    /// Removes the entry once the run ended for a reason the user knows about
    /// (success, failure, cancel). Only process death leaves it behind.
    func finishTranslation(code: String, index: Int, language: TranslationLanguage) {
        var items = loadPending()
        let before = items.count
        items.removeAll { $0.code == code && $0.index == index && $0.language == language.code }
        guard items.count != before else { return }
        savePending(items)
    }

    /// Entries whose translation file still does not exist: interrupted runs that
    /// need translating again from the start.
    func interruptedTranslations() -> [PendingTranslation] {
        loadPending().filter { item in
            guard let language = TranslationLanguage(rawValue: item.language) else { return true }
            return !has(code: item.code, index: item.index, language: language)
        }
    }

    func clearInterrupted(code: String) {
        let items = loadPending()
        let filtered = items.filter { $0.code != code }
        guard filtered.count != items.count else { return }
        savePending(filtered)
    }

    private func loadPending() -> [PendingTranslation] {
        do {
            return try JSONFile.loadChecked([PendingTranslation].self, from: pendingURL) ?? []
        } catch {
            JSONFile.quarantine(pendingURL)
            return []
        }
    }

    private func savePending(_ items: [PendingTranslation]) {
        do {
            if items.isEmpty {
                try? fileManager.removeItem(at: pendingURL)
            } else {
                try JSONFile.save(items, to: pendingURL)
            }
        } catch {
            Self.journalLog.error("journal write failed: \(error.localizedDescription, privacy: .public)")
            Self.report(error, context: "翻译中断记录写入失败")
        }
    }

    private func directory(for code: String) -> URL {
        root.appendingPathComponent(AppFiles.safeCode(code), isDirectory: true)
    }

    private func fileURL(code: String, index: Int, language: TranslationLanguage) -> URL {
        directory(for: code).appendingPathComponent("\(index)-\(language.code).json")
    }

    func load(code: String, index: Int, language: TranslationLanguage) -> ChapterTranslation? {
        let url = fileURL(code: code, index: index, language: language)
        let translation: ChapterTranslation
        do {
            guard let loaded = try JSONFile.loadChecked(ChapterTranslation.self, from: url) else { return nil }
            translation = loaded
        } catch {
            JSONFile.quarantine(url)
            Self.report(error, context: "译文缓存读取失败，已移开损坏文件")
            return nil
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return translation
    }

    func save(_ translation: ChapterTranslation) throws {
        let dir = directory(for: translation.novelCode)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONFile.save(
            translation,
            to: fileURL(code: translation.novelCode, index: translation.chapterIndex, language: translation.language)
        )
        scheduleTrim()
    }

    func has(code: String, index: Int, language: TranslationLanguage) -> Bool {
        fileManager.fileExists(atPath: fileURL(code: code, index: index, language: language).path)
    }

    func count(code: String) -> Int {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory(for: code),
            includingPropertiesForKeys: nil
        ) else { return 0 }
        return contents.filter { $0.pathExtension == "json" }.count
    }

    func indexes(code: String, language: TranslationLanguage) -> [Int] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory(for: code),
            includingPropertiesForKeys: nil
        ) else { return [] }
        return contents.compactMap { url -> Int? in
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasSuffix("-\(language.code)") else { return nil }
            return Int(name.replacingOccurrences(of: "-\(language.code)", with: ""))
        }.sorted()
    }

    /// Lightweight title index for the TOC. Reading every full translation
    /// document would be wasteful; extract just the fields needed here.
    func translatedTitles(code: String, language: TranslationLanguage) -> [Int: String] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory(for: code),
            includingPropertiesForKeys: nil
        ) else { return [:] }
        let suffix = "-\(language.code)"
        var result: [Int: String] = [:]
        for url in contents where url.pathExtension == "json" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard stem.hasSuffix(suffix),
                  let index = Int(stem.dropLast(suffix.count)),
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let title = object["translatedTitle"] as? String else { continue }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result[index] = trimmed }
        }
        return result
    }

    func remove(code: String, index: Int, language: TranslationLanguage) throws {
        let url = fileURL(code: code, index: index, language: language)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func removeBook(code: String) throws {
        let url = directory(for: code)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func removeAll() throws {
        let contents = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var firstFailure: Error?
        for item in contents {
            do { try fileManager.removeItem(at: item) }
            catch { firstFailure = firstFailure ?? error }
        }
        if let firstFailure { throw firstFailure }
    }

    func remove(code: String, index: Int) throws {
        for language in TranslationLanguage.allCases {
            try remove(code: code, index: index, language: language)
        }
    }

    func codes() -> [String] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return [] }
        return contents.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            return values?.isDirectory == true ? url.lastPathComponent : nil
        }.sorted()
    }

    func entries(code: String) -> [TranslationCacheEntry] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory(for: code),
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return [] }

        return contents.compactMap { url -> TranslationCacheEntry? in
            guard url.pathExtension == "json" else { return nil }
            let stem = url.deletingPathExtension().lastPathComponent
            var parsed: (index: Int, language: TranslationLanguage)?
            for language in TranslationLanguage.allCases {
                let suffix = "-\(language.code)"
                guard stem.hasSuffix(suffix) else { continue }
                let indexPart = String(stem.dropLast(suffix.count))
                if let index = Int(indexPart) {
                    parsed = (index, language)
                    break
                }
            }
            guard let parsed else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return TranslationCacheEntry(
                index: parsed.index,
                language: parsed.language,
                bytes: Int64(values?.fileSize ?? 0),
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }
        .sorted { lhs, rhs in
            if lhs.index != rhs.index { return lhs.index < rhs.index }
            return languageRank(lhs.language) < languageRank(rhs.language)
        }
    }

    private func languageRank(_ language: TranslationLanguage) -> Int {
        TranslationLanguage.allCases.firstIndex(of: language) ?? 0
    }

    func bookSize(code: String) -> Int64 {
        JSONFile.directorySize(directory(for: code))
    }

    func totalSize() -> Int64 {
        JSONFile.directorySize(root)
    }

    /// Cached translations are automatic: keep the most recently used files
    /// under the shared automatic limit. Translation entries are never pinned.
    func trimAutomaticCache(limitBytes: Int64? = nil) {
        let limit = limitBytes ?? CachePolicy.perStoreLimitBytes
        guard limit > 0 else { return }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let date: Date
        }
        var entries: [Entry] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            entries.append(Entry(
                url: url,
                size: Int64(values.fileSize ?? 0),
                date: values.contentModificationDate ?? .distantPast
            ))
        }

        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > limit else { return }
        let target = limit * 9 / 10
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > target else { break }
            do {
                try fileManager.removeItem(at: entry.url)
                total -= entry.size
            } catch {
                // Keep the accounting accurate if the system refuses deletion.
                continue
            }
        }
    }

    private func scheduleTrim() {
        guard Date().timeIntervalSince(lastTrimCheck) > 60 else { return }
        lastTrimCheck = .now
        trimTask?.cancel()
        trimTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.trimAutomaticCache()
        }
    }
}
