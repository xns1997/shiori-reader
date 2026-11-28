import Foundation
import Observation

/// Terminology has two independent homes:
/// - a public (shared) glossary, applied to every work and editable from the
///   global terminology screen;
/// - private per-book glossaries, stored in their own files and owned by that
///   book. Private entries win over public entries with the same source.
@MainActor
@Observable
final class GlossaryStore {
    private(set) var publicTerms: [GlossaryTerm] = []
    private(set) var privateTerms: [String: [GlossaryTerm]] = [:]

    private let publicURL: URL
    private let privateDirectory: URL
    private let legacyURL: URL?
    private let fileManager = FileManager.default
    private var saveTask: Task<Void, Never>?
    /// Files this store knows it owns. Unknown JSON files in the private
    /// directory may belong to a future version and must never be swept up
    /// by an ordinary save.
    private var managedPrivateFiles: Set<String> = []

    struct GlossaryFile: Codable {
        var version: Int
        var terms: [GlossaryTerm]
    }

    init(publicURL: URL = AppFiles.publicGlossary,
         privateDirectory: URL = AppFiles.privateGlossaries,
         legacyURL: URL? = AppFiles.legacyGlossary) {
        self.publicURL = publicURL
        self.privateDirectory = privateDirectory
        self.legacyURL = legacyURL
        do {
            try FileManager.default.createDirectory(
                at: publicURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: privateDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            AppErrorReporter.shared.report(error, context: "术语表目录创建失败")
        }
        loadStores()
        var repaired = sweepCorruptTerms()
        for code in Array(privateTerms.keys) {
            repaired = deduplicatePrivateTerms(for: code) || repaired
        }
        if repaired { scheduleSave() }
    }

    // MARK: Reads

    /// The shared glossary. `novelCode == nil` is the only valid query for the
    /// public screen.
    func publicTermsList() -> [GlossaryTerm] {
        publicTerms.sorted { $0.source.localizedStandardCompare($1.source) == .orderedAscending }
    }

    func privateTerms(for novelCode: String) -> [GlossaryTerm] {
        (privateTerms[key(novelCode)] ?? [])
            .sorted { $0.source.localizedStandardCompare($1.source) == .orderedAscending }
    }

    /// Terms visible in a particular book. Private terms come first; public
    /// terms remain available and are marked as public in the row metadata.
    func terms(for novelCode: String?, scope: GlossaryScope? = nil) -> [GlossaryTerm] {
        let bookCode = novelCode.map(key)
        let bookPrivate = bookCode.flatMap { privateTerms[$0] } ?? []
        let merged = bookPrivate + publicTerms
        let scoped: [GlossaryTerm]
        switch scope {
        case .book:
            scoped = bookPrivate
        case .global:
            scoped = publicTerms
        case nil:
            scoped = merged
        }
        return scoped.sorted {
            let lhsPrivate = $0.novelCode != nil
            let rhsPrivate = $1.novelCode != nil
            if lhsPrivate != rhsPrivate { return lhsPrivate }
            return $0.source.localizedStandardCompare($1.source) == .orderedAscending
        }
    }

    func enabledTerms(for novelCode: String) -> [GlossaryTerm] {
        let publicEnabled = publicTerms.filter(isUsable)
        let privateEnabled = (privateTerms[key(novelCode)] ?? []).filter(isUsable)
        return publicEnabled + privateEnabled
    }

    /// Looks up the entry the reader should edit when the user picks `source`
    /// from a page. A book-private entry wins over a shared entry with the same
    /// source, matching translation precedence.
    func term(matchingSource source: String, novelCode: String?) -> GlossaryTerm? {
        let needle = normalizedSource(source)
        guard !needle.isEmpty else { return nil }

        func preferred(_ terms: [GlossaryTerm]) -> GlossaryTerm? {
            let matches = terms.filter { normalizedSource($0.source) == needle }
            guard !matches.isEmpty else { return nil }
            return matches.first {
                $0.isEnabled && !$0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? matches[0]
        }

        if let novelCode, let match = preferred(privateTerms[key(novelCode)] ?? []) {
            return match
        }
        return preferred(publicTerms)
    }

    func glossaryMap(for novelCode: String) -> [String: String] {
        var result: [String: String] = [:]
        for term in publicTerms where isUsable(term) {
            result[term.source] = term.target
        }
        // A book-specific entry intentionally overrides a shared entry.
        for term in (privateTerms[key(novelCode)] ?? []) where isUsable(term) {
            result[term.source] = term.target
        }
        return result
    }

    /// Applies terminology discovered by the translation agent. Existing
    /// enabled targets always win. The agent only fills empty private entries
    /// and otherwise creates book-private terms; it never edits the public
    /// glossary or overrides a disabled term.
    @discardableResult
    func mergeAgentTerms(_ suggestions: [GlossarySuggestion],
                         novelCode: String) -> (added: Int, updated: Int) {
        let code = key(novelCode)
        _ = deduplicatePrivateTerms(for: code)
        let applicable = publicTerms + (privateTerms[code] ?? [])
        var seen = Set<String>()
        var added = 0
        var updated = 0
        var dirty = false

        for suggestion in suggestions {
            let source = suggestion.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = suggestion.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty, !target.isEmpty,
                  !TranslationPlanner.isCorruptTermTarget(target) else { continue }
            let sourceKey = normalizedSource(source)
            guard seen.insert(sourceKey).inserted else { continue }

            let matches = applicable.filter { normalizedSource($0.source) == sourceKey }
            if matches.contains(where: { $0.isEnabled && !$0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }
            if matches.contains(where: { $0.novelCode != nil && !$0.isEnabled }) {
                // Respect a deliberately disabled private entry.
                continue
            }
            if var list = privateTerms[code],
               let index = list.firstIndex(where: {
                   normalizedSource($0.source) == sourceKey
                       && $0.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
               }),
               list[index].isEnabled {
                list[index].target = target
                let note = suggestion.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty { list[index].note = note }
                list[index].updatedAt = .now
                privateTerms[code] = list
                updated += 1
                dirty = true
                continue
            }

            let note = suggestion.note.isEmpty ? "翻译智能体补全" : "翻译智能体：\(suggestion.note)"
            let term = GlossaryTerm(
                novelCode: code,
                source: source,
                target: target,
                note: note,
                origin: .automatic
            )
            privateTerms[code, default: []].append(term)
            added += 1
            dirty = true
        }
        if dirty {
            _ = deduplicatePrivateTerms(for: code)
            scheduleSave()
        }
        return (added, updated)
    }

    func duplicateCount(novelCode: String?) -> Int {
        let terms = novelCode.map { privateTerms[key($0)] ?? [] } ?? publicTerms
        return Dictionary(grouping: terms, by: { normalizedSource($0.source) })
            .filter { $0.value.count > 1 }
            .count
    }

    var privateBookCount: Int {
        privateTerms.values.filter { !$0.isEmpty }.count
    }

    var privateCodes: [String] {
        privateTerms.filter { !$0.value.isEmpty }.keys.sorted()
    }

    func privateGlossarySize(code: String) -> Int64 {
        JSONFile.size(of: privateDirectory.appendingPathComponent("\(key(code)).json"))
    }

    func removePrivateGlossary(code: String) throws {
        let code = key(code)
        guard privateTerms[code] != nil else { return }
        let filename = "\(code).json"
        let url = privateDirectory.appendingPathComponent(filename)
        // Delete on disk first: the old order dropped the terms from memory even
        // when the unlink failed, so the UI said "failed" while the data was gone
        // and the next save sweep tried to delete the file again.
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        privateTerms.removeValue(forKey: code)
        managedPrivateFiles.remove(filename)
        saveNow()
    }

    var allTermCount: Int {
        publicTerms.count + privateTerms.values.reduce(0) { $0 + $1.count }
    }

    // MARK: Writes

    func add(_ term: GlossaryTerm) {
        var term = normalized(term)
        term.createdAt = .now
        term.updatedAt = .now
        if let code = term.novelCode {
            let normalizedCode = key(code)
            privateTerms[normalizedCode, default: []].append(term)
            _ = deduplicatePrivateTerms(for: normalizedCode)
        } else {
            publicTerms.append(term)
        }
        scheduleSave()
    }

    func update(_ term: GlossaryTerm) {
        guard let old = locate(term.id) else { return }
        var updated = normalized(term)
        updated.id = old.term.id
        updated.createdAt = old.term.createdAt
        updated.updatedAt = .now

        remove(old.term)
        if let code = updated.novelCode {
            let normalizedCode = key(code)
            privateTerms[normalizedCode, default: []].append(updated)
            _ = deduplicatePrivateTerms(for: normalizedCode)
        } else {
            publicTerms.append(updated)
        }
        scheduleSave()
    }

    func delete(_ id: UUID) {
        guard let old = locate(id) else { return }
        remove(old.term)
        scheduleSave()
    }

    func delete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var removed = false
        publicTerms.removeAll { term in
            let hit = ids.contains(term.id)
            removed = removed || hit
            return hit
        }
        for code in Array(privateTerms.keys) {
            let before = privateTerms[code]?.count ?? 0
            privateTerms[code]?.removeAll { ids.contains($0.id) }
            if (privateTerms[code]?.count ?? 0) != before { removed = true }
            if privateTerms[code]?.isEmpty == true {
                privateTerms.removeValue(forKey: code)
            }
        }
        if removed { scheduleSave() }
    }

    func toggle(_ id: UUID) {
        guard let location = locate(id) else { return }
        var term = location.term
        term.isEnabled.toggle()
        term.updatedAt = .now
        replace(term, in: location)
        scheduleSave()
    }

    @discardableResult
    func addSuggestions(_ suggestions: [GlossarySuggestion],
                        novelCode: String?,
                        origin: GlossaryOrigin = .automatic) -> Int {
        let bookCode = novelCode.map(key)
        if let bookCode { _ = deduplicatePrivateTerms(for: bookCode) }
        // Include the public glossary as well: the heuristic extractor mostly
        // finds the words the public glossary already curates (魔王/勇者/冒険者),
        // and ignoring them created shadowing duplicates that showed as "重复".
        let existingTerms = (bookCode.flatMap { privateTerms[$0] } ?? []) + publicTerms
        var existing = Set(existingTerms.map { normalizedSource($0.source) })
        var added = 0
        for suggestion in suggestions where suggestion.included {
            let source = suggestion.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { continue }
            let duplicateKey = normalizedSource(source)
            guard existing.insert(duplicateKey).inserted else { continue }
            let term = GlossaryTerm(
                novelCode: bookCode,
                source: source,
                target: suggestion.target,
                note: suggestion.note,
                origin: origin
            )
            if let bookCode {
                privateTerms[bookCode, default: []].append(term)
            } else {
                publicTerms.append(term)
            }
            added += 1
        }
        if let bookCode { _ = deduplicatePrivateTerms(for: bookCode) }
        if added > 0 { scheduleSave() }
        return added
    }

    // MARK: Persistence

    /// Writes the glossaries to disk.
    ///
    /// - Parameter changedPrivateCode: When only one book's glossary changed, pass
    ///   its key to write just that file. Rewriting every private glossary on every
    ///   save happened on the main actor once per translated chapter and the cost
    ///   grows with the library.
    func saveNow(changedPrivateCode: String? = nil) {
        let publicFile = GlossaryFile(version: 2, terms: publicTerms)
        var firstFailure: Error?

        do {
            try JSONFile.save(publicFile, to: publicURL)
        } catch {
            firstFailure = error
        }

        var liveFiles = Set<String>()
        for (code, terms) in privateTerms where !terms.isEmpty {
            if let changedPrivateCode, code != changedPrivateCode { continue }
            let url = privateDirectory.appendingPathComponent("\(code).json")
            liveFiles.insert(url.lastPathComponent)
            managedPrivateFiles.insert(url.lastPathComponent)
            do {
                try JSONFile.save(GlossaryFile(version: 2, terms: terms), to: url)
            } catch {
                firstFailure = firstFailure ?? error
            }
        }

        // Removing empty files is only safe on a full flush: a targeted save has
        // an incomplete `liveFiles` and would delete other books' glossaries.
        if changedPrivateCode == nil,
           let contents = try? fileManager.contentsOfDirectory(
            at: privateDirectory,
            includingPropertiesForKeys: nil
        ) {
            for url in contents where url.pathExtension == "json" {
                let name = url.lastPathComponent
                guard managedPrivateFiles.contains(name),
                      !liveFiles.contains(name) else { continue }
                do {
                    try fileManager.removeItem(at: url)
                    managedPrivateFiles.remove(name)
                } catch {
                    firstFailure = firstFailure ?? error
                }
            }
        }

        if let firstFailure {
            AppErrorReporter.shared.report(
                firstFailure,
                context: "术语表保存失败",
                retry: { [weak self] in self?.saveNow() }
            )
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func loadStores() {
        let publicFile: GlossaryFile?
        do {
            publicFile = try JSONFile.loadChecked(GlossaryFile.self, from: publicURL)
        } catch {
            JSONFile.quarantine(publicURL)
            AppErrorReporter.shared.report(error, context: "公共术语表读取失败，已移开损坏文件")
            publicFile = nil
        }

        let privateFiles: [URL]
        var privateDirectoryReadFailed = false
        do {
            privateFiles = try fileManager.contentsOfDirectory(
                at: privateDirectory,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "json" }
        } catch {
            privateFiles = []
            privateDirectoryReadFailed = true
            AppErrorReporter.shared.report(error, context: "私有术语表目录读取失败")
        }
        managedPrivateFiles.formUnion(privateFiles.map(\.lastPathComponent))

        if publicFile == nil, privateFiles.isEmpty, let legacyURL {
            do {
                if let legacy = try JSONFile.loadChecked(GlossaryFile.self, from: legacyURL) {
                    publicTerms = legacy.terms.filter { $0.novelCode == nil }
                    for term in legacy.terms where term.novelCode != nil {
                        guard let code = term.novelCode else { continue }
                        var term = term
                        term.novelCode = key(code)
                        privateTerms[key(code), default: []].append(term)
                    }
                    saveNow()
                    let backup = legacyURL.deletingPathExtension().appendingPathExtension("migrated.json")
                    if !fileManager.fileExists(atPath: backup.path) {
                        do {
                            try fileManager.moveItem(at: legacyURL, to: backup)
                        } catch {
                            AppErrorReporter.shared.report(error, context: "旧术语表备份失败")
                        }
                    }
                    return
                }
            } catch {
                JSONFile.quarantine(legacyURL)
                AppErrorReporter.shared.report(error, context: "旧术语表读取失败，已移开损坏文件")
            }
        }

        if let publicFile {
            publicTerms = publicFile.terms.filter { $0.novelCode == nil }
        } else {
            publicTerms = []
        }

        if publicFile == nil, privateFiles.isEmpty, !privateDirectoryReadFailed {
            seedDefaultTerms()
            saveNow()
            return
        }

        for url in privateFiles {
            let file: GlossaryFile
            do {
                guard let loaded = try JSONFile.loadChecked(GlossaryFile.self, from: url) else { continue }
                file = loaded
            } catch {
                JSONFile.quarantine(url)
                managedPrivateFiles.remove(url.lastPathComponent)
                AppErrorReporter.shared.report(error, context: "私有术语表读取失败，已移开损坏文件")
                continue
            }
            let fileCode = key(url.deletingPathExtension().lastPathComponent)
            for term in file.terms {
                guard let code = term.novelCode ?? (fileCode.isEmpty ? nil : fileCode) else { continue }
                var term = term
                term.novelCode = key(code)
                privateTerms[key(code), default: []].append(term)
            }
        }
    }

    private func seedDefaultTerms() {
        let defaults: [(String, String, String)] = [
            ("魔王", "魔王", "作品世界中的魔王称号"),
            ("勇者", "勇者", "作品世界中的勇者称号"),
            ("異世界", "异世界", "作品分类与设定用语"),
            ("転生", "转生", "转生题材用语"),
            ("ステータス", "状态值", "RPG 面板属性"),
            ("スキル", "技能", "RPG 能力"),
            ("ダンジョン", "迷宫", "地下城"),
            ("ギルド", "公会", "冒险者组织"),
            ("冒険者", "冒险者", "职业称谓"),
            ("聖女", "圣女", "宗教/王权设定用语"),
        ]
        publicTerms = defaults.map {
            GlossaryTerm(novelCode: nil, source: $0.0, target: $0.1, note: $0.2, origin: .manual)
        }
    }

    // MARK: Helpers

    /// Entries written before the parser hardening may carry a leaked format
    /// label ("原词") or raw `|` separators as the target. They corrupt
    /// translations through glossary enforcement, so drop them once at load.
    @discardableResult
    private func sweepCorruptTerms() -> Bool {
        var removed = false
        let publicBefore = publicTerms.count
        publicTerms.removeAll { TranslationPlanner.isCorruptTermTarget($0.target) }
        removed = removed || publicTerms.count != publicBefore
        for code in Array(privateTerms.keys) {
            guard var terms = privateTerms[code] else { continue }
            let before = terms.count
            terms.removeAll { TranslationPlanner.isCorruptTermTarget($0.target) }
            if terms.count != before { removed = true }
            if terms.isEmpty {
                privateTerms.removeValue(forKey: code)
            } else {
                privateTerms[code] = terms
            }
        }
        return removed
    }

    private func isUsable(_ term: GlossaryTerm) -> Bool {
        term.isEnabled && !term.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Public key for a book's private glossary file. Exposed so callers that
    /// already know which book changed can save just that one file.
    func privateKey(for code: String) -> String {
        key(code)
    }

    private func key(_ code: String) -> String {
        AppFiles.safeCode(code)
    }

    @discardableResult
    private func deduplicatePrivateTerms(for code: String) -> Bool {
        guard let terms = privateTerms[code], terms.count > 1 else { return false }
        var result: [GlossaryTerm] = []
        var positions: [String: Int] = [:]

        func score(_ term: GlossaryTerm) -> Int {
            var value = term.isEnabled ? 1 : 0
            if !term.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                value += 2
            }
            return value
        }

        for candidate in terms {
            let sourceKey = normalizedSource(candidate.source)
            guard let position = positions[sourceKey] else {
                positions[sourceKey] = result.count
                result.append(candidate)
                continue
            }

            let current = result[position]
            let preferred: (winner: GlossaryTerm, loser: GlossaryTerm)
            if score(candidate) > score(current) {
                preferred = (candidate, current)
            } else {
                preferred = (current, candidate)
            }

            var winner = preferred.winner
            winner.source = winner.source
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if winner.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                winner.target = preferred.loser.target
            }
            if winner.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                winner.note = preferred.loser.note
            }
            winner.createdAt = min(winner.createdAt, preferred.loser.createdAt)
            winner.updatedAt = max(winner.updatedAt, preferred.loser.updatedAt)
            result[position] = winner
        }

        guard result != terms else { return false }
        privateTerms[code] = result
        return true
    }

    private func normalizedSource(_ source: String) -> String {
        source
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private func normalized(_ term: GlossaryTerm) -> GlossaryTerm {
        var term = term
        term.source = term.source
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        term.target = term.target.trimmingCharacters(in: .whitespacesAndNewlines)
        term.note = term.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let code = term.novelCode {
            term.novelCode = key(code)
        }
        return term
    }

    private func locate(_ id: UUID) -> (term: GlossaryTerm, isPublic: Bool, code: String?)? {
        if let term = publicTerms.first(where: { $0.id == id }) {
            return (term, true, nil)
        }
        for (code, terms) in privateTerms {
            if let term = terms.first(where: { $0.id == id }) {
                return (term, false, code)
            }
        }
        return nil
    }

    private func remove(_ term: GlossaryTerm) {
        if term.novelCode == nil {
            publicTerms.removeAll { $0.id == term.id }
        } else if let novelCode = term.novelCode {
            let code = key(novelCode)
            privateTerms[code]?.removeAll { $0.id == term.id }
            if privateTerms[code]?.isEmpty == true {
                privateTerms.removeValue(forKey: code)
            }
        }
    }

    private func replace(_ term: GlossaryTerm,
                         in location: (term: GlossaryTerm, isPublic: Bool, code: String?)) {
        if location.isPublic {
            if let index = publicTerms.firstIndex(where: { $0.id == term.id }) {
                publicTerms[index] = term
            }
        } else if let code = location.code,
                  let index = privateTerms[code]?.firstIndex(where: { $0.id == term.id }) {
            privateTerms[code]?[index] = term
        }
    }
}
