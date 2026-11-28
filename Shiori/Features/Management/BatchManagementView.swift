import SwiftUI

/// One presentation request so the sheet always receives the seed selection
/// that was current when the context menu item was chosen.
struct BatchManagementRequest: Identifiable {
    let id = UUID()
    var selection: Set<String> = []
}

/// Multi-select management sheet shared by the bookshelf and the library page.
/// It batches cache / translation work through `BatchLibraryOperations`, and
/// keeps destructive actions behind explicit confirmations.
struct BatchManagementView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var selection: Set<String>
    @State private var query = ""
    @State private var statusFilter: ReadingStatus?
    @State private var cacheCounts: [String: Int] = [:]
    @State private var translationCounts: [String: Int] = [:]
    @State private var isLoadingStats = true
    @State private var translationScope: BatchTranslationScope = .cached
    @State private var operations = BatchLibraryOperations()
    @State private var showCacheConfirmation = false
    @State private var showTranslationConfirmation = false
    @State private var showRemovalConfirmation = false
    @State private var showCacheClearConfirmation = false

    init(initialSelection: Set<String> = []) {
        _selection = State(initialValue: initialSelection)
    }

    private var books: [ShelfBook] {
        app.library.sortedBooks(status: statusFilter, sort: .recent)
    }

    private var filteredBooks: [ShelfBook] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return books }
        return books.filter {
            $0.novel.title.localizedCaseInsensitiveContains(trimmed)
                || $0.novel.author.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var selectedBooks: [ShelfBook] {
        app.library.sortedBooks(status: nil, sort: .recent)
            .filter { selection.contains($0.id) }
    }

    private var allFilteredSelected: Bool {
        !filteredBooks.isEmpty && filteredBooks.allSatisfy { selection.contains($0.id) }
    }

    private var estimatedCacheChapters: Int {
        selectedBooks.reduce(0) { $0 + max(1, $1.novel.chapterCount) }
    }

    private var totalCachedChapters: Int {
        selectedBooks.reduce(0) { $0 + (cacheCounts[$1.id] ?? 0) }
    }

    private var estimatedTranslationChapters: Int {
        selectedBooks.reduce(0) { total, book in
            let translated = translationCounts[book.id] ?? 0
            switch translationScope {
            case .cached:
                return total + max(0, (cacheCounts[book.id] ?? 0) - translated)
            case .firstThree, .firstFive, .firstTen:
                let limit = translationScope.chapterLimit ?? 3
                let planned = min(limit, max(1, book.novel.chapterCount))
                return total + max(0, planned - min(limit, translated))
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    filterRow
                    bookList
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .contentColumn(maxWidth: 760)
            }
            .pageScrollIndicators()
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        }
        .background(PaperBackdrop())
        .task { await refreshStats() }
        .onChange(of: operations.finishedRuns) { _, _ in
            Task { await refreshStats() }
        }
        .onChange(of: app.library.books.map(\.id)) { _, ids in
            selection.formIntersection(Set(ids))
        }
        .onDisappear {
            guard operations.isRunning else { return }
            operations.cancel()
            if operations.kind == .translating {
                app.translation.cancel()
            }
        }
        .confirmationDialog(
            "缓存所选作品？",
            isPresented: $showCacheConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始缓存") { startCaching() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会检查并补齐所选 \(selectedBooks.count) 本作品约 \(estimatedCacheChapters) 话。已缓存章节会自动跳过，完成后固定保留，不参与自动清理。")
        }
        .confirmationDialog(
            "翻译所选作品？",
            isPresented: $showTranslationConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始翻译") { startTranslating() }
            Button("取消", role: .cancel) { }
        } message: {
            Text(translationConfirmationMessage)
        }
        .confirmationDialog(
            "清除所选缓存？",
            isPresented: $showCacheClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除章节与译文", role: .destructive) {
                operations.clearCaches(selectedBooks, app: app)
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会删除所选 \(selectedBooks.count) 本作品的章节缓存与全部译文，固定离线的章节也会移除；书架、阅读进度与术语保留。")
        }
        .confirmationDialog(
            "移出书架？",
            isPresented: $showRemovalConfirmation,
            titleVisibility: .visible
        ) {
            Button("移出书架", role: .destructive) { removeSelected() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("所选 \(selectedBooks.count) 本作品会移出书架，阅读进度一并移除；已缓存章节与译文仍保留在设备上。")
        }
        .interactiveDismissDisabled(operations.isRunning)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 660, minHeight: 500, idealHeight: 620)
        #endif
    }

    private var sheetHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("批量管理")
                .font(Typo.section(20))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.9, dim: 0.8))
            .disabled(operations.isRunning)
            .help("关闭")
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { PageRule() }
        .contentColumn(maxWidth: 760)
    }

    // MARK: - Content

    private var filterRow: some View {
        HStack(spacing: 10) {
            PaperSearchField(text: $query, prompt: "查找藏书")
            Menu {
                Picker("阅读状态", selection: $statusFilter) {
                    Text("全部状态").tag(ReadingStatus?.none)
                    ForEach(ReadingStatus.allCases) { status in
                        Text(status.label).tag(Optional(status))
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 11, weight: .semibold))
                    Text(statusFilter?.label ?? "全部")
                        .font(.system(size: 11))
                }
                .foregroundStyle(Palette.inkSecondary)
                .padding(.horizontal, 8)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .iconMenuStyle()
            .macHoverRow(cornerRadius: 8)
            .help("按阅读状态筛选")
            .accessibilityLabel("按阅读状态筛选")
        }
    }

    @ViewBuilder
    private var bookList: some View {
        if app.library.books.isEmpty {
            EmptyStateView(
                symbol: "text.book.closed",
                title: "书架还是空的",
                message: "先把作品加入书架，再回来批量缓存或翻译。"
            ) {
                Button {
                    dismiss()
                    app.openSearch()
                } label: {
                    Label("去搜索作品", systemImage: "magnifyingglass")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(.vertical, 12)
        } else if filteredBooks.isEmpty {
            EmptyStateView(
                symbol: "line.3.horizontal.decrease.circle",
                title: "没有符合条件的书",
                message: "清除搜索或状态筛选后再看。"
            ) {
                Button("清除筛选") {
                    query = ""
                    statusFilter = nil
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.vertical, 12)
        } else {
            VStack(spacing: 0) {
                PageRule()
                ForEach(Array(filteredBooks.enumerated()), id: \.element.id) { index, book in
                    BatchBookRow(
                        book: book,
                        isSelected: selection.contains(book.id),
                        cacheCount: cacheCounts[book.id],
                        translationCount: translationCounts[book.id],
                        isLoadingStats: isLoadingStats
                    ) {
                        toggle(book)
                    }
                    if index < filteredBooks.count - 1 {
                        Hairline().padding(.leading, 56)
                    }
                }
                PageRule()
            }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if operations.isRunning {
                runningStatus
            } else {
                if let notice = operations.notice {
                    noticeRow(notice)
                }
                actionRow
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 11)
        .padding(.bottom, 14)
        .background(Palette.surface.opacity(0.97))
        .overlay(alignment: .top) { Hairline() }
        .animation(.easeOut(duration: 0.18), value: operations.isRunning)
    }

    private var runningStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.vermilion)
                VStack(alignment: .leading, spacing: 2) {
                    Text(operations.headline)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(operations.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(operations.isCancelling ? "正在停止…" : "取消") {
                    cancelRun()
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.vermilion)
                .buttonStyle(.plain)
                .disabled(operations.isCancelling)
            }
            ProgressTrack(value: operations.progress)
            if operations.kind == .translating {
                translationActivityLine
            }
        }
    }

    @ViewBuilder
    private var translationActivityLine: some View {
        if app.translation.activity.isBusy {
            HStack(spacing: 8) {
                Text(app.translation.activity.label)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(app.translation.progressText)
                    .monospacedDigit()
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Palette.inkTertiary)
        }
    }

    private func noticeRow(_ notice: BatchLibraryOperations.Notice) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: notice.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(notice.isWarning ? Palette.vermilion : Palette.moss)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(notice.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(2)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                operations.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill((notice.isWarning ? Palette.vermilionSoft : Palette.paperDeep).opacity(0.55))
        )
    }

    private var actionRow: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Text("翻译范围")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                Picker("翻译范围", selection: $translationScope) {
                    ForEach(BatchTranslationScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Palette.vermilion)
                Spacer(minLength: 6)
                if app.modelStore.isInstalled {
                    Text(translationScope.explanation)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.inkTertiary)
                        .lineLimit(1)
                } else {
                    Label("需要本地模型", systemImage: "cpu")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                }
            }

            HStack(spacing: 8) {
                Text(selection.isEmpty ? "未选择作品" : "已选 \(selection.count) 本")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)

                Button(allFilteredSelected ? "取消全选" : "全选") {
                    toggleSelectAll()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.vermilion)
                .buttonStyle(.plain)
                .disabled(filteredBooks.isEmpty)

                Spacer(minLength: 4)

                Menu {
                    Button(role: .destructive) {
                        showCacheClearConfirmation = true
                    } label: {
                        Label("清除所选缓存", systemImage: "trash")
                    }
                    Button(role: .destructive) {
                        showRemovalConfirmation = true
                    } label: {
                        Label("移出书架", systemImage: "minus.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .iconMenuStyle()
                .disabled(selection.isEmpty)
                .help("清除所选缓存或移出书架")
                .accessibilityLabel("更多批量操作")

                Button {
                    showCacheConfirmation = true
                } label: {
                    Label("缓存", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(selection.isEmpty)

                Button {
                    requestTranslation()
                } label: {
                    Label("翻译", systemImage: "character.bubble")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(selection.isEmpty || !app.modelStore.isInstalled)
            }
        }
    }

    private var translationConfirmationMessage: String {
        let scope = translationScope.title
        if isLoadingStats {
            return "范围：\(scope)。正在统计可翻译章节，开始后会逐章翻译，已有译文自动跳过。请保持应用在前台。"
        }
        return "范围：\(scope)，预计 \(estimatedTranslationChapters) 话。会逐章使用本地模型翻译，已有译文自动跳过；期间请保持应用在前台。"
    }

    // MARK: - Actions

    private func toggle(_ book: ShelfBook) {
        if selection.contains(book.id) {
            selection.remove(book.id)
        } else {
            selection.insert(book.id)
        }
    }

    private func toggleSelectAll() {
        if allFilteredSelected {
            // Clear everything, not just the filtered rows: selections hidden by
            // a filter still counted in "已选 N 本" and were still hit by the
            // destructive actions behind the dialogs.
            selection.removeAll()
        } else {
            for book in filteredBooks {
                selection.insert(book.id)
            }
        }
    }

    private func requestTranslation() {
        guard !selection.isEmpty else { return }
        guard app.modelStore.isInstalled else {
            operations.announce(.init(
                symbol: "cpu",
                title: "缺少翻译模型",
                detail: "请先在“设置 → 翻译模型”中安装本地模型。",
                isWarning: true
            ))
            return
        }
        if app.translation.activity.isBusy {
            operations.announce(.init(
                symbol: "hourglass",
                title: "正在翻译其他章节",
                detail: "请等待当前翻译结束后再开始批量任务。",
                isWarning: true
            ))
            return
        }
        if translationScope == .cached, !isLoadingStats {
            if totalCachedChapters == 0 {
                operations.announce(.init(
                    symbol: "tray",
                    title: "还没有可翻译的缓存",
                    detail: "请先批量缓存章节，或把翻译范围改为“每本前 3 话”。",
                    isWarning: true
                ))
                return
            }
            if estimatedTranslationChapters == 0 {
                operations.announce(.init(
                    symbol: "checkmark.circle",
                    title: "无需翻译",
                    detail: "所选作品的缓存章节都已有译文。",
                    isWarning: false
                ))
                return
            }
        }
        showTranslationConfirmation = true
    }

    private func startCaching() {
        let books = selectedBooks
        guard !books.isEmpty else { return }
        operations.startCaching(books, app: app)
    }

    private func startTranslating() {
        let books = selectedBooks
        guard !books.isEmpty else { return }
        operations.startTranslating(books, scope: translationScope, app: app)
    }

    private func cancelRun() {
        operations.cancel()
        if operations.kind == .translating {
            app.translation.cancel()
        }
    }

    private func removeSelected() {
        let books = selectedBooks
        guard !books.isEmpty else { return }
        for book in books {
            app.removeFromShelf(code: book.novel.code)
        }
        selection.removeAll()
        operations.announce(.init(
            symbol: "minus.circle",
            title: "已移出书架",
            detail: "\(books.count) 本作品已移出；已缓存章节与译文仍保留在设备上。",
            isWarning: false
        ))
        Task { await refreshStats() }
    }

    private func refreshStats() async {
        isLoadingStats = true
        var newCache: [String: Int] = [:]
        var newTranslations: [String: Int] = [:]
        for book in app.library.books {
            newCache[book.id] = await app.chapterCache.count(code: book.novel.code)
            let language = app.bookTranslationSettings.language(for: book.novel.code)
            newTranslations[book.id] = await app.translationStore.indexes(
                code: book.novel.code,
                language: language
            ).count
        }
        cacheCounts = newCache
        translationCounts = newTranslations
        isLoadingStats = false
    }
}

private struct BatchBookRow: View {
    let book: ShelfBook
    let isSelected: Bool
    let cacheCount: Int?
    let translationCount: Int?
    let isLoadingStats: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(isSelected ? Palette.vermilion : Palette.lineStrong)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                BookCover(
                    title: book.novel.title,
                    author: book.novel.author,
                    code: book.novel.code,
                    compact: true,
                    showSpine: false
                )
                .frame(width: 34, height: 51)

                VStack(alignment: .leading, spacing: 3) {
                    Text(book.novel.title)
                        .font(Typo.bookTitle(14))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    Text(book.novel.author)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                    metadata
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.996, dim: 0.86))
        .macHoverRow(cornerRadius: 9)
        .accessibilityLabel("\(book.novel.title)，\(book.novel.author)")
        .accessibilityValue(isSelected ? "已选中" : "未选中")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            Text(book.status.label)
                .foregroundStyle(Palette.vermilion)
            Text("·")
            Text(book.currentChapterLabel)
            Text("·")
            if isLoadingStats {
                Text("统计中…")
            } else {
                Text("缓存 \(cacheCount ?? 0) 话")
                Text("·")
                Text("译文 \(translationCount ?? 0) 话")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(1)
    }
}
