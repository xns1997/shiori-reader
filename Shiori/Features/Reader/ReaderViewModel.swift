import Foundation
import Observation

@MainActor
@Observable
final class ReaderViewModel {
    let request: ReaderRequest
    private let app: AppEnvironment

    private(set) var novel: Novel
    private(set) var toc: [TOCChapter] = []
    private(set) var chapter: Chapter?
    private(set) var translation: ChapterTranslation?
    private(set) var isLoading = true
    private(set) var isChapterLoading = false
    private(set) var errorMessage: String?
    /// Chapter a failed load was targeting. Retry must re-request *this* one:
    /// reusing `currentChapterIndex` sent the retry to the chapter the user was
    /// already reading, so the failed advance was silently discarded.
    private(set) var failedChapterIndex: Int?
    private(set) var translationError: String?
    private(set) var translationIsStale = false
    private(set) var currentChapterIndex: Int
    private(set) var pageCount = 0
    private(set) var currentPage = 0
    /// The chapter a background prefetch is currently translating, if any.
    private(set) var prefetchTarget: Int?
    /// Whether the next chapter already has a cached translation.
    private(set) var nextChapterHasTranslation = false

    var readingMode: ReadingMode
    var translationLanguage: TranslationLanguage
    var desiredInitialPage: Int = 0
    /// Position the session was resumed from, used only when the layout produces
    /// a different page count than the one recorded on disk.
    private(set) var savedPageProgress: Double?
    private(set) var savedPageCount: Int?

    private var progressTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var prefetchedThisSession: Set<Int> = []
    /// The last mode the user actively chose. Arriving at a chapter without a
    /// cached translation falls back to the original text, and a completed
    /// prefetch restores this mode automatically.
    private var preferredMode: ReadingMode
    private var started = false

    init(request: ReaderRequest, app: AppEnvironment) {
        self.request = request
        self.app = app
        self.novel = request.novel
        self.currentChapterIndex = request.chapterIndex
        self.readingMode = request.initialMode
        self.preferredMode = request.initialMode
        self.desiredInitialPage = request.pageIndex
        self.savedPageProgress = request.pageProgress
        self.savedPageCount = request.savedPageCount
        self.translationLanguage = request.targetLanguage
    }

    var chapterGroups: [ChapterGroup] {
        NovelDetail(novel: novel, toc: toc).groups
    }

    var currentTOC: TOCChapter? {
        toc.first { $0.index == currentChapterIndex }
    }

    var chapterHeadingTitle: String? {
        ChapterTitleResolver.displayTitle(
            loaded: chapter?.title ?? "",
            toc: currentTOC?.title,
            index: currentChapterIndex
        )
    }

    var chapterTitle: String {
        chapterHeadingTitle ?? "第 \(currentChapterIndex) 话"
    }

    var translatedNovelTitle: String? {
        app.library.book(code: novel.code)?.novel.translatedTitle(for: translationLanguage)
    }

    /// Original in original mode; translated when the reader is showing a
    /// translated/bilingual view and a title is available.
    var displayNovelTitle: String {
        if readingMode != .original, let translatedNovelTitle { return translatedNovelTitle }
        return novel.title
    }

    func translatedChapterTitle(for index: Int) -> String? {
        if index == currentChapterIndex,
           let translation,
           translation.chapterIndex == index,
           let title = translation.translatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return app.chapterStatus.translatedTitle(
            index,
            book: novel.code,
            language: translationLanguage
        )
    }

    func displayChapterTitle(for index: Int, original: String) -> String {
        if readingMode != .original, let translated = translatedChapterTitle(for: index) {
            return translated
        }
        return original
    }

    var displayChapterTitle: String {
        displayChapterTitle(for: currentChapterIndex, original: chapterTitle)
    }

    var displayChapterHeadingTitle: String? {
        guard readingMode != .original, let translated = translatedChapterTitle(for: currentChapterIndex) else {
            return chapterHeadingTitle
        }
        return translated
    }

    var chapterGroupTitle: String? {
        currentTOC?.group
    }

    var nextChapterIndex: Int? {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else { return nil }
        return toc[position + 1].index
    }

    var previousChapterIndex: Int? {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position > 0 else { return nil }
        return toc[position - 1].index
    }

    var hasNextChapter: Bool {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }) else { return false }
        return position + 1 < toc.count
    }

    var hasPreviousChapter: Bool {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }) else { return false }
        return position > 0
    }

    var chapterFraction: Double {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }), !toc.isEmpty else { return 0 }
        return Double(position) / Double(max(1, toc.count))
    }

    var nextChapterTitle: String? {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else { return nil }
        return toc[position + 1].title
    }

    var previousChapterTitle: String? {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position > 0 else { return nil }
        return toc[position - 1].title
    }

    var sourceText: String {
        chapter?.plainText ?? ""
    }

    var targetText: String {
        guard let translation else { return sourceText }
        // Paragraphs the model never produced output for fall back to the source
        // line. Dropping them (the old behaviour) made untranslated passages look
        // continuous with the translation, so the reader could not tell.
        let target = translation.paragraphs
            .map { $0.target.isEmpty ? $0.source : $0.target }
            .joined(separator: "\n")
        return target.isEmpty ? sourceText : target
    }

    var isTranslationAvailable: Bool {
        translation != nil
    }

    var activeDisplayText: String {
        switch readingMode {
        case .original, .bilingual:
            sourceText
        case .translation:
            targetText
        }
    }

    func start() async {
        guard !started else { return }
        started = true
        isLoading = true
        errorMessage = nil
        app.library.markOpened(code: novel.code)

        if let cached = await app.repository.cachedDetail(for: novel) {
            // Open a cached book from disk immediately; refresh the metadata
            // and TOC in the background instead of holding a spinner.
            toc = cached.toc
            app.library.updateNovel(cached.novel)
            novel = app.library.book(code: cached.novel.code)?.novel ?? cached.novel
            if !toc.contains(where: { $0.index == currentChapterIndex }) {
                currentChapterIndex = toc.first?.index ?? 1
            }
            desiredInitialPage = request.pageIndex
            await loadChapter(
                index: currentChapterIndex,
                initialPage: request.pageIndex,
                isInitial: true
            )
            Task { await self.refreshDetailAfterCachedStart() }
        } else {
            do {
                let detail = try await app.repository.detail(for: novel)
                toc = detail.toc
                app.library.updateNovel(detail.novel)
                novel = app.library.book(code: detail.novel.code)?.novel ?? detail.novel

                if !toc.contains(where: { $0.index == currentChapterIndex }) {
                    currentChapterIndex = toc.first?.index ?? 1
                }
                desiredInitialPage = request.pageIndex
                await loadChapter(
                    index: currentChapterIndex,
                    initialPage: request.pageIndex,
                    isInitial: true
                )
            } catch {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
        Task { await app.chapterStatus.load(book: novel.code, language: translationLanguage) }
    }

    private func refreshDetailAfterCachedStart() async {
        do {
            let detail = try await app.repository.detail(for: novel)
            app.library.updateNovel(detail.novel)
            novel = app.library.book(code: detail.novel.code)?.novel ?? detail.novel
            toc = detail.toc
        } catch {
            // The on-disk TOC and cached chapters remain usable.
        }
    }

    func retry() async {
        errorMessage = nil
        if let failed = failedChapterIndex, !toc.isEmpty {
            failedChapterIndex = nil
            await loadChapter(index: failed, initialPage: desiredInitialPage)
            return
        }
        if toc.isEmpty {
            started = false
            await start()
        } else {
            await loadChapter(index: currentChapterIndex, initialPage: desiredInitialPage)
        }
    }

    func loadChapter(index: Int, initialPage: Int, isInitial: Bool = false) async {
        guard let entry = toc.first(where: { $0.index == index }) else {
            // Do not fall back to the first chapter: a stale index (the author
            // renumbered or removed chapters) must be visible to the reader
            // instead of silently teleporting them to the beginning.
            errorMessage = toc.isEmpty ? "目录为空，请刷新后重试。" : "章节不存在，请刷新目录后重试。"
            return
        }
        guard !isChapterLoading || isInitial else { return }
        isChapterLoading = true
        errorMessage = nil
        if !isInitial { isLoading = true }

        do {
            let loaded = try await app.repository.chapter(
                novel: novel,
                index: entry.index,
                fallbackTitle: entry.title
            )
            chapter = loaded
            currentChapterIndex = entry.index
            currentPage = 0
            pageCount = 0
            desiredInitialPage = initialPage
            await loadCachedTranslation(for: loaded)
            if translation == nil, readingMode != .original {
                readingMode = .original
            }
            isLoading = false
            isChapterLoading = false
            failedChapterIndex = nil
            app.library.updateProgress(
                code: novel.code,
                chapterIndex: entry.index,
                pageIndex: 0,
                pageCount: 0
            )

            if hasNextChapter,
               let next = toc.first(where: { $0.index == entry.index + 1 }) {
                app.repository.prefetchChapter(novel: novel, index: next.index, fallbackTitle: next.title)
            }

            // A prefetch for a chapter the user just left behind is worthless;
            // one aimed at the current or upcoming chapter keeps running.
            if let target = prefetchTarget,
               target != entry.index,
               target != toc.first(where: { $0.index == entry.index + 1 })?.index {
                cancelPrefetch()
            }
            Task { await refreshNextChapterTranslationState() }
        } catch {
            errorMessage = error.localizedDescription
            failedChapterIndex = index
            isLoading = false
            isChapterLoading = false
        }
    }

    func nextChapter() async {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else { return }
        await loadChapter(index: toc[position + 1].index, initialPage: 0)
    }

    func previousChapter(atStart: Bool = false) async {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position > 0 else { return }
        await loadChapter(
            index: toc[position - 1].index,
            initialPage: atStart ? 0 : Int.max
        )
    }

    func jump(to chapterIndex: Int) async {
        await loadChapter(index: chapterIndex, initialPage: 0)
    }

    /// Called after every re-pagination with the page the layout actually landed
    /// on. The entry page (`desiredInitialPage`) must never be re-applied here:
    /// doing so rewrote the saved position back to wherever the chapter was
    /// opened whenever the font size changed, the device rotated, or a
    /// translation arrived.
    func setPageCount(_ count: Int, page: Int) {
        pageCount = max(0, count)
        currentPage = min(max(0, page), max(0, count - 1))
        persistProgress(page: currentPage, count: pageCount)
        maybePrefetchNextChapter(page: currentPage, count: pageCount)
    }

    func updateCurrentPage(_ page: Int, count: Int) {
        currentPage = max(0, page)
        pageCount = max(0, count)
        persistProgress(page: currentPage, count: pageCount)
        maybePrefetchNextChapter(page: currentPage, count: pageCount)
    }

    func switchMode(_ mode: ReadingMode) {
        if mode != .original, translation == nil { return }
        readingMode = mode
        preferredMode = mode
    }

    func translateCurrentChapter() async {
        guard let chapter else { return }
        translationError = nil
        let targetChapter = chapter.index
        let language = translationLanguage
        let modelName = app.modelStore.model?.displayName ?? "Index-Translate-2B"

        do {
            let result = try await app.translation.translateChapterWithAgent(
                chapter: chapter,
                novel: novel,
                language: language,
                glossaryStore: app.glossary,
                pageCharacterBudget: translationPageCharacterBudget(for: chapter),
                modelName: modelName
            )
            do {
                try await app.translationStore.save(result)
                app.chapterStatus.noteTranslationSaved(
                    book: novel.code,
                    index: result.chapterIndex,
                    language: language,
                    title: result.translatedTitle
                )
            } catch {
                AppErrorReporter.shared.report(
                    error,
                    context: "译文已生成，但缓存保存失败",
                    retry: { [weak self] in
                        guard let self else { return }
                        Task {
                            do {
                                try await self.app.translationStore.save(result)
                                self.app.chapterStatus.noteTranslationSaved(
                                    book: result.novelCode,
                                    index: result.chapterIndex,
                                    language: result.language,
                                    title: result.translatedTitle
                                )
                            } catch {
                                AppErrorReporter.shared.report(error, context: "译文缓存重试保存失败")
                            }
                        }
                    }
                )
            }
            if currentChapterIndex == targetChapter {
                translation = result
                translationIsStale = false
            }
            await app.ensureTranslatedNovelTitle(
                for: novel,
                language: language,
                glossary: result.glossarySnapshot
            )
            if let incomplete = result.incompleteParagraphs, incomplete > 0 {
                app.showToast("翻译完成 · \(incomplete) 段未译，可重译补齐", symbol: "exclamationmark.triangle.fill")
            } else if let added = result.autoGlossaryAdded, added > 0 {
                app.showToast("翻译完成，补充 \(added) 条私有术语", symbol: "character.book.closed.fill")
            } else {
                app.showToast("本章翻译完成", symbol: "character.bubble.fill")
            }
        } catch {
            if (error as? TranslationError) != .cancelled {
                translationError = error.localizedDescription
            }
        }
    }

    private func translationPageCharacterBudget(for chapter: Chapter) -> Int {
        guard pageCount > 0 else { return 700 }
        let perPage = chapter.plainText.count / max(1, pageCount)
        return max(500, min(900, perPage))
    }

    // MARK: - Next-chapter prefetch

    private var prefetchEnabled: Bool {
        UserDefaults.standard.object(forKey: "translation.prefetchEnabled") as? Bool ?? true
    }

    private var prefetchThresholdPages: Int {
        let value = UserDefaults.standard.integer(forKey: "translation.prefetchThresholdPages")
        return value > 0 ? value : 3
    }

    private var prefetchPausesOnLowPower: Bool {
        UserDefaults.standard.object(forKey: "translation.prefetchPauseOnLowPower") as? Bool ?? true
    }

    var showsPrefetchButton: Bool {
        UserDefaults.standard.object(forKey: "translation.showPrefetchButton") as? Bool ?? true
    }

    private func maybePrefetchNextChapter(page: Int, count: Int) {
        guard prefetchEnabled, preferredMode != .original, count > 0 else { return }
        guard count - 1 - page <= prefetchThresholdPages else { return }
        prefetchNextChapter(manual: false)
    }

    /// Translates the upcoming chapter into the cache ahead of time. A manual
    /// request ignores the page threshold and the low-power pause; automatic
    /// prefetch stays speculative and silent.
    func prefetchNextChapter(manual: Bool = false) {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else { return }
        let next = toc[position + 1]
        guard prefetchTarget != next.index, !prefetchedThisSession.contains(next.index) else { return }
        guard app.modelStore.isInstalled else {
            if manual { app.showToast("请先在设置中安装翻译模型", symbol: "cpu") }
            return
        }
        guard !app.translation.activity.isBusy else { return }
        if !manual {
            if prefetchPausesOnLowPower, ProcessInfo.processInfo.isLowPowerModeEnabled { return }
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal == .serious || thermal == .critical { return }
        }

        prefetchTask?.cancel()
        prefetchTarget = next.index
        let novel = self.novel
        let language = translationLanguage
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.prefetchTarget == next.index { self.prefetchTarget = nil }
            }
            do {
                let cached = await self.app.translationStore.load(
                    code: novel.code, index: next.index, language: language
                )
                if cached != nil {
                    self.app.chapterStatus.noteTranslationSaved(
                        book: novel.code,
                        index: next.index,
                        language: language,
                        title: cached?.translatedTitle
                    )
                    self.prefetchedThisSession.insert(next.index)
                    await self.refreshNextChapterTranslationState()
                    return
                }
                let chapter = try await self.app.repository.chapter(
                    novel: novel, index: next.index, fallbackTitle: next.title
                )
                try Task.checkCancellation()
                // A user-initiated translation may have started while the
                // chapter text was loading; never compete with it.
                guard !self.app.translation.activity.isBusy else { return }
                let modelName = self.app.modelStore.model?.displayName ?? "Index-Translate-2B"
                let result = try await self.app.translation.translateChapterWithAgent(
                    chapter: chapter,
                    novel: novel,
                    language: language,
                    glossaryStore: self.app.glossary,
                    pageCharacterBudget: 700,
                    modelName: modelName,
                    isPrefetch: true
                )
                try await self.app.translationStore.save(result)
                self.app.chapterStatus.noteTranslationSaved(
                    book: novel.code,
                    index: result.chapterIndex,
                    language: language,
                    title: result.translatedTitle
                )
                await self.app.ensureTranslatedNovelTitle(
                    for: novel,
                    language: language,
                    glossary: result.glossarySnapshot,
                    isPrefetch: true
                )
                self.prefetchedThisSession.insert(next.index)
                await self.refreshNextChapterTranslationState()
                if self.currentChapterIndex == next.index {
                    self.translation = result
                    self.translationIsStale = false
                    if self.readingMode == .original, self.preferredMode != .original {
                        self.readingMode = self.preferredMode
                        self.app.showToast("下一话译文已就绪", symbol: "character.bubble.fill")
                    }
                }
            } catch {
                // Prefetch is speculative: a failure only means the chapter is
                // translated on demand when the user actually arrives.
            }
        }
    }

    func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        if app.translation.isBusyWithPrefetch {
            app.translation.cancel()
        }
        prefetchTarget = nil
    }

    private func refreshNextChapterTranslationState() async {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else {
            nextChapterHasTranslation = false
            return
        }
        let next = toc[position + 1]
        nextChapterHasTranslation = await app.translationStore.load(
            code: novel.code, index: next.index, language: translationLanguage
        ) != nil
    }

    /// Explicit user request to translate (or retranslate) the open chapter.
    /// Moved here so the floating capsule can trigger it without the reader body
    /// carrying the whole flow.
    func requestTranslation() {
        if app.translation.activity.isBusy {
            guard app.translation.isBusyWithPrefetch else { return }
            cancelPrefetch()
        }
        guard app.modelStore.isInstalled else {
            app.showToast("请先在设置中安装翻译模型", symbol: "cpu")
            return
        }
        let hadTranslation = translation != nil
        Task { [weak self] in
            guard let self else { return }
            await self.translateCurrentChapter()
            guard self.translation != nil else { return }
            if !hadTranslation, self.readingMode == .original {
                self.switchMode(.translation)
            }
        }
    }

    func deleteTranslation() {
        guard translation != nil else { return }
        let index = currentChapterIndex
        let language = translationLanguage
        Task {
            do {
                try await app.translationStore.remove(
                    code: novel.code,
                    index: index,
                    language: language
                )
                app.chapterStatus.noteTranslationRemoved(
                    book: novel.code,
                    index: index,
                    language: language
                )
                translation = nil
                translationIsStale = false
                if readingMode != .original { readingMode = .original }
                app.showToast("已清除本章译文", symbol: "trash")
            } catch {
                AppErrorReporter.shared.report(error, context: "清除本章译文失败")
            }
        }
    }

    func refreshTranslationStaleness() {
        guard let translation, let chapter else {
            translationIsStale = false
            return
        }
        translationIsStale = translation.isStale(
            sourceText: chapter.plainText,
            glossary: app.glossary.glossaryMap(for: novel.code)
        )
    }

    /// Re-reads the current chapter's cached translation. Used when a range run
    /// started from the TOC drawer may have produced it while the reader is open.
    func reloadCurrentTranslation() async {
        guard let chapter else { return }
        await loadCachedTranslation(for: chapter)
        await refreshNextChapterTranslationState()
    }

    private func loadCachedTranslation(for chapter: Chapter) async {
        let cached = await app.translationStore.load(
            code: novel.code,
            index: chapter.index,
            language: translationLanguage
        )
        translation = cached
        if let cached {
            app.chapterStatus.noteTranslationSaved(
                book: novel.code,
                index: chapter.index,
                language: translationLanguage,
                title: cached.translatedTitle
            )
        }
        translationIsStale = cached?.isStale(
            sourceText: chapter.plainText,
            glossary: app.glossary.glossaryMap(for: novel.code)
        ) ?? false
    }

    func finish() {
        app.library.setStatus(.completed, code: novel.code)
    }

    func markOpened() {
        app.library.markOpened(code: novel.code)
    }

    private func persistProgress(page: Int, count: Int) {
        let chapter = currentChapterIndex
        let code = novel.code
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self?.app.library.updateProgress(
                code: code,
                chapterIndex: chapter,
                pageIndex: page,
                pageCount: count
            )
        }
    }
}
