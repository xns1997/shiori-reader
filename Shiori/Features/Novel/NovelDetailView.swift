import SwiftUI

struct NovelDetailView: View {
    let novel: Novel
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @State private var detail: NovelDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var synopsisExpanded = false
    @State private var expandedGroups: Set<String> = []
    @State private var tocQuery = ""
    @State private var loadToken = UUID()
    @State private var downloadProgress: (completed: Int, total: Int)?
    /// Per-book batch runs (cache / translate). Batch management only does whole
    /// books; these are the "do a slice of this one work" paths.
    @State private var bookOps = BatchLibraryOperations()
    @State private var chapterSelection = ChapterSelection()
    @State private var interruptedTranslations: [PendingTranslation] = []
    @State private var isSelectingChapters = false
    @State private var downloadTask: Task<Void, Never>?
    @State private var showGlossary = false
    @State private var showExpandedTOC = false
    @State private var showRemoveConfirmation = false
    @State private var showDownloadConfirmation = false
    @State private var isWide = false
    @State private var isScrolled = false
    @State private var availableWidth: CGFloat = 1_000

    private var currentNovel: Novel { detail?.novel ?? novel }
    private var shelfBook: ShelfBook? { app.library.book(code: novel.code) }

    /// Language the chapter list is currently labeled in. Cached and translated
    /// marks both come from the shared store, the same one the reader's TOC uses.
    private var translationLanguage: TranslationLanguage {
        app.bookTranslationSettings.language(for: currentNovel.code)
    }

    private func translatedChapterTitle(_ index: Int) -> String? {
        app.chapterStatus.translatedTitle(
            index,
            book: currentNovel.code,
            language: translationLanguage
        )
    }

    private var targetLanguageBinding: Binding<TranslationLanguage> {
        Binding(
            get: { app.bookTranslationSettings.language(for: currentNovel.code) },
            set: { language in
                app.bookTranslationSettings.set(language, for: currentNovel.code)
                Task {
                    await app.chapterStatus.load(book: currentNovel.code, language: language)
                }
            }
        )
    }

    private func translatedTitle(for code: String) -> String? {
        guard let book = app.library.book(code: code) else { return nil }
        let language = app.bookTranslationSettings.language(for: code)
        return book.novel.translatedTitle(for: language)
    }
    private var isSaved: Bool { shelfBook != nil }

    private var currentChapterIndex: Int {
        guard let shelfBook, shelfBook.lastOpenedAt != nil else { return 1 }
        return max(1, shelfBook.lastChapterIndex)
    }

    var body: some View {
        ScrollViewReader { proxy in
            pageContent
                .onChange(of: isSelectingChapters) { _, selecting in
                    // Entering selection should land on the chapter the reader is
                    // actually on, not the top of a 900-chapter list.
                    guard selecting else { return }
                    revealReadingProgress(proxy)
                }
        }
    }

    private var pageContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let detail {
                    if isWide {
                        wideDetail(detail)
                    } else {
                        narrowDetail(detail)
                    }
                } else if isLoading {
                    loadingView
                } else {
                    errorView
                }
                if detail != nil, let errorMessage {
                    InlineErrorCard(title: "刷新没有成功", message: errorMessage) {
                        Task { await load(refresh: true) }
                    }
                }
                if detail != nil {
                    attribution
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .measureWideLayout(isWide: $isWide)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y > 24
        } action: { _, scrolled in
            guard isScrolled != scrolled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                isScrolled = scrolled
            }
        }
        .navigationTitle("")
        .navigationBarBackButtonHidden(true)
        .hidesNavigationChrome()
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            detailTopBar
        }
        #endif
        .mastheadTitle(isScrolled ? currentNovel.title : nil)
        #if os(macOS)
        .mastheadActions { detailActionsMenu }
        #endif
        .navigationDestination(isPresented: $showGlossary) {
            GlossaryView(novel: currentNovel)
                #if os(iOS)
                .toolbar(.visible, for: .navigationBar)
                .navigationBarBackButtonHidden(false)
                #endif
        }
        .navigationDestination(isPresented: $showExpandedTOC) {
            if let detail {
                NovelTOCPage(
                    groups: detail.groups,
                    currentChapterIndex: currentChapterIndex,
                    bookCode: detail.novel.code,
                    language: translationLanguage
                ) { index in
                    showExpandedTOC = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        app.openReader(novel: detail.novel, chapterIndex: index)
                    }
                }
                #if os(iOS)
                .toolbar(.visible, for: .navigationBar)
                .navigationBarBackButtonHidden(false)
                #endif
            }
        }
        .confirmationDialog("移出书架？", isPresented: $showRemoveConfirmation, titleVisibility: .visible) {
            Button("移出书架", role: .destructive) {
                app.removeFromShelf(code: currentNovel.code)
                app.showToast("已从书架移除", symbol: "books.vertical")
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("阅读进度会一并移除；已缓存章节仍保留在设备上。")
        }
        .task {
            await load()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-expandedTOC") {
                showExpandedTOC = true
            }
            #endif
        }
        .onAppear {
            Task { await refreshInterruptedTranslations() }
            // Reading caches chapters and translating adds translations; the shared
            // store is what keeps this page's TOC in step with the reader's.
            Task { await refreshChapterStatus() }
        }
        .onDisappear {
            downloadTask?.cancel()
        }
        #if os(iOS)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard value.startLocation.x < 28,
                          value.translation.width > 90,
                          abs(value.translation.height) < 90 else { return }
                    dismiss()
                }
        )
        #endif
        .overlay(alignment: .bottom) { bottomOverlay }
        .onChange(of: app.readerRequest) { _, request in
            // Handing over to the reader resets this page's transient UI: the
            // selection mode and any run card must not linger underneath.
            guard request != nil else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                isSelectingChapters = false
                chapterSelection.clear()
                bookOps.dismissNotice()
            }
        }
        .onChange(of: bookOps.finishedRuns) { _, _ in
            chapterSelection.clear()
            Task { await refreshInterruptedTranslations() }
            // A run can also let LRU trimming evict older automatic cache entries,
            // so re-read the cached set once it settles instead of only adding to it.
            Task {
                await refreshChapterStatus()
                await app.chapterStatus.reloadCachedIndexes(book: currentNovel.code)
            }
        }
        .alert("缓存全本？", isPresented: $showDownloadConfirmation) {
            Button("开始缓存") {
                if let detail { startDownload(detail: detail) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会缓存全部 \(detail?.toc.count ?? 0) 话，可能需要较长时间与较多存储空间。")
        }
    }

    private var detailActionsMenu: some View {
        Menu {
            Button {
                if isSaved {
                    showRemoveConfirmation = true
                } else {
                    app.addToShelf(currentNovel)
                }
            } label: {
                Label(isSaved ? "移出书架" : "加入书架", systemImage: isSaved ? "bookmark.fill" : "bookmark")
            }
            Button {
                showGlossary = true
            } label: {
                Label("本书术语表", systemImage: "character.book.closed")
            }
            Divider()
            Button {
                openURL(currentNovel.webURL)
            } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }
            Button {
                Task { await load(refresh: true) }
            } label: {
                Label("刷新目录", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .iconMenuStyle()
        .help("作品操作")
        .accessibilityLabel("作品操作")
    }

    #if os(iOS)
    private var detailTopBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.92))
            .help("返回")
            .accessibilityLabel("返回")

            Spacer()

            detailActionsMenu
        }
        .overlay {
            if isScrolled {
                Text(currentNovel.title)
                    .font(Typo.bookTitle(14))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 64)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 44)
        .background(
            Palette.paper
                .opacity(isScrolled ? 0.94 : 0.97)
                .ignoresSafeArea(edges: .top)
                .shadow(color: .black.opacity(isScrolled ? 0.035 : 0), radius: 10, y: 3)
        )
        .overlay(alignment: .bottom) {
            PageRule().opacity(isScrolled ? 0.32 : 0.6)
        }
        .animation(.easeOut(duration: 0.18), value: isScrolled)
    }
    #endif

    // MARK: Compositions

    private func narrowDetail(_ detail: NovelDetail) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            hero(detail: detail)
            actionCard(detail: detail)
            synopsisCard
            if let progress = downloadProgress {
                downloadBanner(progress: progress, total: detail.toc.count)
            }
            tableOfContents(detail: detail)
        }
    }

    private func wideDetail(_ detail: NovelDetail) -> some View {
        let contentWidth = min(1_120, max(0, availableWidth - 48))
        let actionWidth = max(286, min(300, contentWidth * 0.28))
        let coverWidth: CGFloat = contentWidth >= 1_040 ? 128 : 112
        let synopsisWidth = min(350, max(280, contentWidth * 0.36))

        return VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .top, spacing: contentWidth >= 1_000 ? 24 : 20) {
                cover(for: detail.novel)
                    .frame(width: coverWidth, height: coverWidth * 1.5)
                metaBlock(novel: detail.novel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                actionCard(detail: detail)
                    .frame(width: actionWidth)
            }
            PageRule()

            if let progress = downloadProgress {
                downloadBanner(progress: progress, total: detail.toc.count)
            }

            HStack(alignment: .top, spacing: 44) {
                synopsisCard
                    .frame(width: synopsisWidth, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                tableOfContents(detail: detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Hero

    private func hero(detail: NovelDetail) -> some View {
        let novel = detail.novel
        let heroCover: CGFloat = availableWidth >= 700 ? 124 : 100
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 22) {
                    cover(for: novel)
                        .frame(width: heroCover, height: heroCover * 1.5)
                    metaBlock(novel: novel)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .top, spacing: 16) {
                    cover(for: novel)
                        .frame(width: 88, height: 132)
                    metaBlock(novel: novel)
                }
            }
            PageRule()
                .padding(.top, 18)
        }
    }

    private func cover(for novel: Novel) -> some View {
        BookCover(title: novel.title, author: novel.author, code: novel.code)
    }

    private func metaBlock(novel: Novel) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(novel.isShortStory ? "短篇" : "连载")
                if novel.isCompleted {
                    Text("·")
                    Text("已完结")
                        .foregroundStyle(Palette.moss)
                }
                Text("·")
                Text(novel.genreLabel)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.inkTertiary)

            Text(novel.title)
                .font(Typo.display(isWide ? 25 : 23))
                .foregroundStyle(Palette.ink)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if let translated = translatedTitle(for: novel.code), translated != novel.title {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("译名")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Palette.vermilionSoft))
                    Text(translated)
                        .font(Typo.literary(13))
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 1)
            }

            Text(novel.author)
                .font(Typo.literary(13))
                .foregroundStyle(Palette.inkSecondary)

            if !novel.keywords.isEmpty {
                Text(novel.keywords.prefix(4).joined(separator: "  ·  "))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(2)
                    .padding(.top, 1)
            }

            HStack(spacing: 0) {
                detailStat(value: "\(novel.chapterCount)", label: "话")
                detailDivider
                detailStat(value: compactNumber(novel.characterCount), label: "字")
                detailDivider
                detailStat(value: compactNumber(novel.favoriteCount), label: "收藏")
                if novel.reviewCount > 0 {
                    detailDivider
                    detailStat(value: compactNumber(novel.reviewCount), label: "评论")
                }
            }
            .padding(.top, 5)

            if let updatedAt = novel.updatedAt {
                Text("最近更新 \(relativeDate(updatedAt)) · 约 \(novel.readingMinutes) 分钟")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.top, 1)
            }
        }
    }

    private func detailStat(value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Palette.ink)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
        }
    }

    private var detailDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.55))
            .frame(width: 0.55, height: 10)
            .padding(.horizontal, 10)
    }

    // MARK: Actions

    private func actionCard(detail: NovelDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button {
                    app.openReader(
                        novel: detail.novel,
                        chapterIndex: isSaved ? currentChapterIndex : 1,
                        pageIndex: isSaved ? max(0, shelfBook?.lastPageIndex ?? 0) : 0
                    )
                } label: {
                    HStack(spacing: 8) {
                        Text(isSaved && currentChapterIndex > 1 ? "继续阅读 · 第 \(currentChapterIndex) 话" : "开始阅读")
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(PrimaryButtonStyle(fullWidth: true))

                Button {
                    if isSaved {
                        app.library.togglePinned(code: detail.novel.code)
                    } else {
                        app.addToShelf(detail.novel)
                    }
                } label: {
                    Image(systemName: shelfBook?.isPinned == true ? "pin.fill" : (isSaved ? "bookmark.fill" : "bookmark"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isSaved ? Palette.vermilion : Palette.inkSecondary)
                        .frame(width: 43, height: 43)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Palette.paperDeep.opacity(0.62))
                        )
                }
                .buttonStyle(PressableStyle(scale: 0.95))
                .accessibilityLabel(isSaved ? "置顶作品" : "加入书架")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    quickAction(symbol: "arrow.counterclockwise", title: "从头读", subtitle: "第 1 话") {
                        app.openReader(novel: detail.novel, chapterIndex: 1)
                    }
                    .frame(minWidth: 76)
                    verticalDivider
                    quickAction(symbol: "character.book.closed", title: "术语表", subtitle: "\(app.glossary.enabledTerms(for: detail.novel.code).count) 条") {
                        showGlossary = true
                    }
                    .frame(minWidth: 76)
                    verticalDivider
                    quickAction(
                        symbol: "arrow.down.to.line",
                        title: downloadProgress == nil ? "缓存全本" : "缓存中",
                        subtitle: "\(app.chapterStatus.cachedCount(book: detail.novel.code)) / \(detail.toc.count) 话"
                    ) {
                        showDownloadConfirmation = true
                    }
                    .frame(minWidth: 76)
                    .disabled(downloadProgress != nil)
                    .opacity(downloadProgress != nil ? 0.55 : 1)
                }
                .padding(.vertical, 2)

                Menu {
                    Button {
                        app.openReader(novel: detail.novel, chapterIndex: 1)
                    } label: {
                        Label("从头读", systemImage: "arrow.counterclockwise")
                    }
                    Button {
                        showGlossary = true
                    } label: {
                        Label("术语表", systemImage: "character.book.closed")
                    }
                    Button {
                        showDownloadConfirmation = true
                    } label: {
                        Label(downloadProgress == nil ? "缓存全本" : "缓存中", systemImage: "arrow.down.to.line")
                    }
                    .disabled(downloadProgress != nil)
                    Menu {
                        ForEach(BatchTranslationScope.allCases) { scope in
                            Button {
                                startBookTranslation(scope)
                            } label: {
                                Label(scope.title, systemImage: "character.bubble")
                            }
                            .help(scope.explanation)
                        }
                    } label: {
                        Label("翻译本作", systemImage: "character.bubble")
                    }
                    // Kept enabled without a model so the tap can explain why
                    // (a greyed-out item gives no reason).
                    .disabled(bookOps.isRunning)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "ellipsis.circle")
                        Text("章节操作")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(Capsule().fill(Palette.surface.opacity(0.9)))
                    .overlay(Capsule().stroke(Palette.line.opacity(0.6), lineWidth: 0.6))
                }
                .iconMenuStyle()
                .padding(.vertical, 2)
            }

            PageRule()

            HStack(spacing: 9) {
                Image(systemName: "globe.asia.australia")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Palette.moss)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("目标语言")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                }
                Spacer(minLength: 8)
                Picker("目标语言", selection: targetLanguageBinding) {
                    ForEach(TranslationLanguage.allCases) { language in
                        Text(language.promptName).tag(language)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Palette.vermilion)
                .accessibilityLabel("目标语言")
            }

        }
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.6))
            .frame(width: 0.55, height: 28)
            .padding(.horizontal, 14)
    }

    private func quickAction(symbol: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.985, dim: 0.82))
    }

    private var synopsisCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .lastTextBaseline) {
                Text("简介")
                    .font(Typo.section(19))
                    .foregroundStyle(Palette.ink)
                Spacer()
                QuoteMark()
                    .opacity(0.7)
            }
            HStack(alignment: .top, spacing: 14) {
                Rectangle()
                    .fill(Palette.vermilion.opacity(0.36))
                    .frame(width: 1.2)
                VStack(alignment: .leading, spacing: 8) {
                    Text(currentNovel.synopsis.isEmpty ? "（作者未填写简介）" : currentNovel.synopsis)
                        .font(Typo.literary(14.5))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineSpacing(5)
                        .lineLimit(synopsisExpanded ? nil : 5)
                        .animation(.easeInOut(duration: 0.2), value: synopsisExpanded)
                    if currentNovel.synopsis.count > 90 {
                        Button(synopsisExpanded ? "收起" : "展开简介") {
                            withAnimation(.easeInOut(duration: 0.22)) { synopsisExpanded.toggle() }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                        .buttonStyle(.plain)
                    }
                }
            }
            PageRule()
        }
    }

    private func downloadBanner(progress: (completed: Int, total: Int), total: Int) -> some View {
        HStack(spacing: 12) {
            ProgressTrack(value: Double(progress.completed) / Double(max(1, total)), height: 4)
                .frame(width: 90)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在缓存章节")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("\(progress.completed) / \(total) 话")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer()
            Button("取消") {
                downloadTask?.cancel()
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .frame(minWidth: 44, minHeight: 28)
            .contentShape(Rectangle())
            .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { PageRule() }
    }

    // MARK: TOC

    private func tableOfContents(detail: NovelDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !interruptedTranslations.isEmpty {
                interruptedCard(detail)
            }
            SectionHeading("目录") {
                HStack(spacing: 12) {
                    Text("\(detail.toc.count) 话")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                    Button(isSelectingChapters ? "完成" : "选择") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSelectingChapters.toggle()
                            if !isSelectingChapters { chapterSelection.clear() }
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(.plain)
                    .accessibilityHint("进入后可以按章节多选，批量缓存或翻译")
                    Button {
                        showExpandedTOC = true
                    } label: {
                        HStack(spacing: 4) {
                            Text("展开")
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                    }
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
                    .help("展开完整目录")
                    .accessibilityLabel("展开完整目录")
                }
            }

            if detail.toc.count > 10 {
                PaperSearchField(text: $tocQuery, prompt: "搜索章节")
            }

            let groups = filteredGroups(detail)
            if groups.isEmpty {
                Text("没有匹配的章节。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.vertical, 12)
            } else {
                // Rendered inline in the page's own scroll view. A nested vertical
                // ScrollView (the old `maxHeight: 760` one) made the chapter list
                // impossible to scroll, especially while selecting.
                tocRows(groups)
            }
        }
    }

    private func tocRows(_ groups: [ChapterGroup]) -> some View {
        LazyVStack(spacing: 0) {
            PageRule()
            ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                chapterGroup(group, groupIndex: groupIndex)
            }
            PageRule()
        }
    }

    private func chapterGroup(_ group: ChapterGroup, groupIndex: Int) -> some View {
        VStack(spacing: 0) {
            if groupIndex > 0 { Hairline() }
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.92)) {
                    if expandedGroups.contains(group.title) {
                        expandedGroups.remove(group.title)
                    } else {
                        expandedGroups.insert(group.title)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(group.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                    Text("\(group.chapters.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkTertiary)
                        .rotationEffect(.degrees(expandedGroups.contains(group.title) ? 0 : -90))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // While searching, always show the matching rows: filtering already
            // narrowed every group to its hits, so keeping the collapse state
            // made a successful search look like it found nothing.
            if isTOCSearching || expandedGroups.contains(group.title) {
                ForEach(group.chapters) { chapter in
                    chapterRow(chapter, group: group)
                    Hairline().padding(.leading, 44)
                }
            }
        }
    }

    /// A previous run was killed mid-chapter. LLM output cannot be resumed
    /// reliably, so the only offer is translating those chapters again.
    private func interruptedCard(_ detail: NovelDetail) -> some View {
        let indexes = interruptedTranslations.map(\.index).sorted()
        let preview = indexes.prefix(3).map(String.init).joined(separator: " / ")
        let suffix = indexes.count > 3 ? " 等 \(indexes.count) 话" : " \(indexes.count) 话"
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.arrow.trianglehead.counterclockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.vermilion)
            VStack(alignment: .leading, spacing: 2) {
                Text("上次翻译被中断")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("第 \(preview) 话\(suffix)没有完成，需要从头重新翻译。")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                retranslateInterrupted(detail)
            } label: {
                Label("重新翻译", systemImage: "arrow.clockwise")
            }
            .buttonStyle(SelectionActionStyle(isPrimary: true))
            .disabled(bookOps.isRunning)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.vermilionSoft.opacity(0.5))
        )
    }

    private func retranslateInterrupted(_ detail: NovelDetail) {
        let indexes = Set(interruptedTranslations.map(\.index))
        let chapters = detail.toc.filter { indexes.contains($0.index) }
        guard !chapters.isEmpty else { return }
        let book = shelfBook ?? ShelfBook.new(currentNovel)
        isSelectingChapters = false
        bookOps.startTranslating(chapters: chapters, book: book, app: app)
    }

    private func refreshInterruptedTranslations() async {
        let all = await app.translationStore.interruptedTranslations()
        interruptedTranslations = all.filter { $0.code == currentNovel.code }
    }

    /// Quick range helpers plus the two actions for the current selection.
    private func chapterSelectionBar(_ detail: NovelDetail) -> some View {
        let order = detail.toc.map(\.index)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(chapterSelection.isEmpty ? "点章节开始选择" : "已选 \(chapterSelection.count) 话")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("清除") { chapterSelection.clear() }
                    .buttonStyle(SelectionChipStyle())
                    .disabled(chapterSelection.isEmpty)
            }

            // Two rows so the chips never squeeze the count on a phone.
            HStack(spacing: 6) {
                ForEach([10, 20, 50], id: \.self) { length in
                    Button("后 \(length)") {
                        chapterSelection.extendForward(length: length, order: order)
                    }
                    .buttonStyle(SelectionChipStyle())
                    .help("从当前章节起向后选中 \(length) 章")
                    .accessibilityLabel("向后选中 \(length) 章")
                }
                Button("全部") { chapterSelection.selectAll(order) }
                    .buttonStyle(SelectionChipStyle())
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button {
                    cacheSelected(detail)
                } label: {
                    Label("缓存所选", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(SelectionActionStyle())
                .disabled(chapterSelection.isEmpty || bookOps.isRunning)

                Button {
                    translateSelected(detail)
                } label: {
                    Label("翻译所选", systemImage: "character.bubble")
                }
                .buttonStyle(SelectionActionStyle(isPrimary: true))
                .disabled(chapterSelection.isEmpty || bookOps.isRunning)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Palette.line.opacity(0.6), lineWidth: 0.6)
                )
        )
    }

    private func cacheSelected(_ detail: NovelDetail) {
        let chapters = detail.toc.filter { chapterSelection.contains($0.index) }
        guard !chapters.isEmpty else { return }
        let book = shelfBook ?? ShelfBook.new(currentNovel)
        bookOps.startCaching(chapters: chapters, book: book, app: app)
    }

    private func translateSelected(_ detail: NovelDetail) {
        let chapters = detail.toc.filter { chapterSelection.contains($0.index) }
        guard !chapters.isEmpty else { return }
        guard app.modelStore.isInstalled else {
            app.showToast("请先在设置中安装翻译模型", symbol: "cpu")
            return
        }
        guard !app.translation.activity.isBusy else {
            app.showToast("正在翻译其他章节，请稍候", symbol: "hourglass")
            return
        }
        let book = shelfBook ?? ShelfBook.new(currentNovel)
        bookOps.startTranslating(chapters: chapters, book: book, app: app)
    }

    private func chapterRow(_ chapter: TOCChapter, group: ChapterGroup) -> some View {
        HStack(spacing: 9) {
            if isSelectingChapters {
                Image(systemName: chapterSelection.contains(chapter.index)
                      ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(chapterSelection.contains(chapter.index)
                                     ? Palette.vermilion : Palette.inkTertiary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            Text(String(format: "%03d", chapter.index))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(chapter.index == currentChapterIndex ? Palette.vermilion : Palette.inkTertiary)
                .frame(width: 27, alignment: .trailing)

            Button {
                if isSelectingChapters {
                    chapterSelection.toggle(chapter.index)
                } else {
                    app.openReader(novel: currentNovel, chapterIndex: chapter.index)
                }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(translatedChapterTitle(chapter.index) ?? chapter.title)
                            .font(.system(size: 13))
                            .foregroundStyle(chapter.index == currentChapterIndex ? Palette.vermilion : Palette.ink)
                            .lineLimit(1)
                        if let translated = translatedChapterTitle(chapter.index),
                           translated != chapter.title {
                            Text(chapter.title)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    ChapterStatusBadges(
                        isTranslated: app.chapterStatus.isTranslated(
                            chapter.index,
                            book: currentNovel.code,
                            language: translationLanguage
                        ),
                        isCached: app.chapterStatus.isCached(chapter.index, book: currentNovel.code)
                    )
                    if chapter.index == currentChapterIndex {
                        Text("读到这里")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.vermilion)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Palette.vermilionSoft))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .macHoverRow(cornerRadius: 8)
            .accessibilityAddTraits(
                isSelectingChapters && chapterSelection.contains(chapter.index) ? .isSelected : []
            )
            .padding(.vertical, 10)
            .padding(.trailing, 14)
        }
        .padding(.leading, 8)
        .id(chapter.index)
    }

    /// Scrolls the page to the chapter the reader is on (expanding its group first,
    /// because a collapsed group has no row to scroll to).
    private func revealReadingProgress(_ proxy: ScrollViewProxy) {
        guard let detail else { return }
        let target = currentChapterIndex
        // Ungrouped chapters live in the implicit "正文" group.
        let group = detail.chapter(at: target)?.group ?? "正文"
        expandedGroups.insert(group)
        // Give the (lazily built) row a frame to exist before scrolling to it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    private var isTOCSearching: Bool {
        !tocQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func filteredGroups(_ detail: NovelDetail) -> [ChapterGroup] {
        let trimmed = tocQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return detail.groups }
        return detail.groups.compactMap { group in
            let chapters = group.chapters.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                    || String($0.index) == trimmed
                    || (translatedChapterTitle($0.index)?
                        .localizedCaseInsensitiveContains(trimmed) ?? false)
            }
            return chapters.isEmpty ? nil : ChapterGroup(title: group.title, chapters: chapters)
        }
    }

    // MARK: Loading & error

    private var loadingView: some View {
        VStack(spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                RoundedRectangle(cornerRadius: 12).fill(Palette.paperDeep).frame(width: 150, height: 225)
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 22)
                    RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.7)).frame(width: 100, height: 12)
                    RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 10)
                    RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 10)
                    Spacer()
                }
            }
            .padding(.top, 16)
            ForEach(0..<5, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 12)
            }
        }
        .redacted(reason: .placeholder)
        .padding(.top, 10)
    }

    private var errorView: some View {
        EmptyStateView(
            symbol: "exclamationmark.triangle",
            title: "目录暂时无法读取",
            message: errorMessage ?? "请检查网络连接，或稍后重试。"
        ) {
            Button("重试") {
                Task { await load(refresh: true) }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(.top, 30)
    }

    private var attribution: some View {
        HStack {
            Text("作品内容 © 作者 / 小説家になろう")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
            Spacer()
        }
        .padding(.top, 8)
    }

    // MARK: Data

    private func refreshChapterStatus() async {
        await app.chapterStatus.load(
            book: currentNovel.code,
            language: translationLanguage
        )
    }

    private func load(refresh: Bool = false) async {
        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil
        do {
            let loaded = try await app.repository.detail(for: novel, refresh: refresh)
            // The initial load, the ⋯ menu refresh and the retry card can all be
            // in flight at once; without this the older response could win.
            guard loadToken == token else { return }
            detail = loaded
            app.library.updateNovel(loaded.novel)
            await app.chapterStatus.load(
                book: loaded.novel.code,
                language: app.bookTranslationSettings.language(for: loaded.novel.code)
            )
            guard loadToken == token else { return }
            if expandedGroups.isEmpty {
                let currentGroup = loaded.chapter(at: currentChapterIndex)?.group
                    ?? loaded.groups.first?.title
                    ?? "正文"
                expandedGroups = [currentGroup, loaded.groups.first?.title ?? "正文"]
            }
            isLoading = false
        } catch {
            guard loadToken == token else { return }
            if error.isAppCancellation {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    /// Translates a chosen slice of this work. Whole-library translation lives in
    /// batch management; this keeps the per-book, per-range path available.
    private func startBookTranslation(_ scope: BatchTranslationScope) {
        guard !bookOps.isRunning else { return }
        guard app.modelStore.isInstalled else {
            app.showToast("请先在设置中安装翻译模型", symbol: "cpu")
            return
        }
        guard !app.translation.activity.isBusy else {
            app.showToast("正在翻译其他章节，请稍候", symbol: "hourglass")
            return
        }
        let book = shelfBook ?? ShelfBook.new(currentNovel)
        bookOps.startTranslating([book], scope: scope, app: app)
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        VStack(spacing: 8) {
            if isSelectingChapters, !bookOps.isRunning, bookOps.notice == nil, let detail {
                chapterSelectionBar(detail)
            }
            operationCard
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var operationCard: some View {
        if bookOps.isRunning || bookOps.notice != nil {
            VStack(spacing: 8) {
                if bookOps.isRunning {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 9) {
                            ProgressView().controlSize(.small).tint(Palette.vermilion)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bookOps.headline)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                if !bookOps.detail.isEmpty {
                                    Text(bookOps.detail)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Palette.inkSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("取消") { bookOps.cancel() }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.vermilion)
                                .buttonStyle(.plain)
                                .disabled(bookOps.isCancelling)
                                .accessibilityLabel("取消本次翻译")
                        }
                        ProgressView(value: min(max(bookOps.progress, 0), 1))
                            .tint(Palette.vermilion)
                    }
                    .padding(12)
                } else if let notice = bookOps.notice {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: notice.symbol)
                            .foregroundStyle(notice.isWarning ? Palette.vermilion : Palette.inkSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                            Text(notice.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("关闭") { bookOps.dismissNotice() }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.vermilion)
                            .buttonStyle(.plain)
                    }
                    .padding(12)
                }
            }
            .frame(maxWidth: 560)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Palette.line.opacity(0.6), lineWidth: 0.6)
                    )
            )
            .transition(.opacity.combined(with: .offset(y: 8)))
        }
    }

    private func startDownload(detail: NovelDetail) {
        guard downloadTask == nil, !detail.toc.isEmpty else { return }
        downloadProgress = (0, detail.toc.count)
        downloadTask = Task {
            await app.chapterCache.beginBulkCaching()
            var failures = 0
            for (index, chapter) in detail.toc.enumerated() {
                if Task.isCancelled { break }
                if !(await app.chapterCache.has(code: detail.novel.code, index: chapter.index)) {
                    do {
                        _ = try await app.repository.chapter(
                            novel: detail.novel,
                            index: chapter.index,
                            fallbackTitle: chapter.title
                        )
                    } catch {
                        failures += 1
                    }
                }
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    downloadProgress = (index + 1, detail.toc.count)
                }
            }
            let cached = Set(await app.chapterCache.cachedIndexes(code: detail.novel.code))
            if !Task.isCancelled {
                let requested = Set(detail.toc.map(\.index))
                await app.chapterCache.pin(
                    code: detail.novel.code,
                    indexes: cached.intersection(requested)
                )
                await app.chapterCache.trimAutomaticCache()
                await app.chapterStatus.reloadCachedIndexes(book: detail.novel.code)
                if failures == 0 {
                    app.showToast("已离线保存《\(detail.novel.title)》", symbol: "arrow.down.circle.fill")
                }
            } else {
                await app.chapterStatus.reloadCachedIndexes(book: detail.novel.code)
                // A cancelled download used to vanish without a word, so the user
                // could not tell whether 12 or 120 chapters were saved.
                app.showToast(
                    "已取消下载 · 已保存 \(cached.count) 话",
                    symbol: "xmark.circle"
                )
            }
            await app.chapterCache.endBulkCaching()
            if failures > 0, !Task.isCancelled {
                AppErrorReporter.shared.report(
                    title: "部分章节缓存失败",
                    message: "\(failures) / \(detail.toc.count) 话缓存失败，可再次点击“缓存全本”重试。"
                )
            }
            downloadTask = nil
            downloadProgress = nil
        }
    }

    private func compactNumber(_ value: Int) -> String {
        if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000) }
        if value >= 1_000 { return String(format: "%.1fk", Double(value) / 1_000) }
        return "\(value)"
    }

    private func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: .now)
    }
}
