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
    private(set) var translationError: String?
    private(set) var translationIsStale = false
    private(set) var currentChapterIndex: Int
    private(set) var pageCount = 0
    private(set) var currentPage = 0

    var readingMode: ReadingMode
    var translationLanguage: TranslationLanguage
    var desiredInitialPage: Int = 0

    private var progressTask: Task<Void, Never>?
    private var started = false

    init(request: ReaderRequest, app: AppEnvironment) {
        self.request = request
        self.app = app
        self.novel = request.novel
        self.currentChapterIndex = request.chapterIndex
        self.readingMode = request.initialMode
        self.desiredInitialPage = request.pageIndex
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

    var chapterGroupTitle: String? {
        currentTOC?.group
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

    var sourceText: String {
        chapter?.plainText ?? ""
    }

    var targetText: String {
        let target = translation?.paragraphs.map(\.target).filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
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

        do {
            let detail = try await app.repository.detail(for: novel)
            novel = detail.novel
            toc = detail.toc
            app.library.updateNovel(detail.novel)

            if !toc.contains(where: { $0.index == currentChapterIndex }) {
                currentChapterIndex = toc.first?.index ?? 1
            }
            desiredInitialPage = request.pageIndex
            await loadChapter(index: currentChapterIndex, initialPage: request.pageIndex, isInitial: true)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func retry() async {
        errorMessage = nil
        if toc.isEmpty {
            started = false
            await start()
        } else {
            await loadChapter(index: currentChapterIndex, initialPage: desiredInitialPage)
        }
    }

    func loadChapter(index: Int, initialPage: Int, isInitial: Bool = false) async {
        guard let entry = toc.first(where: { $0.index == index }) ?? toc.first else {
            errorMessage = "章节不存在。"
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
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
            isChapterLoading = false
        }
    }

    func nextChapter() async {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position + 1 < toc.count else { return }
        await loadChapter(index: toc[position + 1].index, initialPage: 0)
    }

    func previousChapter() async {
        guard let position = toc.firstIndex(where: { $0.index == currentChapterIndex }),
              position > 0 else { return }
        await loadChapter(index: toc[position - 1].index, initialPage: Int.max)
    }

    func jump(to chapterIndex: Int) async {
        await loadChapter(index: chapterIndex, initialPage: 0)
    }

    func setPageCount(_ count: Int) {
        pageCount = max(0, count)
        if desiredInitialPage == Int.max {
            currentPage = max(0, count - 1)
        } else {
            currentPage = min(max(0, desiredInitialPage), max(0, count - 1))
        }
        persistProgress(page: currentPage, count: pageCount)
    }

    func updateCurrentPage(_ page: Int, count: Int) {
        currentPage = max(0, page)
        pageCount = max(0, count)
        persistProgress(page: currentPage, count: pageCount)
    }

    func switchMode(_ mode: ReadingMode) {
        if mode != .original, translation == nil { return }
        readingMode = mode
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
            } catch {
                AppErrorReporter.shared.report(
                    error,
                    context: "译文已生成，但缓存保存失败",
                    retry: { [weak self] in
                        guard let self else { return }
                        Task {
                            do {
                                try await self.app.translationStore.save(result)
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
            if let added = result.autoGlossaryAdded, added > 0 {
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

    func deleteTranslation() {
        guard translation != nil else { return }
        Task {
            do {
                try await app.translationStore.remove(
                    code: novel.code,
                    index: currentChapterIndex,
                    language: translationLanguage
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

    private func loadCachedTranslation(for chapter: Chapter) async {
        let cached = await app.translationStore.load(
            code: novel.code,
            index: chapter.index,
            language: translationLanguage
        )
        translation = cached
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
