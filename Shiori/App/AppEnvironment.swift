import Foundation
import Observation
import SwiftUI

struct ToastMessage: Identifiable, Equatable {
    var id = UUID()
    var text: String
    var symbol: String = "checkmark.circle.fill"
}

struct PendingRoute: Identifiable, Equatable {
    let id = UUID()
    let route: AppRoute
}

@MainActor
@Observable
final class AppEnvironment {
    let api: NarouAPIClient
    let web: SyosetuWebClient
    let chapterCache: ChapterCache
    let translationStore: TranslationStore
    /// One shared answer to "is this chapter cached / translated?", read by both
    /// the work page TOC and the reader's TOC drawer.
    let chapterStatus: ChapterStatusStore
    let repository: NovelRepository
    let library: LibraryStore
    let glossary: GlossaryStore
    let bookTranslationSettings: BookTranslationSettings
    let modelStore: ModelStore
    let translation: TranslationCoordinator
    let searchHistory: SearchHistoryStore
    let icons: AppIconController

    var selectedSection: AppSection = .home
    /// Set by a command-menu shortcut, which cannot read the view's size class.
    /// RootView consumes it with the current shell.
    var commandSection: AppSection?
    /// Bumped by ⌘R and by the macOS masthead refresh button. Feed pages watch
    /// it and reload with `force: true`.
    var feedRefreshToken = 0
    /// A top-level destination that the compact shell should push onto the
    /// active tab. One-shot: the active SectionNavigation consumes and clears it.
    var pendingRoute: PendingRoute?
    var readerRequest: ReaderRequest?
    var searchIntent: SearchIntent?
    var toast: ToastMessage?

    init() {
        AppFiles.prepareStorage()
        let api = NarouAPIClient()
        let web = SyosetuWebClient()
        let cache = ChapterCache()
        let translations = TranslationStore()
        self.api = api
        self.web = web
        self.chapterCache = cache
        self.translationStore = translations
        self.chapterStatus = ChapterStatusStore(cache: cache, translations: translations)
        self.repository = NovelRepository(
            api: api,
            web: web,
            cache: cache,
            status: chapterStatus
        )
        self.library = LibraryStore()
        self.glossary = GlossaryStore()
        self.bookTranslationSettings = BookTranslationSettings()
        let models = ModelStore()
        self.modelStore = models
        self.translation = TranslationCoordinator(modelStore: models, translationStore: translations)
        self.searchHistory = SearchHistoryStore()
        self.icons = AppIconController()

        Task {
            await cache.trimAutomaticCache()
            await translations.trimAutomaticCache()
        }
    }

    /// The single entry point for top-level destinations.
    ///
    /// Split shells select the sidebar section, so the highlight and content
    /// always agree. Compact shells keep the five-tab model: tab destinations
    /// select the tab, while tools such as settings and rankings are pushed
    /// into the active tab.
    func open(_ section: AppSection, in shell: ShellKind) {
        switch shell {
        case .split:
            selectedSection = section
        case .tabs:
            if AppSection.phoneTabs.contains(section) {
                selectedSection = section
            } else if let route = AppRoute(section: section) {
                pendingRoute = PendingRoute(route: route)
            }
        }
    }

    /// Ask the shell to open a section from a command-menu shortcut.
    func request(_ section: AppSection) {
        commandSection = section
    }

    func requestFeedRefresh() {
        feedRefreshToken &+= 1
    }

    func openReader(novel: Novel,
                    chapterIndex: Int? = nil,
                    pageIndex: Int = 0,
                    mode: ReadingMode = .original,
                    targetLanguage: TranslationLanguage? = nil) {
        let shelf = library.addIfNeeded(novel)
        let chapter = chapterIndex ?? max(1, shelf.lastChapterIndex)
        let page = chapterIndex == nil ? max(0, shelf.lastPageIndex) : pageIndex
        // Only a resume carries a fractional position; an explicit chapter jump
        // starts where the caller asked.
        let progress = chapterIndex == nil ? shelf.chapterProgress : nil
        let savedCount = chapterIndex == nil ? shelf.lastPageCount : nil
        readerRequest = ReaderRequest(
            novel: shelf.novel,
            chapterIndex: chapter,
            pageIndex: page,
            pageProgress: progress,
            savedPageCount: savedCount,
            initialMode: mode,
            targetLanguage: targetLanguage
                ?? bookTranslationSettings.language(for: novel.code)
        )
    }

    func continueReading(_ book: ShelfBook, mode: ReadingMode = .original) {
        openReader(
            novel: book.novel,
            chapterIndex: max(1, book.lastChapterIndex),
            pageIndex: max(0, book.lastPageIndex),
            mode: mode
        )
    }

    func openSearch(query: String = "", genre: BigGenre? = nil) {
        searchIntent = SearchIntent(query: query, bigGenre: genre)
        selectedSection = .search
    }

    func showToast(_ text: String, symbol: String = "checkmark.circle.fill") {
        toast = ToastMessage(text: text, symbol: symbol)
    }

    /// Best-effort book title translation, generated after a chapter's
    /// glossary has been resolved. Missing/failed titles must not block reading.
    func ensureTranslatedNovelTitle(for novel: Novel,
                                    language: TranslationLanguage,
                                    glossary: [String: String],
                                    isPrefetch: Bool = false) async {
        guard modelStore.isInstalled,
              library.book(code: novel.code)?.novel.translatedTitle(for: language) == nil else {
            return
        }
        let modelName = modelStore.model?.displayName ?? "Index-Translate-2B"
        do {
            if let title = try await translation.translateNovelTitle(
                novel: novel,
                language: language,
                glossary: glossary,
                modelName: modelName,
                isPrefetch: isPrefetch
            ) {
                library.setTranslatedTitle(title, language: language, code: novel.code)
            }
        } catch {
            // A title is metadata, not reading content; keep the failure quiet.
        }
    }

    /// Removes a work from the shelf *and* drops its per-book preferences.
    /// Only Data Management used to prune `bookTranslationSettings`, so a work
    /// removed anywhere else silently inherited its old language when re-added.
    func removeFromShelf(code: String) {
        library.remove(code: code)
        bookTranslationSettings.remove(for: code)
    }

    func addToShelf(_ novel: Novel, status: ReadingStatus = .planned) {
        if library.contains(novel.code) {
            showToast("已在书架中", symbol: "books.vertical.fill")
        } else {
            library.add(novel, status: status)
            showToast("已加入书架", symbol: "books.vertical.fill")
        }
        // A shelf entry must not be only a row in library.json: cache the work
        // metadata now and warm the TOC so the work page and reader can open
        // offline. The add action itself stays instant; this runs in the
        // background and fails quietly when the network is unavailable.
        Task {
            await chapterCache.saveMetadata(novel)
            if await repository.cachedDetail(for: novel) == nil {
                _ = try? await repository.detail(for: novel)
            }
        }
    }
}

@MainActor
@Observable
final class SearchHistoryStore {
    private(set) var queries: [String] = []
    private let key = "shiori.search.history"

    init() {
        queries = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func record(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queries.removeAll { $0 == trimmed }
        queries.insert(trimmed, at: 0)
        if queries.count > 8 { queries = Array(queries.prefix(8)) }
        UserDefaults.standard.set(queries, forKey: key)
    }

    func remove(_ query: String) {
        queries.removeAll { $0 == query }
        UserDefaults.standard.set(queries, forKey: key)
    }

    func clear() {
        queries = []
        UserDefaults.standard.removeObject(forKey: key)
    }
}
