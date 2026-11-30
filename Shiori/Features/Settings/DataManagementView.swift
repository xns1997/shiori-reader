import SwiftUI

struct DataManagementView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var books: [ManagedBook] = []
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var expandedBooks: Set<String> = []
    @State private var pending: PendingDeletion?

    private enum PendingDeletion: Identifiable {
        case book(ManagedBook)
        case bookTranslations(ManagedBook)
        case chapter(ManagedBook, ManagedChapter)
        case chapters(ManagedBook)
        case toc(ManagedBook)
        case glossary(ManagedBook)
        case allTranslations

        var id: String {
            switch self {
            case .book(let book): "book-\(book.code)"
            case .bookTranslations(let book): "translations-\(book.code)"
            case .chapter(let book, let chapter): "chapter-\(book.code)-\(chapter.index)"
            case .chapters(let book): "chapters-\(book.code)"
            case .toc(let book): "toc-\(book.code)"
            case .glossary(let book): "glossary-\(book.code)"
            case .allTranslations: "all-translations"
            }
        }

        var title: String {
            switch self {
            case .book: "删除这本书？"
            case .bookTranslations: "删除本书译文？"
            case .chapter: "删除本章译文？"
            case .chapters: "清除章节缓存？"
            case .toc: "清除目录缓存？"
            case .glossary: "删除私有术语？"
            case .allTranslations: "删除全部译文？"
            }
        }

        var message: String {
            switch self {
            case .book(let book):
                book.isInLibrary
                    ? "会从书架移除《\(book.title)》，并删除本书的章节、目录、译文和私有术语。作者网站上的作品不受影响。"
                    : "会删除《\(book.title)》在本机的章节、目录、译文和私有术语。作者网站上的作品不受影响。"
            case .bookTranslations:
                "只会删除本书的全部译文缓存；书架、进度、章节、目录和私有术语都会保留。"
            case .chapter(let book, let chapter):
                "只会删除《\(book.title)》第 \(chapter.index) 话的译文；章节与术语表不受影响。"
            case .chapters(let book):
                "会清理《\(book.title)》的自动缓存章节与离线固定章节；译文、目录、书架和术语不受影响。"
            case .toc(let book):
                "只会清理《\(book.title)》的本地目录缓存；下次打开作品页时会重新获取。"
            case .glossary(let book):
                "只会删除《\(book.title)》的私有术语；公共术语、译文和书架不受影响。"
            case .allTranslations:
                "会删除所有作品的译文缓存；书架、章节、术语表和阅读进度都会保留。"
            }
        }

        var actionTitle: String {
            switch self {
            case .book: "删除本书"
            case .bookTranslations: "删除本书译文"
            case .chapter: "删除本章译文"
            case .chapters: "清除章节缓存"
            case .toc: "清除目录缓存"
            case .glossary: "删除私有术语"
            case .allTranslations: "删除全部译文"
            }
        }
    }

    private var totalTranslationFiles: Int {
        books.reduce(0) { $0 + $1.translationFileCount }
    }

    private var totalBytes: Int64 {
        books.reduce(0) { $0 + $1.totalBytes }
    }

    private var totalLibraryBooks: Int {
        books.filter(\.isInLibrary).count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(Palette.vermilion)
                        Text("正在统计本地数据…")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.inkTertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 46)
                } else {
                    summaryCard

                    if books.isEmpty {
                        emptyState
                    } else {
                        ForEach(books) { book in
                            bookCard(book)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("数据管理")
        .mastheadTitle("数据管理")
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await reload() }
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
                .help("刷新本地数据")
                .accessibilityLabel("刷新数据")
            }
        }
        .task {
            await reload()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-expandData") {
                expandedBooks = Set(books.map(\.code))
            }
            #endif
        }
        .refreshable { await reload() }
        .confirmationDialog(
            pending?.title ?? "确认删除",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending {
                Button(pending.actionTitle, role: .destructive) {
                    let deletion = pending
                    self.pending = nil
                    Task { await perform(deletion) }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text(pending?.message ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("本地数据")
                .font(Typo.display(31))
                .foregroundStyle(Palette.ink)
                .tracking(-0.4)
            PageRule()
                .padding(.top, 10)
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 7) {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.moss)
                    Text("概览")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                }
                Spacer()
                if totalTranslationFiles > 0 {
                    Button {
                        pending = .allTranslations
                    } label: {
                        Label("删除全部译文", systemImage: "trash")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.vermilion)
                    }
                    .buttonStyle(.plain)
                    .macHoverRow(cornerRadius: 8)
                }
            }
            HStack(spacing: 0) {
                summaryMetric("书架", "\(totalLibraryBooks)", "本")
                summaryDivider
                summaryMetric("本地译文", "\(totalTranslationFiles)", "份")
                summaryDivider
                summaryMetric("占用", formattedSize(totalBytes), nil)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Palette.paperDeep.opacity(0.42))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Palette.line.opacity(0.55), lineWidth: 0.6)
        )
    }

    private func summaryMetric(_ title: String, _ value: String, _ unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .foregroundStyle(Palette.ink)
            if let unit {
                Text(unit)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .padding(.leading, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.55))
            .frame(width: 0.55, height: 25)
            .padding(.horizontal, 12)
    }

    private func bookCard(_ book: ManagedBook) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                BookCover(title: book.title, author: book.author, code: book.code)
                    .frame(width: 44, height: 66)

                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(Typo.bookTitle(18))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    HStack(spacing: 7) {
                        Text(book.code)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                        if !book.author.isEmpty {
                            Text("·")
                            Text(book.author)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                }

                Spacer(minLength: 6)
                Text(book.isInLibrary ? "书架" : "仅本地数据")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(book.isInLibrary ? Palette.moss : Palette.inkTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Palette.paperDeep.opacity(0.7)))
            }

            HStack(spacing: 0) {
                bookMetric("缓存章节", "\(book.cachedChapterCount)", "章")
                bookMetricDivider
                bookMetric("译文", "\(book.translationFileCount)", "份")
                if book.glossaryCount > 0 {
                    bookMetricDivider
                    bookMetric("私有术语", "\(book.glossaryCount)", "条")
                }
                if book.hasTOC {
                    bookMetricDivider
                    bookMetric("目录", formattedSize(book.tocBytes), "")
                }
                Spacer()
            }

            PageRule()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    translationActions(book)
                    Spacer()
                    cleanupMenu(book)
                    deleteBookButton(book)
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 8) {
                    if book.translationFileCount > 0 {
                        HStack(spacing: 12) {
                            translationActions(book)
                            Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        cleanupMenu(book)
                        deleteBookButton(book)
                    }
                }
            }

            if expandedBooks.contains(book.code), !book.chapters.isEmpty {
                VStack(spacing: 0) {
                    PageRule()
                    ForEach(book.chapters) { chapter in
                        chapterRow(chapter, book: book)
                        Hairline().padding(.leading, 40)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(17)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Palette.paper.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Palette.line.opacity(0.5), lineWidth: 0.6)
        )
        .animation(.easeInOut(duration: 0.2), value: expandedBooks)
    }

    @ViewBuilder
    private func translationActions(_ book: ManagedBook) -> some View {
        if book.translationFileCount > 0 {
            Button {
                pending = .bookTranslations(book)
            } label: {
                Label("删除本书译文", systemImage: "character.bubble")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
            }
            .buttonStyle(.plain)
            .macHoverRow(cornerRadius: 7)

            Button {
                toggleExpanded(book.code)
            } label: {
                HStack(spacing: 4) {
                    Text(expandedBooks.contains(book.code) ? "收起译文" : "查看译文")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(expandedBooks.contains(book.code) ? 0 : -90))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
            }
            .buttonStyle(.plain)
            .macHoverRow(cornerRadius: 7)
        }
    }

    @ViewBuilder
    private func cleanupMenu(_ book: ManagedBook) -> some View {
        if book.cachedChapterCount > 0 || book.hasTOC || book.glossaryCount > 0 {
            Menu {
                if book.cachedChapterCount > 0 {
                    Button {
                        pending = .chapters(book)
                    } label: {
                        Label("清除章节缓存", systemImage: "arrow.down.to.line")
                    }
                }
                if book.hasTOC {
                    Button {
                        pending = .toc(book)
                    } label: {
                        Label("清除目录缓存", systemImage: "list.bullet")
                    }
                }
                if book.glossaryCount > 0 {
                    Button(role: .destructive) {
                        pending = .glossary(book)
                    } label: {
                        Label("删除私有术语", systemImage: "character.book.closed")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 28, height: 28)
            }
            .iconMenuStyle()
            .help("更多清理项")
        }
    }

    private func deleteBookButton(_ book: ManagedBook) -> some View {
        Button {
            pending = .book(book)
        } label: {
            Label(book.isInLibrary ? "删除本书" : "删除本地数据", systemImage: "trash")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.vermilion)
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 7)
    }

    private func chapterRow(_ chapter: ManagedChapter, book: ManagedBook) -> some View {
        HStack(spacing: 10) {
            Text(String(format: "%03d", chapter.index))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.inkTertiary)
                .frame(width: 31, alignment: .trailing)

            VStack(alignment: .leading, spacing: 4) {
                Text(chapter.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    ForEach(chapter.translations) { translation in
                        Text(translation.language.shortLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.moss)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Palette.moss.opacity(0.12)))
                    }
                    if chapter.isPinned {
                        Text("固定")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.gold)
                    } else if chapter.isCached {
                        Text("章节已缓存")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkTertiary)
                    }
                }
            }

            Spacer(minLength: 8)
            Text(formattedSize(chapter.bytes))
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(Palette.inkTertiary)

            Button {
                pending = .chapter(book, chapter)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.9))
            .accessibilityLabel("删除第 \(chapter.index) 话译文")
        }
        .padding(.vertical, 8)
    }

    private func bookMetric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.ink)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    private var bookMetricDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.55))
            .frame(width: 0.55, height: 26)
            .padding(.horizontal, 12)
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: "externaldrive",
            title: "还没有本地书籍数据",
            message: "加入书架或生成译文后会显示在这里。"
        ) {
            HStack(spacing: 10) {
                Button("去书架") { app.selectedSection = .bookshelf }
                    .buttonStyle(PrimaryButtonStyle())
                Button("刷新") { Task { await reload() } }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func toggleExpanded(_ code: String) {
        if expandedBooks.contains(code) {
            expandedBooks.remove(code)
        } else {
            expandedBooks.insert(code)
        }
    }

    private func perform(_ deletion: PendingDeletion) async {
        do {
            switch deletion {
            case .book(let book):
                // Best effort, then drop the shelf entry either way. The old code
                // aborted on the first failure, leaving a book on the shelf whose
                // chapters and translations had already been deleted.
                var failure: Error?
                func attempt(_ work: () async throws -> Void) async {
                    do { try await work() } catch { failure = failure ?? error }
                }
                await attempt { try await app.translationStore.removeBook(code: book.code) }
                await attempt { try await app.chapterCache.removeBook(code: book.code) }
                await attempt { try await app.chapterCache.removeTOC(code: book.code) }
                await attempt { try app.glossary.removePrivateGlossary(code: book.code) }
                app.chapterStatus.forget(book: book.code)
                app.removeFromShelf(code: book.code)
                if let failure {
                    AppErrorReporter.shared.report(
                        failure,
                        context: "《\(book.title)》部分本地数据未能删除"
                    )
                } else {
                    app.showToast("已删除《\(book.title)》的本地数据", symbol: "trash")
                }
            case .bookTranslations(let book):
                try await app.translationStore.removeBook(code: book.code)
                app.chapterStatus.forget(book: book.code)
                app.showToast("已删除《\(book.title)》的译文", symbol: "character.bubble")
            case .chapter(let book, let chapter):
                try await app.translationStore.remove(code: book.code, index: chapter.index)
                app.chapterStatus.forget(book: book.code)
                app.showToast("已删除第 \(chapter.index) 话译文", symbol: "character.bubble")
            case .chapters(let book):
                try await app.chapterCache.removeBook(code: book.code)
                app.chapterStatus.forget(book: book.code)
                app.showToast("已清除《\(book.title)》章节缓存", symbol: "trash")
            case .toc(let book):
                try await app.chapterCache.removeTOC(code: book.code)
                app.showToast("已清除《\(book.title)》目录缓存", symbol: "list.bullet")
            case .glossary(let book):
                try app.glossary.removePrivateGlossary(code: book.code)
                app.showToast("已删除《\(book.title)》私有术语", symbol: "trash")
            case .allTranslations:
                try await app.translationStore.removeAll()
                app.chapterStatus.forgetAll()
                app.showToast("已删除全部译文", symbol: "trash")
            }
        } catch {
            AppErrorReporter.shared.report(error, context: "本地数据清理失败")
        }
        await reload()
    }

    private func reload() async {
        if books.isEmpty {
            isLoading = true
        }
        // Always mark the refresh: a single deletion triggers a full rescan and
        // used to leave the list looking idle while it ran.
        isRefreshing = true
        books = await DataInventory.snapshot(
            chapterCache: app.chapterCache,
            translationStore: app.translationStore,
            glossary: app.glossary,
            library: app.library
        )
        isLoading = false
        isRefreshing = false
    }

    private func formattedSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        if bytes < 1_000 { return "\(bytes) B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
