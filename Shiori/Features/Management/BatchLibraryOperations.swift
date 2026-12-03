import Foundation
import Observation

/// Which chapters a translation run should cover.
///
/// The batch screen always uses `.all` ("全部翻译"); the narrower scopes exist for
/// translating a chosen slice of a single work from its detail page.
enum BatchTranslationScope: String, CaseIterable, Identifiable {
    case cached
    case firstThree
    case firstFive
    case firstTen
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cached: "已缓存章节"
        case .firstThree: "前 3 话"
        case .firstFive: "前 5 话"
        case .firstTen: "前 10 话"
        case .all: "全部章节"
        }
    }

    var explanation: String {
        switch self {
        case .cached: "只处理已缓存且尚无译文的章节"
        case .firstThree, .firstFive, .firstTen: "从第 1 话开始，已有译文会跳过"
        case .all: "整本逐章翻译，已有译文会跳过"
        }
    }

    /// Number of leading chapters, or nil when the scope is not a prefix.
    var chapterLimit: Int? {
        switch self {
        case .cached, .all: nil
        case .firstThree: 3
        case .firstFive: 5
        case .firstTen: 10
        }
    }

    /// True when the scope is a leading slice of the table of contents.
    var isPrefix: Bool { chapterLimit != nil }
}

/// Runs shelf-wide batch work outside the view so progress survives list
/// updates and the sheet can show one consistent status area.
@MainActor
@Observable
final class BatchLibraryOperations {
    enum Kind: Equatable {
        case caching
        case translating
        case clearing
    }

    struct Notice: Identifiable {
        let id = UUID()
        var symbol: String
        var title: String
        var detail: String
        var isWarning: Bool
    }

    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var kind: Kind?
    private(set) var headline = ""
    private(set) var detail = ""
    private(set) var progress: Double = 0
    /// Chapter currently being processed by a chapter-selection run, for the
    /// reader capsule's "which chapter" line.
    private(set) var currentChapterIndex: Int?
    /// 1-based position of the chapter being processed inside this run.
    private(set) var currentStepIndex = 0
    /// Completed and expected step counts, for a compact "3 / 20 话" readout.
    var completedStepsCount: Int { completedSteps }
    var expectedStepsCount: Int { max(1, expectedSteps) }
    private(set) var notice: Notice?
    /// Incremented when a run finishes so the sheet can refresh local counts.
    private(set) var finishedRuns = 0

    /// Abort a batch run after this many consecutive per-chapter failures.
    /// Without it, an offline device repeats the full request timeout for every
    /// chapter while the sheet cannot be closed.
    static let maxConsecutiveFailures = 5

    private var task: Task<Void, Never>?
    private var completedSteps = 0
    private var expectedSteps = 1

    func dismissNotice() {
        notice = nil
    }

    /// Used for short, synchronous actions such as removing books from the
    /// shelf; their result should use the same notice area as long runs.
    func announce(_ notice: Notice) {
        guard !isRunning else { return }
        self.notice = notice
    }

    func cancel() {
        guard isRunning, !isCancelling else { return }
        isCancelling = true
        task?.cancel()
    }

    // MARK: - Caching

    func startCaching(_ books: [ShelfBook], app: AppEnvironment) {
        guard !isRunning, !books.isEmpty else { return }
        begin(.caching, headline: "准备缓存…")
        expectedSteps = max(1, books.reduce(0) { $0 + max(1, $1.novel.chapterCount) })
        task = Task { [weak self] in
            guard let self else { return }
            let notice = await self.performCaching(books, app: app)
            self.complete(notice)
        }
    }

    private func performCaching(_ books: [ShelfBook], app: AppEnvironment) async -> Notice {
        await app.chapterCache.beginBulkCaching()
        var cachedChapters = 0
        var newChapters = 0
        var failures = 0
        var failedBooks: [String] = []
        var firstFailure: String?
        var cancelled = false
        var abortedByFailures = false
        var consecutiveFailures = 0

        for book in books {
            if Task.isCancelled {
                cancelled = true
                break
            }
            headline = "缓存《\(book.novel.title)》"
            detail = "正在读取目录…"
            do {
                let loaded = try await app.repository.detail(for: book.novel)
                app.library.updateNovel(loaded.novel)
                let toc = loaded.toc
                var bookCached = 0
                for (offset, chapter) in toc.enumerated() {
                    if Task.isCancelled {
                        cancelled = true
                        break
                    }
                    if await app.chapterCache.has(code: book.novel.code, index: chapter.index) {
                        bookCached += 1
                        cachedChapters += 1
                    } else {
                        do {
                            _ = try await app.repository.chapterWithRetry(
                                novel: book.novel,
                                index: chapter.index,
                                fallbackTitle: chapter.title
                            )
                            bookCached += 1
                            cachedChapters += 1
                            newChapters += 1
                            consecutiveFailures = 0
                        } catch {
                            if error.isAppCancellation {
                                cancelled = true
                                break
                            }
                            failures += 1
                            consecutiveFailures += 1
                            if firstFailure == nil {
                                firstFailure = error.localizedDescription
                            }
                            // A systematic failure (offline, 403, 429) repeats the
                            // full request timeout for every chapter. Without a
                            // breaker this sheet stays blocked for hours.
                            if consecutiveFailures >= Self.maxConsecutiveFailures {
                                abortedByFailures = true
                                break
                            }
                        }
                    }
                    advanceProgress()
                    detail = "第 \(offset + 1) / \(toc.count) 话 · 已缓存 \(bookCached) 话"
                }

                // Only protect chapters the user actually asked to keep. A
                // cancelled or aborted run used to pin everything downloaded so
                // far, contradicting the confirmation copy ("完成后固定保留")
                // and costing storage with no unpin control.
                if !cancelled, !abortedByFailures {
                    let cached = Set(await app.chapterCache.cachedIndexes(code: book.novel.code))
                    await app.chapterCache.pin(
                        code: book.novel.code,
                        indexes: cached.intersection(Set(toc.map(\.index)))
                    )
                }
            } catch {
                if error.isAppCancellation || Task.isCancelled {
                    cancelled = true
                } else {
                    failedBooks.append(book.novel.title)
                    if firstFailure == nil {
                        firstFailure = error.localizedDescription
                    }
                    advanceProgress(by: max(1, book.novel.chapterCount))
                }
            }
            if cancelled || abortedByFailures { break }
        }

        if !Task.isCancelled {
            await app.chapterCache.trimAutomaticCache(force: true)
            for book in books {
                await app.chapterStatus.reloadCachedIndexes(book: book.novel.code)
            }
        }
        await app.chapterCache.endBulkCaching()

        if abortedByFailures {
            var text = "连续 \(Self.maxConsecutiveFailures) 章失败，通常是网络不可用或站点拒绝访问。"
            text += "本次已缓存 \(cachedChapters) 章，未固定保留。"
            if let firstFailure { text += "\n\(firstFailure)" }
            return Notice(
                symbol: "wifi.exclamationmark",
                title: "已停止缓存",
                detail: text,
                isWarning: true
            )
        }

        if cancelled {
            return Notice(
                symbol: "xmark.circle",
                title: "已取消缓存",
                detail: "本次已缓存 \(cachedChapters) 话，其中新增 \(newChapters) 话。",
                isWarning: true
            )
        }

        if failures > 0 || !failedBooks.isEmpty {
            var parts = ["\(cachedChapters) 话可用"]
            if newChapters > 0 { parts.append("新增 \(newChapters) 话") }
            if failures > 0 { parts.append("\(failures) 话失败") }
            if !failedBooks.isEmpty { parts.append("\(failedBooks.count) 本目录读取失败") }
            var text = parts.joined(separator: " · ") + "。"
            if !failedBooks.isEmpty {
                text += "失败：" + failedBooks.map { "《\($0)》" }.joined(separator: "、") + "。"
            }
            if let firstFailure {
                text += "\n\(firstFailure)"
            }
            return Notice(
                symbol: "exclamationmark.triangle",
                title: "缓存完成，但有失败",
                detail: text,
                isWarning: true
            )
        }

        let suffix = newChapters > 0 ? "，其中新增 \(newChapters) 话" : ""
        return Notice(
            symbol: "arrow.down.circle.fill",
            title: "缓存完成",
            detail: "\(books.count) 本 · \(cachedChapters) 话已固定保留\(suffix)。",
            isWarning: false
        )
    }

    // MARK: - Translation

    func startTranslating(_ books: [ShelfBook],
                          scope: BatchTranslationScope,
                          app: AppEnvironment) {
        guard !isRunning, !books.isEmpty else { return }
        begin(.translating, headline: "正在准备翻译…")
        task = Task { [weak self] in
            guard let self else { return }
            let expected = await self.translationExpectation(books, scope: scope, app: app)
            self.expectedSteps = max(1, expected)
            let notice = await self.performTranslating(books, scope: scope, app: app)
            self.complete(notice)
        }
    }

    private func translationExpectation(_ books: [ShelfBook],
                                        scope: BatchTranslationScope,
                                        app: AppEnvironment) async -> Int {
        switch scope {
        case .cached:
            var total = 0
            for book in books {
                total += await app.chapterCache.count(code: book.novel.code)
            }
            return total
        case .all:
            return books.reduce(0) { $0 + max(1, $1.novel.chapterCount) }
        case .firstThree, .firstFive, .firstTen:
            let limit = scope.chapterLimit ?? 3
            return books.reduce(0) { $0 + min(limit, max(1, $1.novel.chapterCount)) }
        }
    }

    private func performTranslating(_ books: [ShelfBook],
                                    scope: BatchTranslationScope,
                                    app: AppEnvironment) async -> Notice {
        guard app.modelStore.isInstalled else {
            return Notice(
                symbol: "cpu",
                title: "缺少翻译模型",
                detail: "请先在“设置 → 翻译模型”中安装本地模型。",
                isWarning: true
            )
        }
        let modelName = app.modelStore.model?.displayName ?? "Index-Translate-2B"
        var translated = 0
        var skipped = 0
        var failures = 0
        var failedBooks: [String] = []
        var firstFailure: String?
        var cancelled = false
        var abortedByFailures = false
        var consecutiveFailures = 0

        // Load the model once. `translateChapterWithAgent` calls `prepareModel()`
        // on every invocation, so a model that is installed but fails to load
        // used to be retried once per chapter, each attempt blocking.
        do {
            headline = "正在加载翻译模型…"
            detail = ""
            try await app.translation.prepareModel()
        } catch {
            return Notice(
                symbol: "cpu",
                title: "模型加载失败",
                detail: error.localizedDescription,
                isWarning: true
            )
        }

        for book in books {
            if Task.isCancelled {
                cancelled = true
                break
            }
            let language = app.bookTranslationSettings.language(for: book.novel.code)
            headline = "翻译《\(book.novel.title)》"
            detail = "正在准备章节…"
            do {
                let plan = try await translationPlan(
                    book: book,
                    scope: scope,
                    language: language,
                    app: app
                )
                skipped += plan.skipped
                advanceProgress(by: plan.skipped)
                if plan.targets.isEmpty { continue }

                for (offset, reference) in plan.targets.enumerated() {
                    if Task.isCancelled {
                        cancelled = true
                        break
                    }
                    detail = "待译 \(offset + 1) / \(plan.targets.count) 话 · 已翻译 \(translated) 话"
                    do {
                        let chapter = try await app.repository.chapter(
                            novel: book.novel,
                            index: reference.index,
                            fallbackTitle: reference.title
                        )
                        let result = try await app.translation.translateChapterWithAgent(
                            chapter: chapter,
                            novel: book.novel,
                            language: language,
                            glossaryStore: app.glossary,
                            pageCharacterBudget: 700,
                            modelName: modelName
                        )
                        try await app.translationStore.save(result)
                        app.chapterStatus.noteTranslationSaved(
                            book: book.novel.code,
                            index: result.chapterIndex,
                            language: language,
                            title: result.translatedTitle
                        )
                        translated += 1
                        consecutiveFailures = 0
                    } catch {
                        if Task.isCancelled
                            || error.isAppCancellation
                            || (error as? TranslationError) == .cancelled {
                            cancelled = true
                            break
                        }
                        failures += 1
                        consecutiveFailures += 1
                        if firstFailure == nil {
                            firstFailure = error.localizedDescription
                        }
                        if consecutiveFailures >= Self.maxConsecutiveFailures {
                            abortedByFailures = true
                            break
                        }
                    }
                    advanceProgress()
                }
            } catch {
                if error.isAppCancellation || Task.isCancelled {
                    cancelled = true
                } else {
                    failedBooks.append(book.novel.title)
                    if firstFailure == nil {
                        firstFailure = error.localizedDescription
                    }
                }
            }
            if cancelled || abortedByFailures { break }
        }

        if abortedByFailures {
            var text = "连续 \(Self.maxConsecutiveFailures) 章失败，已停止本次翻译。"
            text += "已翻译 \(translated) 话会保留。"
            if let firstFailure { text += "\n\(firstFailure)" }
            return Notice(
                symbol: "exclamationmark.triangle",
                title: "已停止翻译",
                detail: text,
                isWarning: true
            )
        }

        if cancelled {
            return Notice(
                symbol: "xmark.circle",
                title: "已取消翻译",
                detail: "已翻译 \(translated) 话 · 跳过 \(skipped) 话。已生成的译文会保留。",
                isWarning: true
            )
        }

        if failures > 0 || !failedBooks.isEmpty {
            var parts = ["已翻译 \(translated) 话", "跳过 \(skipped) 话"]
            if failures > 0 { parts.append("\(failures) 话失败") }
            if !failedBooks.isEmpty { parts.append("\(failedBooks.count) 本准备失败") }
            var text = parts.joined(separator: " · ") + "。"
            if !failedBooks.isEmpty {
                text += "失败：" + failedBooks.map { "《\($0)》" }.joined(separator: "、") + "。"
            }
            if let firstFailure {
                text += "\n\(firstFailure)"
            }
            return Notice(
                symbol: "exclamationmark.triangle",
                title: "翻译完成，但有失败",
                detail: text,
                isWarning: true
            )
        }

        if translated == 0 {
            if skipped > 0 {
                return Notice(
                    symbol: "checkmark.circle",
                    title: "无需翻译",
                    detail: "所选范围内已有译文，跳过 \(skipped) 话。",
                    isWarning: false
                )
            }
            let hint = scope == .cached
                ? "所选作品还没有缓存章节。请先缓存本作，或改选“前 3 话 / 全部章节”。"
                : "所选作品没有可翻译的章节。"
            return Notice(
                symbol: "tray",
                title: "没有可翻译的章节",
                detail: hint,
                isWarning: true
            )
        }

        return Notice(
            symbol: "character.bubble.fill",
            title: "翻译完成",
            detail: "已翻译 \(translated) 话，跳过已有译文 \(skipped) 话。",
            isWarning: false
        )
    }

    private struct TranslationPlan {
        var targets: [TOCChapter]
        var skipped: Int
    }

    private func translationPlan(book: ShelfBook,
                                 scope: BatchTranslationScope,
                                 language: TranslationLanguage,
                                 app: AppEnvironment) async throws -> TranslationPlan {
        try Task.checkCancellation()
        if scope == .cached {
            let indexes = await app.chapterCache.cachedIndexes(code: book.novel.code)
            var targets: [TOCChapter] = []
            var skipped = 0
            for index in indexes {
                try Task.checkCancellation()
                if await app.translationStore.has(
                    code: book.novel.code,
                    index: index,
                    language: language
                ) {
                    skipped += 1
                } else {
                    targets.append(TOCChapter(
                        index: index,
                        title: "第 \(index) 话",
                        updatedAt: nil,
                        group: nil
                    ))
                }
            }
            return TranslationPlan(targets: targets, skipped: skipped)
        }

        let loaded = try await app.repository.detail(for: book.novel)
        app.library.updateNovel(loaded.novel)
        // `.all` walks the whole table of contents; the prefix scopes stop early.
        let chapters = scope.chapterLimit.map { Array(loaded.toc.prefix($0)) } ?? loaded.toc
        var targets: [TOCChapter] = []
        var skipped = 0
        for chapter in chapters {
            try Task.checkCancellation()
            if await app.translationStore.has(
                code: book.novel.code,
                index: chapter.index,
                language: language
            ) {
                skipped += 1
            } else {
                targets.append(chapter)
            }
        }
        return TranslationPlan(targets: targets, skipped: skipped)
    }

    // MARK: - Explicit chapter selections

    /// Caches and pins a hand-picked run of chapters from one work. Batch
    /// management stays whole-book; this serves the selection UI on the book page
    /// and in the reader's table of contents.
    func startCaching(chapters: [TOCChapter], book: ShelfBook, app: AppEnvironment) {
        guard !isRunning, !chapters.isEmpty else { return }
        begin(.caching, headline: "正在缓存所选章节…")
        expectedSteps = max(1, chapters.count)
        task = Task { [weak self] in
            guard let self else { return }
            let notice = await self.performCachingSelection(chapters: chapters, book: book, app: app)
            self.complete(notice)
        }
    }

    func startTranslating(chapters: [TOCChapter], book: ShelfBook, app: AppEnvironment) {
        guard !isRunning, !chapters.isEmpty else { return }
        begin(.translating, headline: "正在翻译所选章节…")
        expectedSteps = max(1, chapters.count)
        task = Task { [weak self] in
            guard let self else { return }
            let notice = await self.performTranslatingSelection(chapters: chapters, book: book, app: app)
            self.complete(notice)
        }
    }

    private func performCachingSelection(chapters: [TOCChapter],
                                         book: ShelfBook,
                                         app: AppEnvironment) async -> Notice {
        await app.chapterCache.beginBulkCaching()
        var cached = 0
        var added = 0
        var failures = 0
        var firstFailure: String?
        var cancelled = false
        var consecutiveFailures = 0

        for (offset, chapter) in chapters.enumerated() {
            if Task.isCancelled {
                cancelled = true
                break
            }
            headline = "缓存《\(book.novel.title)》"
            // The real chapter number first: the capsule shows the same index, and
            // mixing it with a 1-based selection position read as a contradiction.
            detail = "第 \(chapter.index) 话 · \(offset + 1) / \(chapters.count) · 已缓存 \(cached) 话"
            currentChapterIndex = chapter.index
            currentStepIndex = offset + 1
            if await app.chapterCache.has(code: book.novel.code, index: chapter.index) {
                cached += 1
                consecutiveFailures = 0
            } else {
                do {
                    _ = try await app.repository.chapter(
                        novel: book.novel,
                        index: chapter.index,
                        fallbackTitle: chapter.title
                    )
                    cached += 1
                    added += 1
                    consecutiveFailures = 0
                } catch {
                    if error.isAppCancellation {
                        cancelled = true
                        break
                    }
                    failures += 1
                    consecutiveFailures += 1
                    if firstFailure == nil { firstFailure = error.localizedDescription }
                    if consecutiveFailures >= Self.maxConsecutiveFailures { break }
                }
            }
            advanceProgress()
        }

        if !cancelled, !Task.isCancelled {
            let requested = Set(chapters.map(\.index))
            let existing = Set(await app.chapterCache.cachedIndexes(code: book.novel.code))
            await app.chapterCache.pin(
                code: book.novel.code,
                indexes: existing.intersection(requested)
            )
            await app.chapterCache.trimAutomaticCache(force: true)
            await app.chapterStatus.reloadCachedIndexes(book: book.novel.code)
        }
        await app.chapterCache.endBulkCaching()

        if cancelled {
            return Notice(
                symbol: "xmark.circle",
                title: "已取消缓存",
                detail: "本次已缓存 \(cached) 话，其中新增 \(added) 话。",
                isWarning: true
            )
        }
        if failures > 0 {
            var text = "\(cached) / \(chapters.count) 话可用。"
            if let firstFailure { text += "\n\(firstFailure)" }
            return Notice(
                symbol: "exclamationmark.triangle",
                title: "部分章节缓存失败",
                detail: text,
                isWarning: true
            )
        }
        return Notice(
            symbol: "arrow.down.circle.fill",
            title: "缓存完成",
            detail: "《\(book.novel.title)》已固定保留 \(cached) 话，其中新增 \(added) 话。",
            isWarning: false
        )
    }

    private func performTranslatingSelection(chapters: [TOCChapter],
                                             book: ShelfBook,
                                             app: AppEnvironment) async -> Notice {
        guard app.modelStore.isInstalled else {
            return Notice(
                symbol: "cpu",
                title: "缺少翻译模型",
                detail: "请先在“设置 → 翻译模型”中安装本地模型。",
                isWarning: true
            )
        }
        let modelName = app.modelStore.model?.displayName ?? "Index-Translate-2B"
        let language = app.bookTranslationSettings.language(for: book.novel.code)
        var translated = 0
        var skipped = 0
        var failures = 0
        var firstFailure: String?
        var cancelled = false
        var consecutiveFailures = 0

        do {
            headline = "正在加载翻译模型…"
            detail = ""
            try await app.translation.prepareModel()
        } catch {
            return Notice(
                symbol: "cpu",
                title: "模型加载失败",
                detail: error.localizedDescription,
                isWarning: true
            )
        }

        for (offset, reference) in chapters.enumerated() {
            if Task.isCancelled {
                cancelled = true
                break
            }
            headline = "翻译《\(book.novel.title)》"
            detail = "第 \(reference.index) 话 · \(offset + 1) / \(chapters.count) · 已翻译 \(translated) 话"
            currentChapterIndex = reference.index
            currentStepIndex = offset + 1
            do {
                if await app.translationStore.has(
                    code: book.novel.code,
                    index: reference.index,
                    language: language
                ) {
                    skipped += 1
                    consecutiveFailures = 0
                } else {
                    let chapter = try await app.repository.chapter(
                        novel: book.novel,
                        index: reference.index,
                        fallbackTitle: reference.title
                    )
                    let result = try await app.translation.translateChapterWithAgent(
                        chapter: chapter,
                        novel: book.novel,
                        language: language,
                        glossaryStore: app.glossary,
                        pageCharacterBudget: 700,
                        modelName: modelName
                    )
                    try await app.translationStore.save(result)
                    app.chapterStatus.noteTranslationSaved(
                        book: book.novel.code,
                        index: result.chapterIndex,
                        language: language,
                        title: result.translatedTitle
                    )
                    translated += 1
                    consecutiveFailures = 0
                }
            } catch {
                if Task.isCancelled
                    || error.isAppCancellation
                    || (error as? TranslationError) == .cancelled {
                    cancelled = true
                    break
                }
                failures += 1
                consecutiveFailures += 1
                if firstFailure == nil { firstFailure = error.localizedDescription }
                if consecutiveFailures >= Self.maxConsecutiveFailures { break }
            }
            advanceProgress()
        }

        if cancelled {
            return Notice(
                symbol: "xmark.circle",
                title: "已取消翻译",
                detail: "已翻译 \(translated) 话 · 跳过 \(skipped) 话。已生成的译文会保留。",
                isWarning: true
            )
        }
        if failures > 0 {
            var text = "已翻译 \(translated) 话 · 跳过 \(skipped) 话 · \(failures) 话失败。"
            if let firstFailure { text += "\n\(firstFailure)" }
            return Notice(
                symbol: "exclamationmark.triangle",
                title: "部分章节翻译失败",
                detail: text,
                isWarning: true
            )
        }
        if translated == 0 {
            return Notice(
                symbol: "checkmark.circle",
                title: "无需翻译",
                detail: "所选 \(chapters.count) 话都已有译文。",
                isWarning: false
            )
        }
        return Notice(
            symbol: "character.bubble.fill",
            title: "翻译完成",
            detail: "《\(book.novel.title)》已翻译 \(translated) 话，跳过 \(skipped) 话。",
            isWarning: false
        )
    }

    // MARK: - Clearing

    func clearCaches(_ books: [ShelfBook], app: AppEnvironment) {
        guard !isRunning, !books.isEmpty else { return }
        begin(.clearing, headline: "正在清除缓存…")
        expectedSteps = max(1, books.count)
        task = Task { [weak self] in
            guard let self else { return }
            var cleared = 0
            var failures = 0
            var failedBooks: [String] = []
            var firstFailure: String?

            for book in books {
                if Task.isCancelled { break }
                self.headline = "清除《\(book.novel.title)》缓存"
                var failed = false
                do {
                    try await app.chapterCache.removeBook(code: book.novel.code)
                } catch {
                    failed = true
                    if firstFailure == nil { firstFailure = error.localizedDescription }
                }
                do {
                    try await app.translationStore.removeBook(code: book.novel.code)
                } catch {
                    failed = true
                    if firstFailure == nil { firstFailure = error.localizedDescription }
                }
                if failed {
                    failures += 1
                    failedBooks.append(book.novel.title)
                } else {
                    app.chapterStatus.forget(book: book.novel.code)
                    cleared += 1
                }
                self.advanceProgress()
            }

            let cancelled = Task.isCancelled
            let notice: Notice
            if cancelled {
                notice = Notice(
                    symbol: "xmark.circle",
                    title: "已取消清除",
                    detail: "已清除 \(cleared) 本作品的缓存。",
                    isWarning: true
                )
            } else if failures > 0 {
                var text = "\(cleared) 本已清除 · \(failures) 本失败。"
                text += "失败：" + failedBooks.map { "《\($0)》" }.joined(separator: "、") + "。"
                if let firstFailure {
                    text += "\n\(firstFailure)"
                }
                notice = Notice(
                    symbol: "exclamationmark.triangle",
                    title: "部分缓存未能清除",
                    detail: text,
                    isWarning: true
                )
            } else {
                notice = Notice(
                    symbol: "trash",
                    title: "缓存已清除",
                    detail: "\(cleared) 本作品的章节缓存与译文已移除，书架与术语保留。",
                    isWarning: false
                )
            }
            self.complete(notice)
        }
    }

    // MARK: - Lifecycle

    private func begin(_ kind: Kind, headline: String) {
        isRunning = true
        isCancelling = false
        self.kind = kind
        self.headline = headline
        detail = ""
        progress = 0
        completedSteps = 0
        expectedSteps = 1
        currentChapterIndex = nil
        currentStepIndex = 0
        notice = nil
    }

    private func advanceProgress(by count: Int = 1) {
        completedSteps += max(0, count)
        progress = min(1, Double(completedSteps) / Double(max(1, expectedSteps)))
    }

    private func complete(_ notice: Notice) {
        self.notice = notice
        isRunning = false
        isCancelling = false
        kind = nil
        headline = ""
        detail = ""
        progress = 1
        task = nil
        finishedRuns += 1
    }
}
