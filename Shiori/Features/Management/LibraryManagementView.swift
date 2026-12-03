import SwiftUI

struct LibraryManagementView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var filter: ReadingStatus?
    @State private var sort: ShelfSort = .recent
    @State private var query = ""
    @State private var cacheCounts: [String: Int] = [:]
    @State private var translationCounts: [String: Int] = [:]
    @State private var chapterCacheSize: Int64 = 0
    @State private var translationCacheSize: Int64 = 0
    @State private var isLoadingStats = true
    @State private var showClearConfirmation = false
    @State private var showClearTranslationsConfirmation = false
    @State private var pendingReset: ShelfBook?
    @State private var pendingRemoval: ShelfBook?
    @State private var pendingClear: ShelfBook?
    @State private var statsRefreshID = UUID()
    @State private var batchRequest: BatchManagementRequest?

    private var books: [ShelfBook] {
        var result = app.library.sortedBooks(status: filter, sort: sort)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            result = result.filter {
                $0.novel.title.localizedCaseInsensitiveContains(trimmed)
                    || $0.novel.author.localizedCaseInsensitiveContains(trimmed)
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                ledger
                PaperSearchField(text: $query, prompt: "查找藏书")
                libraryList
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .confirmationDialog("清除章节缓存？", isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button("清除全部章节缓存", role: .destructive) {
                Task {
                    do {
                        try await app.chapterCache.removeAll()
                        try await app.chapterCache.clearTOC()
                        try await app.chapterCache.clearMetadata()
                        app.chapterStatus.forgetAll()
                        statsRefreshID = UUID()
                        app.showToast("章节缓存已清除", symbol: "trash")
                    } catch {
                        AppErrorReporter.shared.report(error, context: "章节缓存清理失败")
                    }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会清除自动缓存与离线固定的章节，不影响书架与阅读进度。")
        }
        .confirmationDialog("清除翻译缓存？", isPresented: $showClearTranslationsConfirmation, titleVisibility: .visible) {
            Button("清除全部译文", role: .destructive) {
                Task {
                    do {
                        try await app.translationStore.removeAll()
                        app.chapterStatus.forgetAll()
                        statsRefreshID = UUID()
                        app.showToast("译文缓存已清除", symbol: "character.bubble")
                    } catch {
                        AppErrorReporter.shared.report(error, context: "译文缓存清理失败")
                    }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("清除后需要重新运行本地模型翻译。术语表不会被删除。")
        }
        .confirmationDialog("重置阅读进度？", isPresented: Binding(
            get: { pendingReset != nil },
            set: { if !$0 { pendingReset = nil } }
        ), titleVisibility: .visible) {
            Button("重置进度", role: .destructive) {
                if let book = pendingReset {
                    app.library.resetProgress(code: book.novel.code)
                    app.showToast("阅读进度已重置", symbol: "arrow.counterclockwise")
                }
                pendingReset = nil
            }
            Button("取消", role: .cancel) { pendingReset = nil }
        } message: {
            Text("会把阅读进度回到第 1 话第 1 页，已缓存章节和译文不变。")
        }
        .confirmationDialog("清除本书缓存？", isPresented: Binding(
            get: { pendingClear != nil },
            set: { if !$0 { pendingClear = nil } }
        ), titleVisibility: .visible) {
            Button("清除章节与译文", role: .destructive) {
                if let book = pendingClear {
                    let code = book.novel.code
                    let title = book.novel.title
                    Task {
                        do {
                            try await app.chapterCache.removeBook(code: code)
                            try await app.translationStore.removeBook(code: code)
                            app.chapterStatus.forget(book: code)
                            statsRefreshID = UUID()
                            app.showToast("《\(title)》的缓存已清除", symbol: "trash")
                        } catch {
                            AppErrorReporter.shared.report(error, context: "《\(title)》缓存清理失败")
                        }
                    }
                }
                pendingClear = nil
            }
            Button("取消", role: .cancel) { pendingClear = nil }
        } message: {
            Text("会清除本书的章节缓存与全部译文，书架和私有术语保留。")
        }
        .confirmationDialog("移出书架？", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible) {
            Button("移出书架", role: .destructive) {
                if let book = pendingRemoval {
                    app.removeFromShelf(code: book.novel.code)
                    app.showToast("已移出书架", symbol: "books.vertical")
                }
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("阅读进度会一并移除；已缓存章节仍保留在设备上。")
        }
        .task(id: statsRefreshID) {
            await refreshStats()
        }
        .sheet(item: $batchRequest, onDismiss: {
            statsRefreshID = UUID()
        }) { request in
            BatchManagementView(initialSelection: request.selection)
                .id(request.id)
                .pageChrome(.sheet)
        }
    }

    private func openBatchManager(seededWith book: ShelfBook? = nil) {
        batchRequest = BatchManagementRequest(
            selection: book.map { Set([$0.novel.code]) } ?? []
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("书籍管理")
                        .font(Typo.display(31))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                }
                Spacer()
                Menu {
                    Picker("筛选", selection: $filter) {
                        Text("全部状态").tag(ReadingStatus?.none)
                        ForEach(ReadingStatus.allCases) { status in
                            Text(status.label).tag(Optional(status))
                        }
                    }
                    Picker("排序", selection: $sort) {
                        ForEach(ShelfSort.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    Divider()
                    Button {
                        statsRefreshID = UUID()
                    } label: {
                        Label("刷新统计", systemImage: "arrow.clockwise")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 11, weight: .semibold))
                        Text(filter?.label ?? "全部")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .iconMenuStyle()
                .macHoverRow(cornerRadius: 8)
                .help("筛选和排序")
                .accessibilityLabel("筛选和排序")
            }
            HStack(spacing: 8) {
                Text("\(app.library.count) 本藏书")
                Text("·")
                Text("\(app.library.readingCount) 本在读")
                Text("·")
                Text("\(app.library.completedCount) 本读完")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.inkTertiary)
        }
        .padding(.top, 2)
    }

    private var ledger: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageRule()
            HStack(spacing: 0) {
                ledgerCell(
                    value: "\(app.library.count)",
                    unit: "本",
                    label: "藏书"
                )
                ledgerDivider
                ledgerCell(
                    value: isLoadingStats ? "—" : formattedSize(chapterCacheSize),
                    label: "章节缓存"
                )
                ledgerDivider
                ledgerCell(
                    value: isLoadingStats ? "—" : formattedSize(translationCacheSize),
                    label: "译文缓存"
                )
            }
            .padding(.vertical, 4)
            PageRule()
        }
    }

    private var ledgerDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.55))
            .frame(width: 0.6, height: 38)
            .padding(.horizontal, 13)
    }

    private func formattedSize(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func ledgerCell(value: String, unit: String = "", label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 23, weight: .medium, design: .serif))
                    .foregroundStyle(Palette.ink)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var libraryList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(filter?.label ?? "全部藏书")
                    .font(Typo.section(19))
                    .foregroundStyle(Palette.ink)
                Text("\(books.count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
                if isLoadingStats {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Menu {
                    Button {
                        openBatchManager()
                    } label: {
                        Label("批量管理", systemImage: "checklist")
                    }
                    Divider()
                    Button {
                        showClearTranslationsConfirmation = true
                    } label: {
                        Label("清除翻译缓存", systemImage: "character.bubble")
                    }
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Label("清除章节缓存", systemImage: "trash")
                    }
                } label: {
                    Text("管理")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            .padding(.top, 2)
            .overlay(alignment: .bottom) { PageRule() }
            .padding(.bottom, 1)

            if app.library.books.isEmpty {
                EmptyStateView(
                    symbol: "text.book.closed",
                    title: "还没有可管理的藏书",
                    message: "加入书架的作品会出现在这里。你可以按阅读状态整理，也可以缓存章节离线阅读、管理本地译文。"
                ) {
                    Button {
                        app.openSearch()
                    } label: {
                        Label("去搜索作品", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                .padding(.vertical, 18)
            } else if books.isEmpty {
                EmptyStateView(
                    symbol: "line.3.horizontal.decrease.circle",
                    title: "没有符合条件的书",
                    message: "清除筛选或搜索后再看。"
                ) {
                    HStack(spacing: 10) {
                        if !query.isEmpty {
                            Button("清除搜索") { query = "" }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        if filter != nil {
                            Button("清除筛选") { filter = nil }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
                .padding(.vertical, 18)
            } else {
                VStack(spacing: 0) {
                    PageRule()
                    ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                        ManagementRow(
                            book: book,
                            cachedChapters: cacheCounts[book.novel.code],
                            translatedChapters: translationCounts[book.novel.code],
                            isLoadingStats: isLoadingStats,
                            onContinue: { app.continueReading(book) },
                            onClearCache: { pendingClear = book },
                            onResetProgress: { pendingReset = book },
                            onRemove: { pendingRemoval = book },
                            onBatchManage: { openBatchManager(seededWith: book) }
                        )
                        if index < books.count - 1 {
                            Hairline().padding(.leading, 68)
                        }
                    }
                    PageRule()
                }
            }
        }
    }

    private func refreshStats() async {
        // `task(id:)` cancels the previous round, but a cancelled coroutine keeps
        // awaiting; without these checks it would still write counts and clear
        // the spinner for a round it no longer owns.
        let token = statsRefreshID
        isLoadingStats = true
        var newCache: [String: Int] = [:]
        var newTranslations: [String: Int] = [:]
        for book in app.library.books {
            if Task.isCancelled || statsRefreshID != token { return }
            newCache[book.novel.code] = await app.chapterCache.count(code: book.novel.code)
            // Count the book's current language, like the batch screen does.
            // Counting every `{index}-{language}.json` showed roughly double the
            // real number once a book had been translated in two languages.
            let language = app.bookTranslationSettings.language(for: book.novel.code)
            newTranslations[book.novel.code] = await app.translationStore
                .indexes(code: book.novel.code, language: language)
                .count
        }
        let chapterSize = await app.chapterCache.totalSize()
        let translationSize = await app.translationStore.totalSize()
        guard statsRefreshID == token, !Task.isCancelled else { return }
        cacheCounts = newCache
        translationCounts = newTranslations
        chapterCacheSize = chapterSize
        translationCacheSize = translationSize
        isLoadingStats = false
    }
}

private struct ManagementRow: View {
    @Environment(AppEnvironment.self) private var app
    let book: ShelfBook
    let cachedChapters: Int?
    let translatedChapters: Int?
    let isLoadingStats: Bool
    let onContinue: () -> Void
    let onClearCache: () -> Void
    let onResetProgress: () -> Void
    let onRemove: () -> Void
    let onBatchManage: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: book.novel) {
                HStack(spacing: 12) {
                    BookCover(
                        title: book.novel.title,
                        author: book.novel.author,
                        code: book.novel.code,
                        compact: true,
                        showSpine: false
                    )
                    .frame(width: 38, height: 57)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.novel.title)
                            .font(Typo.bookTitle(14))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                        Text(book.novel.author)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(1)
                        managementMetadata(
                            book: book,
                            cachedChapters: cachedChapters,
                            translatedChapters: translatedChapters
                        )
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.995, dim: 0.9))

            Spacer(minLength: 4)

            Button(action: onContinue) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.vermilion)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Palette.vermilionSoft.opacity(0.65)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle(scale: 0.92, dim: 0.75))
            .accessibilityLabel("继续阅读《\(book.novel.title)》")

            Menu {
                managementMenu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .iconMenuStyle()
            .help("管理《\(book.novel.title)》")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .macHoverRow(cornerRadius: 10)
        .contextMenu { managementMenu }
    }

    @ViewBuilder
    private var managementMenu: some View {
        Menu("阅读状态") {
            ForEach(ReadingStatus.allCases) { status in
                Button {
                    app.library.setStatus(status, code: book.novel.code)
                } label: {
                    Label(status.label, systemImage: status.symbol)
                }
            }
        }
        Button {
            app.library.togglePinned(code: book.novel.code)
        } label: {
            Label(book.isPinned ? "取消置顶" : "置顶", systemImage: "pin")
        }
        Button(action: onResetProgress) {
            Label("重置阅读进度", systemImage: "arrow.counterclockwise")
        }
        Divider()
        Button(action: onBatchManage) {
            Label("批量管理", systemImage: "checklist")
        }
        Divider()
        Button(role: .destructive) {
            onClearCache()
        } label: {
            Label("清除本书缓存", systemImage: "trash")
        }
        Button(role: .destructive, action: onRemove) {
            Label("移出书架", systemImage: "minus.circle")
        }
    }

    private func managementMetadata(book: ShelfBook,
                                    cachedChapters: Int?,
                                    translatedChapters: Int?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Text(book.status.label)
                    .foregroundStyle(Palette.vermilion)
                Text("·")
                Text(book.currentChapterLabel)
                Text("·")
                Text("\(Int(book.progress * 100))%")
                if let cachedChapters, cachedChapters > 0 {
                    Text("· 缓存 \(cachedChapters)")
                }
                if let translatedChapters, translatedChapters > 0 {
                    Text("· 译文 \(translatedChapters)")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(book.status.label)
                        .foregroundStyle(Palette.vermilion)
                    Text("·")
                    Text(book.currentChapterLabel)
                    Text("·")
                    Text("\(Int(book.progress * 100))%")
                }
                .lineLimit(1)
                if (cachedChapters ?? 0) > 0 || (translatedChapters ?? 0) > 0 {
                    HStack(spacing: 8) {
                        if let cachedChapters, cachedChapters > 0 {
                            Text("缓存 \(cachedChapters) 章")
                        }
                        if let translatedChapters, translatedChapters > 0 {
                            Text("译文 \(translatedChapters) 份")
                        }
                    }
                    .lineLimit(1)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
        }
    }
}
