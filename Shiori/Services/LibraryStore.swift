import Foundation
import Observation

@MainActor
@Observable
final class LibraryStore {
    private(set) var books: [ShelfBook] = []
    private var saveTask: Task<Void, Never>?
    /// Set when the on-disk library could not be read and no safe backup could
    /// be made. Writing in that state would overwrite the only copy with an
    /// empty shelf, so saving is refused until a reload succeeds.
    private var saveBlocked = false
    private let url: URL

    struct LibraryFile: Codable {
        var version: Int
        var books: [ShelfBook]
    }

    init(url: URL = AppFiles.library) {
        self.url = url
        do {
            if let file = try JSONFile.loadChecked(LibraryFile.self, from: url) {
                books = file.books
            }
        } catch {
            handleLoadFailure(error)
        }
    }

    /// Re-reads the library from disk. Used by the retry offered when the first
    /// read failed, and it is the only thing that clears `saveBlocked`.
    func reloadFromDisk() {
        do {
            if let file = try JSONFile.loadChecked(LibraryFile.self, from: url) {
                books = file.books
            }
            saveBlocked = false
        } catch {
            handleLoadFailure(error)
        }
    }

    private func handleLoadFailure(_ error: Error) {
        var isDecodeFailure = false
        if let fileError = error as? JSONFileError, case .decodeFailed = fileError {
            isDecodeFailure = true
        }

        guard isDecodeFailure else {
            // A transient read failure (locked device, I/O error) is not
            // corruption. Keep the file, keep the shelf empty, and stop saving.
            saveBlocked = true
            AppErrorReporter.shared.report(
                error,
                context: "书架读取失败，已暂停保存以免覆盖原有数据",
                retry: { [weak self] in self?.reloadFromDisk() }
            )
            return
        }

        guard let backup = JSONFile.quarantine(url) else {
            // The damaged file is still in place; writing would destroy it.
            saveBlocked = true
            AppErrorReporter.shared.report(
                error,
                context: "书架文件损坏且无法备份，已暂停保存以免覆盖",
                retry: { [weak self] in self?.reloadFromDisk() }
            )
            return
        }

        AppErrorReporter.shared.report(
            error,
            context: "书架文件损坏，已备份为 \(backup.lastPathComponent)"
        )
    }

    var count: Int { books.count }
    var readingCount: Int { books.filter { $0.status == .reading }.count }
    var completedCount: Int { books.filter { $0.status == .completed }.count }

    var continueReading: ShelfBook? {
        books
            .filter { $0.lastOpenedAt != nil && $0.status != .completed }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            .first
    }

    var pinned: [ShelfBook] {
        books.filter(\.isPinned).sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
    }

    func book(code: String) -> ShelfBook? {
        books.first { $0.novel.code.uppercased() == code.uppercased() }
    }

    func contains(_ code: String) -> Bool {
        book(code: code) != nil
    }

    @discardableResult
    func add(_ novel: Novel, status: ReadingStatus = .planned) -> ShelfBook {
        if let existing = book(code: novel.code) {
            return existing
        }
        let shelf = ShelfBook.new(novel, status: status)
        books.append(shelf)
        scheduleSave()
        return shelf
    }

    @discardableResult
    func addIfNeeded(_ novel: Novel) -> ShelfBook {
        if let existing = book(code: novel.code) {
            return existing
        }
        return add(novel, status: .reading)
    }

    func remove(code: String) {
        books.removeAll { $0.novel.code.uppercased() == code.uppercased() }
        scheduleSave()
    }

    func updateNovel(_ novel: Novel) {
        guard let index = books.firstIndex(where: { $0.novel.code == novel.code }) else { return }
        var merged = novel
        // Fresh API metadata never contains a title translation; keep the
        // independent field until a new one is generated for another language.
        if merged.translatedTitle == nil {
            merged.translatedTitle = books[index].novel.translatedTitle
            merged.translatedTitleLanguage = books[index].novel.translatedTitleLanguage
        }
        books[index].novel = merged
        scheduleSave()
    }

    func setTranslatedTitle(_ title: String,
                            language: TranslationLanguage,
                            code: String) {
        guard let index = books.firstIndex(where: {
            $0.novel.code.uppercased() == code.uppercased()
        }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard books[index].novel.translatedTitle != trimmed
            || books[index].novel.translatedTitleLanguage != language else { return }
        books[index].novel.translatedTitle = trimmed
        books[index].novel.translatedTitleLanguage = language
        scheduleSave()
    }

    func setStatus(_ status: ReadingStatus, code: String) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].status = status
        if status == .completed {
            books[index].chapterProgress = 1
        }
        scheduleSave()
    }

    func togglePinned(code: String) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].isPinned.toggle()
        scheduleSave()
    }

    func setNote(_ note: String, code: String) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].note = note
        scheduleSave()
    }

    func markOpened(code: String) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].lastOpenedAt = .now
        if books[index].status == .planned {
            books[index].status = .reading
        }
        scheduleSave()
    }

    func updateProgress(code: String,
                        chapterIndex: Int,
                        pageIndex: Int,
                        pageCount: Int,
                        chapterTitle: String? = nil) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].lastChapterIndex = max(1, chapterIndex)
        books[index].lastPageIndex = max(0, pageIndex)
        books[index].lastPageCount = max(0, pageCount)
        books[index].chapterProgress = pageCount > 0
            ? min(1, Double(pageIndex) / Double(pageCount))
            : 0
        books[index].lastOpenedAt = .now
        if books[index].status == .planned || books[index].status == .paused {
            books[index].status = .reading
        }
        if chapterIndex >= books[index].novel.chapterCount
            && pageCount > 0
            && pageIndex >= pageCount - 1
            && !books[index].novel.isShortStory {
            // Do not auto-complete here; reaching the final page is not the same as choosing "读完".
        }
        scheduleSave()
    }

    func resetProgress(code: String) {
        guard let index = books.firstIndex(where: { $0.novel.code == code }) else { return }
        books[index].lastChapterIndex = 1
        books[index].lastPageIndex = 0
        books[index].lastPageCount = 0
        books[index].chapterProgress = 0
        scheduleSave()
    }

    func sortedBooks(status: ReadingStatus? = nil,
                     sort: ShelfSort = .recent) -> [ShelfBook] {
        var result = books
        if let status { result = result.filter { $0.status == status } }
        switch sort {
        case .recent:
            result.sort {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt)
            }
        case .added:
            result.sort {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return $0.addedAt > $1.addedAt
            }
        case .title:
            result.sort {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return $0.novel.title.localizedStandardCompare($1.novel.title) == .orderedAscending
            }
        case .progress:
            result.sort {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return $0.progress > $1.progress
            }
        }
        return result
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard !saveBlocked else { return }
        let file = LibraryFile(version: 1, books: books)
        do {
            try JSONFile.save(file, to: url)
        } catch {
            AppErrorReporter.shared.report(
                error,
                context: "书架保存失败",
                retry: { [weak self] in self?.saveNow() }
            )
        }
    }
}

enum ShelfSort: String, CaseIterable, Identifiable {
    case recent
    case added
    case title
    case progress

    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: "最近阅读"
        case .added: "加入时间"
        case .title: "标题"
        case .progress: "阅读进度"
        }
    }
}
