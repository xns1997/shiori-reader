import SwiftUI

enum ReaderSheet: String, Identifiable {
    case glossary
    case settings

    var id: String { rawValue }
}

private struct ReaderGlossaryEditorRequest: Identifiable {
    let id = UUID()
    var term: GlossaryTerm
    var isNew: Bool
}

struct ReaderScreen: View {
    let request: ReaderRequest
    private let app: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var viewModel: ReaderViewModel
    @State private var pages: [PageSlice] = []
    @State private var pageIndex = 0
    @State private var pageCount = 0
    @State private var pageOffset = 0
    @State private var readerMetrics: LayoutMetrics?
    @State private var bridge: ChapterBridge?
    @State private var isPreparingBridge = false
    @State private var bridgePrepTask: Task<Void, Never>?
    /// Chapter-range cache/translate runs started from the TOC drawer. Owned here
    /// so the floating capsule keeps showing their progress after the drawer
    /// closes.
    @State private var chapterBatch = BatchLibraryOperations()
    @State private var bridgePrepCancelled = false
    @State private var pendingBridgeOffsetChapter: Int?
    @State private var bridgeSuppressedChapter: Int?
    @State private var lastRenderedChapter: Int?
    @State private var lastFraction: Double = 0
    @State private var paginationGeneration = UUID()
    @State private var chromeVisible = true
    @State private var currentPagesPerSpread = 1
    @State private var activeSheet: ReaderSheet?
    @State private var showTOCPage = false
    @State private var pendingReadingMode: ReadingMode?
    @State private var showEndCard = false
    @State private var chapterTurn: ChapterTurn?
    @State private var chapterTurnToken = UUID()
    @State private var glossaryEditorRequest: ReaderGlossaryEditorRequest?
    @State private var lastTextInteraction = Date.distantPast
    /// Failures raised while the reader is on screen. The root alert cannot
    /// present over a `fullScreenCover`/`sheet`, so the reader claims them and
    /// renders them inline instead of dropping them.
    @State private var actionFailure: AppFailure?
    @FocusState private var keyboardFocused: Bool

    @AppStorage("reader.fontSize") private var fontSize = 18.0
    @AppStorage("reader.lineSpacing") private var lineSpacing = 7.0
    @AppStorage("reader.typeface") private var typefaceRaw = ReaderTypeface.mincho.rawValue
    @AppStorage("reader.theme") private var themeRaw = ReaderTheme.washi.rawValue

    @ScaledMetric(relativeTo: .caption) private var toolIconSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .caption) private var modeLabelSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var modeCompactLabelSize: CGFloat = 10.5

    init(request: ReaderRequest, app: AppEnvironment) {
        self.request = request
        self.app = app
        _viewModel = State(initialValue: ReaderViewModel(request: request, app: app))
    }

    private var theme: ReaderTheme {
        ReaderTheme(rawValue: themeRaw) ?? .washi
    }

    private var typography: ReaderTypography {
        ReaderTypography(
            fontSize: CGFloat(fontSize),
            lineSpacing: CGFloat(lineSpacing),
            paragraphSpacing: 9,
            typeface: ReaderTypeface(rawValue: typefaceRaw) ?? .mincho,
            theme: theme
        )
    }

    private var displayText: String {
        viewModel.readingMode == .translation ? viewModel.targetText : viewModel.sourceText
    }

    /// Glossary entries are keyed by the Japanese source, so the term action
    /// only makes sense while the source is on screen. Bilingual mode wires it
    /// to the source column only.
    private var canSelectTerm: Bool {
        viewModel.readingMode != .translation && viewModel.chapter != nil
    }

    private var activePageIndex: Int { pageIndex }

    private var activePageCount: Int { pageCount }

    var body: some View {
        GeometryReader { proxy in
            readerCanvas(proxy: proxy)
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .background(theme.background)
        .focusable()
        .focused($keyboardFocused)
        .modifier(ReaderKeyboardShortcuts(
            isEnabled: canPageWithKeyboard,
            previousPage: { turnPage(forward: false) },
            nextPage: { turnPage(forward: true) },
            toggleChrome: { chromeVisible.toggle() },
            escape: {
                if showEndCard {
                    showEndCard = false
                } else if showTOCPage {
                    showTOCPage = false
                } else if activeSheet != nil {
                    activeSheet = nil
                } else {
                    closeReader()
                }
            }
        ))
        .sheet(item: $activeSheet) { sheet in
            sheetContent(sheet)
                .environment(app)
                .onDisappear {
                    viewModel.refreshTranslationStaleness()
                }
        }
        .sensoryFeedback(.selection, trigger: pageIndex)
        .accessibilityAction(named: "下一页") { turnPage(forward: true) }
        .accessibilityAction(named: "上一页") { turnPage(forward: false) }
        .accessibilityAction(named: "显示或隐藏控制栏") { chromeVisible.toggle() }
    }

    /// Banners, capsule, chrome and sheets. Split from `readerCanvas` so neither
    /// expression alone exceeds the type-checker's budget.
    @ViewBuilder
    private func readerOverlays(metrics: LayoutMetrics) -> some View {
        if let message = translationErrorMessage {
            translationErrorBanner(message: message)
        }

        readerBanners()

        ReaderTranslationCapsule(
            viewModel: viewModel,
            operations: chapterBatch,
            isChromeVisible: chromeVisible,
            isTOCVisible: showTOCPage,
            metrics: metrics
        )
        .zIndex(5)

        if isPreparingBridge {
            bridgeLoadingPill(metrics: metrics)
        }

        chromeOverlay(metrics: metrics)
            .opacity(chromeVisible ? 1 : 0)
            .allowsHitTesting(chromeVisible)
            .animation(.spring(response: 0.34, dampingFraction: 0.92), value: chromeVisible)

        if !chromeVisible, viewModel.chapter != nil {
            hiddenFooter(metrics: metrics)
        }

        if showEndCard {
            endCard(metrics: metrics)
        }

        if showTOCPage {
            ReaderTOCDrawer(
                viewModel: viewModel,
                onClose: { showTOCPage = false },
                operations: chapterBatch
            )
            .transition(.move(edge: .leading).combined(with: .opacity))
            .zIndex(30)
        }
    }

    /// Split out of `body`: as one inline expression the reader canvas exceeded
    /// the type-checker's budget.
    private func readerCanvas(proxy: GeometryProxy) -> some View {
        let allowsWide = WideLayoutPolicy.allowsWide(
            horizontal: horizontalSizeClass,
            vertical: verticalSizeClass
        )
        let metrics = LayoutMetrics(
            size: proxy.size,
            safeArea: proxy.safeAreaInsets,
            allowsWide: allowsWide
        )
        // Explicit return: bindings above make this a multi-statement body.
        return ZStack {
            ReaderPagePaper(theme: theme).ignoresSafeArea()

            if let chapter = viewModel.chapter {
                readingLayer(chapter: chapter, metrics: metrics)
                    .opacity(viewModel.isLoading ? 0 : 1)
                    // opacity(0) still hit-tests: the previous chapter kept
                    // receiving taps and swipes while the next one loaded.
                    .allowsHitTesting(!viewModel.isLoading)
                    .id(viewModel.readingMode)
                    .transition(.opacity)
                if let bridge {
                    bridgeLayer(bridge, metrics: metrics)
                        .transition(.opacity)
                        .zIndex(6)
                }
                if viewModel.isLoading {
                    loadingOverlay
                }
            } else if viewModel.isLoading {
                loadingOverlay
            } else if let error = viewModel.errorMessage {
                errorOverlay(message: error)
            } else {
                loadingOverlay
            }

            readerOverlays(metrics: metrics)

            if let turn = chapterTurn {
                ChapterTurnCurtain(theme: theme, targetChapter: turn.targetChapter)
                    .transition(chapterTurnTransition(for: turn.direction))
                    .zIndex(25)
                    .allowsHitTesting(true)
            }

            // A separate child keeps this already-huge body expression
            // type-checkable. The reader is a separate presentation, so the
            // root-level toast host is never visible from in here.
            ReaderToastLayer()
                .zIndex(40)
        }
        .sheet(item: $glossaryEditorRequest) { request in
            GlossaryTermEditor(
                term: request.term,
                defaultNovelCode: viewModel.novel.code,
                isNew: request.isNew
            ) { term in
                if request.isNew {
                    app.glossary.add(term)
                    app.showToast("已加入术语表 · \(term.source)", symbol: "character.book.closed.fill")
                } else {
                    app.glossary.update(term)
                    app.showToast("术语已更新 · \(term.source)", symbol: "character.book.closed.fill")
                }
                viewModel.refreshTranslationStaleness()
            }
            .environment(app)
        }
        .animation(.easeInOut(duration: 0.22), value: showTOCPage)
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18),
            value: viewModel.readingMode
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16),
            value: translationErrorMessage
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16),
            value: readerErrorMessage
        )
        .contentShape(Rectangle())
        .simultaneousGesture(
            SpatialTapGesture()
                .onEnded { value in
                    handleTap(at: value.location, metrics: metrics)
                }
        )
        .task {
            await viewModel.start()
            keyboardFocused = true
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-readerTOC") {
                showTOCPage = true
            }
            if ProcessInfo.processInfo.arguments.contains("-readerSettings") {
                activeSheet = .settings
            }
            if ProcessInfo.processInfo.arguments.contains("-autotranslate") {
                await viewModel.translateCurrentChapter()
                if viewModel.translation != nil {
                    viewModel.switchMode(.bilingual)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-bilingual"),
               viewModel.translation != nil {
                viewModel.switchMode(.bilingual)
            }
            if ProcessInfo.processInfo.arguments.contains("-translationMode"),
               viewModel.translation != nil {
                viewModel.switchMode(.translation)
            }
            if ProcessInfo.processInfo.arguments.contains("-autopage") {
                for _ in 0..<30 where pages.isEmpty {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try? await Task.sleep(for: .milliseconds(400))
                turnPage(forward: true)
            }
            if ProcessInfo.processInfo.arguments.contains("-bridgeDemo") {
                for _ in 0..<30 where pages.isEmpty {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try? await Task.sleep(for: .milliseconds(400))
                pageIndex = max(0, pages.count - 1)
                try? await Task.sleep(for: .milliseconds(300))
                advanceToNextChapter()
                if ProcessInfo.processInfo.arguments.contains("-bridgeAdvance") {
                    try? await Task.sleep(for: .seconds(2))
                    turnPage(forward: true)
                }
            }
            #endif
        }
        .task(id: paginationKey(metrics)) {
            await paginate(metrics: metrics)
        }
        .onChange(of: viewModel.currentChapterIndex) { _, newValue in
            showEndCard = false
            activeSheet = nil
            pendingReadingMode = nil
            bridge = nil
            bridgeSuppressedChapter = nil
            if let pending = pendingBridgeOffsetChapter, pending == newValue {
                pendingBridgeOffsetChapter = nil
            } else {
                pendingBridgeOffsetChapter = nil
                pageOffset = 0
            }
        }
        .onChange(of: viewModel.readingMode) { _, _ in
            lastFraction = pageCount > 1 ? Double(pageIndex) / Double(pageCount - 1) : 0
            bridge = nil
            pageOffset = 0
            pendingBridgeOffsetChapter = nil
        }
        .onChange(of: viewModel.translation?.createdAt) { _, _ in
            lastFraction = pageCount > 1 ? Double(pageIndex) / Double(pageCount - 1) : 0
        }
        .onAppear {
            currentPagesPerSpread = metrics.pagesPerSpread
            readerMetrics = metrics
        }
        .onChange(of: proxy.size) { _, _ in
            readerMetrics = metrics
        }
        .onChange(of: metrics.pagesPerSpread) { _, newValue in
            currentPagesPerSpread = newValue
        }
        .onChange(of: pageIndex) { _, _ in
            if pageIndex < max(0, pages.count - 1) {
                bridgeSuppressedChapter = nil
            }
            if let metrics = readerMetrics {
                maybePreviewBridge(metrics: metrics)
            }
        }
        .onChange(of: pages.count) { _, _ in
            if let metrics = readerMetrics {
                maybePreviewBridge(metrics: metrics)
            }
        }
        .onChange(of: showTOCPage) { _, shown in
            keyboardFocused = !shown
        }
        .onChange(of: activeSheet) { _, sheet in
            keyboardFocused = sheet == nil
        }
        .onChange(of: showEndCard) { _, shown in
            keyboardFocused = !shown
        }
        .onChange(of: lastRenderedChapter) { _, rendered in
            chapterPageReady(rendered)
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            guard message != nil else { return }
            finishChapterTurnNow()
        }
        .modifier(ReaderFailureClaim(failure: $actionFailure))
        .onDisappear { handleDisappear() }
    }

    // MARK: Reading area

    @ViewBuilder
    private func readingLayer(chapter: Chapter, metrics: LayoutMetrics) -> some View {
        if viewModel.readingMode == .bilingual {
            BilingualReadingView(
                translation: viewModel.translation,
                chapter: chapter,
                typography: typography,
                topInset: metrics.topInset,
                bottomInset: metrics.bottomInset,
                horizontalInset: metrics.horizontalInset,
                pages: pages,
                sourceText: viewModel.sourceText,
                pageIndex: $pageIndex,
                onPageChanged: { index, count in
                    pageCount = count
                    lastFraction = count > 1 ? Double(index) / Double(count - 1) : 0
                    viewModel.updateCurrentPage(index, count: count)
                },
                onRequestTranslation: { viewModel.requestTranslation() },
                allowsTermSelection: canSelectTerm,
                termMenuTitle: { termMenuTitle(for: $0) },
                onTermSelection: handleTermSelection,
                hasPreviousChapter: viewModel.hasPreviousChapter,
                hasNextChapter: viewModel.hasNextChapter,
                previousChapterIndex: viewModel.previousChapterIndex,
                nextChapterIndex: viewModel.nextChapterIndex,
                onPreviousChapter: { advanceToPreviousChapter() },
                onPreviousChapterStart: { advanceToPreviousChapter(atStart: true) },
                onNextChapter: { advanceToNextChapter() }
            )
        } else {
            pagedLayer(metrics: metrics)
        }
    }

    @ViewBuilder
    private func bridgeLayer(_ bridge: ChapterBridge, metrics: LayoutMetrics) -> some View {
        if metrics.pagesPerSpread == 2 {
            let textHeight = max(40, metrics.contentSize.height - metrics.chapterOpeningHeight)
            HStack(alignment: .top, spacing: metrics.spreadGutter) {
                CoreTextPageView(
                    text: bridge.previousText,
                    slice: bridge.previousSlice,
                    typography: typography
                )
                .frame(width: metrics.contentSize.width, height: metrics.contentSize.height)
                .accessibilityLabel(ReaderTextLayout.pageText(bridge.previousText, slice: bridge.previousSlice))

                VStack(spacing: 0) {
                    ChapterOpeningView(
                        index: bridge.nextChapterIndex,
                        title: bridge.nextTitle,
                        typography: typography
                    )
                    .frame(
                        width: metrics.contentSize.width,
                        height: metrics.chapterOpeningHeight,
                        alignment: .topLeading
                    )
                    CoreTextPageView(
                        text: bridge.nextText,
                        slice: bridge.nextFirstSlice,
                        typography: typography
                    )
                    .frame(width: metrics.contentSize.width, height: textHeight)
                    .accessibilityLabel(ReaderTextLayout.pageText(bridge.nextText, slice: bridge.nextFirstSlice))
                }
                .frame(width: metrics.contentSize.width, alignment: .top)
            }
            .frame(width: metrics.spreadWidth, alignment: .center)
            .padding(.top, metrics.topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Opaque: this page replaces the live one, and without it the
            // previous chapter's last page showed through as doubled text.
            .background(ReaderPagePaper(theme: theme))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        if value.translation.width < -44 {
                            commitBridge(bridge)
                        } else if value.translation.width > 44 {
                            dismissBridge()
                        }
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("上一章最后页，衔接第 \(bridge.nextChapterIndex) 话")
        }
    }

    private func pagedLayer(metrics: LayoutMetrics) -> some View {
        PagedReader(
            pages: pages,
            fullText: displayText,
            typography: typography,
            chapterIndex: viewModel.currentChapterIndex,
            chapterTitle: viewModel.displayChapterHeadingTitle,
            openingHeight: metrics.chapterOpeningHeight,
            pageOffset: pageOffset,
            pageIndex: $pageIndex,
            generation: paginationGeneration,
            metrics: metrics,
            onPageChanged: { index, count in
                pageCount = count
                lastFraction = count > 1 ? Double(index) / Double(count - 1) : 0
                viewModel.updateCurrentPage(index, count: count)
            },
            onNextChapter: { advanceToNextChapter() },
            onPreviousChapter: { advanceToPreviousChapter() },
            onPreviousChapterStart: { advanceToPreviousChapter(atStart: true) },
            hasPreviousChapter: viewModel.hasPreviousChapter,
            hasNextChapter: viewModel.hasNextChapter,
            previousChapterIndex: viewModel.previousChapterIndex,
            nextChapterIndex: viewModel.nextChapterIndex,
            allowsTermSelection: canSelectTerm,
            termMenuTitle: { termMenuTitle(for: $0) },
            onTermSelection: handleTermSelection,
            onToggleChrome: {
                withAnimation(.easeInOut(duration: 0.22)) {
                    chromeVisible.toggle()
                }
            },
            onTextInteraction: noteTextInteraction
        )
        .opacity(pages.isEmpty ? 0 : 1)
    }

    // MARK: Chrome

    @ViewBuilder
    private func readerBanners() -> some View {
        if let message = readerErrorMessage {
            readerErrorBanner(message: message)
        }
        if let failure = actionFailure {
            actionFailureBanner(failure)
        }
    }

    /// Extracted so the reader body stays within the type-checker's budget.
    private func handleDisappear() {
        bridgePrepTask?.cancel()
        viewModel.cancelPrefetch()
        if app.translation.activity.isBusy {
            app.translation.cancel()
        }
    }

    private func chromeOverlay(metrics: LayoutMetrics) -> some View {
        VStack(spacing: 0) {
            topChrome(metrics: metrics)
            Spacer(minLength: 0)
            bottomChrome(metrics: metrics)
        }
    }

    private func topChrome(metrics: LayoutMetrics) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [scrimColor.opacity(0.92), scrimColor.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: metrics.safeArea.top + 66)
            .overlay(alignment: .bottom) {
                HStack(spacing: 11) {
                    Button {
                        closeReader()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.chromeTint)
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                            .background(Circle().fill(chromeButtonBackground))
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityLabel("返回")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.displayNovelTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                        Text(bridge == nil ? viewModel.displayChapterTitle : "上一章 · \(viewModel.displayChapterTitle)")
                            .font(.system(size: 13.5, weight: .semibold, design: .serif))
                            .foregroundStyle(theme.chromeTint)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 0) {
                        toolButton("list.bullet", label: "目录") {
                            showTOCPage = true
                        }
                        .keyboardShortcut("t", modifiers: .command)
                        toolDivider
                        moreMenu(metrics: metrics)
                    }
                    .padding(.horizontal, 2)
                    .frame(height: 36)
                    .background(Capsule().fill(chromeButtonBackground))
                    .overlay(
                        Capsule().stroke(theme.secondaryText.opacity(0.10), lineWidth: 0.55)
                    )
                }
                .padding(.leading, metrics.chromeLeading)
                .padding(.trailing, metrics.chromeTrailing)
                .padding(.bottom, 5)
            }
        }
        .ignoresSafeArea(edges: .top)
        .offset(y: chromeVisible ? 0 : -10)
    }

    private var toolDivider: some View {
        Rectangle()
            .fill(theme.secondaryText.opacity(0.14))
            .frame(width: 0.5, height: 16)
    }

    private func toolButton(_ symbol: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: min(toolIconSize, 17), weight: .medium))
                .foregroundStyle(tint ?? theme.chromeTint)
                .frame(width: 36, height: 36)
                .minimumHitTarget()
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .help(label)
        .accessibilityLabel(label)
    }

    private func moreMenu(metrics: LayoutMetrics) -> some View {
        Menu {
            Button {
                activeSheet = .settings
            } label: {
                Label("阅读设置", systemImage: "textformat.size")
            }
            Button {
                activeSheet = .glossary
            } label: {
                Label("术语表", systemImage: "character.book.closed")
            }
            Divider()
            Button {
                openURL(viewModel.novel.webURL)
            } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: min(toolIconSize, 17), weight: .medium))
                .foregroundStyle(theme.chromeTint)
                .frame(width: 36, height: 36)
                .minimumHitTarget()
                .contentShape(Rectangle())
        }
        .iconMenuStyle()
        .frame(width: 36, height: 36, alignment: .center)
        .minimumHitTarget()
        .contentShape(Rectangle())
        .help("更多操作")
        .accessibilityLabel("更多操作")
    }

    private func readingModeBar(metrics: LayoutMetrics) -> some View {
        let compact = metrics.size.width < 400
        return HStack(spacing: 8) {
            readingModeSwitch(compact: compact)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: metrics.pagesPerSpread == 2 ? metrics.spreadWidth : .infinity)
        .frame(maxWidth: .infinity)
        .padding(.leading, metrics.chromeLeading)
        .padding(.trailing, metrics.chromeTrailing)
    }

    private func readingModeSwitch(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(ReadingMode.allCases) { mode in
                let selected = (pendingReadingMode ?? viewModel.readingMode) == mode
                Button {
                    selectReadingMode(mode)
                } label: {
                    Text(mode == .bilingual ? "对照" : mode.label)
                        .font(.system(size: compact ? min(modeCompactLabelSize, 14) : min(modeLabelSize, 15),
                                      weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? theme.accent : theme.secondaryText.opacity(0.9))
                        .frame(minWidth: compact ? 31 : 38)
                        .padding(.horizontal, compact ? 3 : 6)
                        .frame(height: 36)
                        .minimumHitTarget()
                        .background {
                            if selected {
                                Capsule().fill(theme.accent.opacity(theme.isDark ? 0.18 : 0.11))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.95))
                .accessibilityLabel(mode == .bilingual ? "对照" : mode.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(chromeButtonBackground))
        .overlay(Capsule().stroke(theme.secondaryText.opacity(0.12), lineWidth: 0.55))
        .animation(.easeInOut(duration: 0.16), value: pendingReadingMode ?? viewModel.readingMode)
    }

    private func translationButtonTitle(compact: Bool) -> String {
        if app.translation.activity.isBusy, !app.translation.isBusyWithPrefetch {
            return "翻译中…"
        }
        if viewModel.translation == nil { return compact ? "翻译" : "翻译本章" }
        if viewModel.translationIsStale {
            return compact ? "更新后重译" : "更新术语后重译"
        }
        return compact ? "重译" : "重新翻译本章"
    }

    private func selectReadingMode(_ mode: ReadingMode) {
        if mode == .original {
            pendingReadingMode = nil
            viewModel.switchMode(.original)
            return
        }
        guard pendingReadingMode == nil else { return }
        if viewModel.translation != nil {
            viewModel.switchMode(mode)
            return
        }
        // An explicit translation is already running: the tap cannot do anything
        // useful, so make that visible instead of silently returning.
        if app.translation.activity.isBusy, !app.translation.isBusyWithPrefetch {
            app.showToast("正在翻译本章，请稍候", symbol: "hourglass")
            return
        }
        if app.translation.activity.isBusy {
            // A running prefetch always yields to an explicit user request.
            guard app.translation.isBusyWithPrefetch else { return }
            viewModel.cancelPrefetch()
        }
        guard app.modelStore.isInstalled else {
            app.showToast("请先在设置中安装翻译模型", symbol: "cpu")
            return
        }
        pendingReadingMode = mode
        Task {
            await viewModel.translateCurrentChapter()
            if viewModel.translation != nil, pendingReadingMode == mode {
                viewModel.switchMode(mode)
            }
            pendingReadingMode = nil
        }
    }

    private func bottomChrome(metrics: LayoutMetrics) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [scrimColor.opacity(0), scrimColor],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 20)

            VStack(spacing: 8) {
                readingModeBar(metrics: metrics)

                HStack(spacing: 14) {
                    Button {
                        turnPage(forward: false)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 40, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.9))
                    .foregroundStyle(theme.chromeTint)
                    .disabled(
                        bridge == nil
                            && (activePageCount == 0
                                || (activePageIndex == 0 && !viewModel.hasPreviousChapter))
                    )
                    .help("上一页")
                    .accessibilityLabel("上一页")

                    Spacer(minLength: 8)

                    VStack(spacing: 5) {
                        Text(pageLabel(metrics: metrics))
                            .font(.system(size: 13, weight: .medium, design: .serif))
                            .foregroundStyle(theme.chromeTint)
                        CombinedProgress(
                            chapterFraction: viewModel.chapterFraction,
                            pageFraction: activePageCount > 1
                                ? Double(activePageIndex) / Double(activePageCount - 1)
                                : 0,
                            totalChapters: max(1, viewModel.toc.count),
                            tint: theme.accent,
                            track: theme.secondaryText.opacity(0.20)
                        )
                        .frame(maxWidth: 280)
                        Text(runningFooterText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.secondaryText.opacity(0.72))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        turnPage(forward: true)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 40, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.9))
                    .foregroundStyle(theme.chromeTint)
                    .disabled(
                        bridge == nil
                            && (activePageCount == 0
                                || (activePageIndex + max(1, viewModel.readingMode == .bilingual ? 1 : currentPagesPerSpread) >= activePageCount
                                    && !viewModel.hasNextChapter))
                    )
                    .help("下一页")
                    .accessibilityLabel("下一页")
                }
                .frame(maxWidth: metrics.pagesPerSpread == 2 ? metrics.spreadWidth : .infinity)
                .frame(maxWidth: .infinity)
                .padding(.leading, metrics.chromeLeading)
                .padding(.trailing, metrics.chromeTrailing)
            }
            .padding(.top, 5)
            .padding(.bottom, max(9, metrics.safeArea.bottom + 5))
            .frame(maxWidth: .infinity)
            .background(scrimColor)
        }
        .ignoresSafeArea(edges: .bottom)
        .offset(y: chromeVisible ? 0 : 10)
    }

    private var runningFooterText: String {
        if bridge != nil {
            return "上一章 · 下一章"
        }
        if viewModel.readingMode == .bilingual {
            return "\(viewModel.translation?.language.promptName ?? "对照") · 左右对照"
        }
        return viewModel.displayChapterTitle
    }

    private func hiddenFooter(metrics: LayoutMetrics) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 6) {
                Text(pageLabel(metrics: metrics))
                    .font(.system(size: 11, weight: .medium, design: .serif))
                    .foregroundStyle(theme.secondaryText.opacity(0.55))
                if viewModel.readingMode == .bilingual {
                    Text("· 对照")
                        .foregroundStyle(theme.secondaryText.opacity(0.38))
                }
            }
            .padding(.bottom, max(9, metrics.safeArea.bottom + 3))
        }
        .allowsHitTesting(false)
    }

    private func pageLabel(metrics: LayoutMetrics) -> String {
        if let bridge {
            return "第 \(bridge.previousChapterIndex) 话 → 第 \(bridge.nextChapterIndex) 话"
        }
        guard !pages.isEmpty else { return "第 \(viewModel.currentChapterIndex) 话" }
        if viewModel.readingMode == .bilingual {
            return "\(min(pageIndex + 1, pages.count)) / \(pages.count)"
        }
        if metrics.pagesPerSpread > 1 {
            let start = pageIndex + 1
            let end = min(pageIndex + metrics.pagesPerSpread, pages.count)
            return end > start ? "\(start)–\(end) / \(pages.count)" : "\(start) / \(pages.count)"
        }
        return "\(min(pageIndex + 1, pages.count)) / \(pages.count)"
    }

    private var chromeButtonBackground: Color {
        theme.isDark ? Color.white.opacity(0.075) : Color.white.opacity(0.42)
    }

    private var scrimColor: Color {
        theme.isDark ? Color(hex: 0x121211) : theme.background
    }

    // MARK: Overlays

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(theme.accent)
            Text("正在翻开这一话…")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.secondaryText)
        }
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(theme.accent)
            Text("这一页暂时没有送达")
                .font(Typo.bookTitle(19))
                .foregroundStyle(theme.text)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .frame(maxWidth: 300)
            Button("重试") {
                Task { await viewModel.retry() }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(28)
    }

    private func bridgeLoadingPill(metrics: LayoutMetrics) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(theme.accent)
                Text("正在衔接下一话…")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.text)
                Button("取消") {
                    cancelBridgePreparation()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accent)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(theme.secondaryText.opacity(0.18), lineWidth: 0.6))
            .padding(.bottom, max(112, metrics.safeArea.bottom + 102))
        }
        .transition(.opacity)
    }

    private func translationErrorBanner(message: String) -> some View {
        readerBanner(symbol: "exclamationmark.triangle", message: message) {
            await viewModel.translateCurrentChapter()
        }
    }

    private func readerErrorBanner(message: String) -> some View {
        readerBanner(symbol: "wifi.exclamationmark", message: message) {
            await viewModel.retry()
        }
    }

    private func readerBanner(symbol: String, message: String, retry: @escaping () async -> Void) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 9) {
                Image(systemName: symbol)
                Text(message)
                    .lineLimit(2)
                Button("重试") {
                    Task { await retry() }
                }
                .font(.system(size: 11, weight: .semibold))
            }
            .font(.system(size: 11))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 116)
        }
        .transition(.opacity.combined(with: .offset(y: 6)))
    }

    /// Inline, dismissible failure card for actions taken inside the reader
    /// (saving a translation, clearing it, …). Placed at the top so it never
    /// collides with the bottom banners, the translation pill or toasts.
    private func actionFailureBanner(_ failure: AppFailure) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Palette.vermilion)
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.text)
                    Text(failure.message)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(3)
                }
                Spacer(minLength: 8)
                if let retry = failure.retry {
                    Button("重试") {
                        withAnimation(.easeOut(duration: 0.2)) { actionFailure = nil }
                        retry()
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { actionFailure = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .accessibilityLabel("关闭提示")
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(theme.secondaryText.opacity(0.16), lineWidth: 0.6)
                    )
            )
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .transition(.opacity.combined(with: .offset(y: -6)))
    }

    private func endCard(metrics: LayoutMetrics) -> some View {
        ZStack {
            (theme.isDark ? Color.black : Color.white)
                .opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { showEndCard = false }
                .accessibilityHidden(true)
            VStack(spacing: 12) {
                Text("读到这里了")
                    .font(Typo.display(25))
                    .foregroundStyle(theme.text)
                Text("《\(viewModel.displayNovelTitle)》已经读到最后一话。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.secondaryText)
                    .multilineTextAlignment(.center)
                HStack(spacing: 9) {
                    Button("标记读完") {
                        viewModel.finish()
                        app.showToast("已标记为读完", symbol: "checkmark.circle.fill")
                        showEndCard = false
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button("返回目录") {
                        showTOCPage = true
                        showEndCard = false
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                .padding(.top, 4)
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(theme.isDark ? Color(hex: 0x23211E) : Color(hex: 0xFFFCF5))
                    .shadow(color: .black.opacity(0.2), radius: 28, y: 14)
            )
            .overlay(alignment: .topTrailing) {
                Button {
                    showEndCard = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.9, dim: 0.7))
                .help("关闭")
                .accessibilityLabel("关闭")
            }
        }
        .accessibilityAction(named: "关闭") { showEndCard = false }
    }

    // MARK: Interactions

    private var canPageWithKeyboard: Bool {
        viewModel.chapter != nil && !showEndCard && !showTOCPage && activeSheet == nil
    }

    private func handleTap(at location: CGPoint, metrics: LayoutMetrics) {
        // Selecting text is the primary gesture inside the page. The text
        // views report touch-down here so a click that belongs to a selection
        // (or a double-click) does not also turn the page.
        guard Date().timeIntervalSince(lastTextInteraction) > 0.25 else { return }
        guard !showEndCard, !showTOCPage, activeSheet == nil else { return }
        let width = metrics.size.width
        let topChromeHeight = metrics.safeArea.top + 76
        let bottomChromeHeight = metrics.safeArea.bottom + 112
        if location.y < topChromeHeight || location.y > metrics.size.height - bottomChromeHeight {
            return
        }
        if location.x < width * 0.27 {
            turnPage(forward: false)
        } else if location.x > width * 0.73 {
            turnPage(forward: true)
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                chromeVisible.toggle()
            }
        }
    }

    private func turnPage(forward: Bool) {
        guard chapterTurn == nil else { return }
        if let bridge {
            if forward {
                commitBridge(bridge)
            } else {
                dismissBridge()
            }
            return
        }
        if showEndCard { showEndCard = false; return }

        if viewModel.readingMode == .bilingual {
            guard !pages.isEmpty else { return }
            if forward {
                if pageIndex + 1 < pages.count {
                    pageIndex += 1
                } else {
                    advanceToNextChapter()
                    return
                }
            } else {
                if pageIndex > 0 {
                    pageIndex -= 1
                } else {
                    advanceToPreviousChapter()
                    return
                }
            }
            viewModel.updateCurrentPage(pageIndex, count: pages.count)
            lastFraction = pages.count > 1 ? Double(pageIndex) / Double(pages.count - 1) : 0
            return
        }

        guard !pages.isEmpty else { return }
        let step = max(1, currentPagesPerSpread)
        if forward {
            if pageIndex + step < pages.count {
                pageIndex += step
            } else {
                advanceToNextChapter()
                return
            }
        } else {
            if pageIndex - step >= 0 {
                pageIndex -= step
            } else {
                advanceToPreviousChapter()
                return
            }
        }
        viewModel.updateCurrentPage(pageIndex, count: pages.count)
        pageCount = pages.count
        lastFraction = pages.count > 1 ? Double(pageIndex) / Double(pages.count - 1) : 0
    }

    private func advanceToNextChapter() {
        guard chapterTurn == nil else { return }
        if let bridge {
            commitBridge(bridge)
            return
        }
        guard viewModel.hasNextChapter else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                showEndCard = true
            }
            return
        }
        // No early return while a preview is preparing: `prepareBridge` with
        // advanceOnFallback falls through to a normal advance, whereas returning
        // here made taps and swipes do nothing for up to a minute.
        let canBridge = viewModel.readingMode != .bilingual
            && currentPagesPerSpread == 2
            && pageIndex >= max(0, pages.count - 1)
            && (pageIndex - pageOffset).isMultiple(of: currentPagesPerSpread)
            && readerMetrics != nil
        if canBridge, let metrics = readerMetrics {
            bridgePrepCancelled = false
            bridgePrepTask = Task { await prepareBridge(metrics: metrics, advanceOnFallback: true) }
            return
        }
        advanceToNextChapterNormally()
    }

    private func advanceToNextChapterNormally() {
        guard viewModel.hasNextChapter else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                showEndCard = true
            }
            return
        }
        beginChapterTurn(direction: .next, target: viewModel.nextChapterIndex)
        bridge = nil
        pageOffset = 0
        pendingBridgeOffsetChapter = nil
        // `lastFraction` is only used while the chapter stays the same. Zeroing
        // it here made a *failed* advance jump to page 1 on the next re-layout,
        // because the page never actually changed.
        Task { await viewModel.nextChapter() }
    }

    private func advanceToPreviousChapter(atStart: Bool = false) {
        guard chapterTurn == nil else { return }
        guard viewModel.hasPreviousChapter else { return }
        beginChapterTurn(direction: .previous, target: viewModel.previousChapterIndex)
        bridge = nil
        pageOffset = 0
        pendingBridgeOffsetChapter = nil
        Task { await viewModel.previousChapter(atStart: atStart) }
    }

    private func maybePreviewBridge(metrics: LayoutMetrics) {
        guard bridge == nil,
              !isPreparingBridge,
              bridgeSuppressedChapter != viewModel.currentChapterIndex,
              viewModel.readingMode != .bilingual,
              viewModel.hasNextChapter,
              currentPagesPerSpread == 2,
              !pages.isEmpty,
              pageIndex >= max(0, pages.count - 1),
              (pageIndex - pageOffset).isMultiple(of: currentPagesPerSpread) else { return }
        bridgePrepCancelled = false
        bridgePrepTask = Task { await prepareBridge(metrics: metrics, advanceOnFallback: false) }
    }

    /// Explicit user cancellation of the cross-chapter bridge. It must not be
    /// mistaken for the "advance anyway" fallback.
    private func cancelBridgePreparation() {
        bridgePrepCancelled = true
        bridgePrepTask?.cancel()
        bridgePrepTask = nil
    }

    @MainActor
    private func prepareBridge(metrics: LayoutMetrics, advanceOnFallback: Bool) async {
        guard !isPreparingBridge, bridge == nil,
              let lastSlice = pages.last,
              let position = viewModel.toc.firstIndex(where: { $0.index == viewModel.currentChapterIndex }),
              position + 1 < viewModel.toc.count else {
            if advanceOnFallback {
                advanceToNextChapterNormally()
            } else {
                bridgeSuppressedChapter = viewModel.currentChapterIndex
            }
            return
        }
        let sourceChapter = viewModel.currentChapterIndex
        let sourcePageIndex = pageIndex
        let nextEntry = viewModel.toc[position + 1]

        isPreparingBridge = true
        defer { isPreparingBridge = false }

        do {
            let nextChapter = try await app.repository.chapter(
                novel: viewModel.novel,
                index: nextEntry.index,
                fallbackTitle: nextEntry.title
            )
            guard viewModel.currentChapterIndex == sourceChapter,
                  pageIndex == sourcePageIndex,
                  pageIndex >= max(0, pages.count - 1) else { return }

            var nextText = nextChapter.plainText
            if viewModel.readingMode == .translation {
                let cached = await app.translationStore.load(
                    code: viewModel.novel.code,
                    index: nextEntry.index,
                    language: viewModel.translationLanguage
                )
                let target = cached?.targetText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !target.isEmpty else {
                    if advanceOnFallback {
                        advanceToNextChapterNormally()
                    } else {
                        bridgeSuppressedChapter = sourceChapter
                    }
                    return
                }
                nextText = target
            }

            let nextPages = ReaderTextLayout.paginate(
                text: nextText,
                typography: typography,
                size: metrics.contentSize,
                firstPageHeight: metrics.contentSize.height - metrics.chapterOpeningHeight
            )
            guard nextPages.count > 1, let first = nextPages.first else {
                if advanceOnFallback {
                    advanceToNextChapterNormally()
                } else {
                    bridgeSuppressedChapter = sourceChapter
                }
                return
            }

            let prepared = ChapterBridge(
                previousChapterIndex: sourceChapter,
                previousTitle: viewModel.displayChapterTitle,
                previousText: displayText,
                previousSlice: lastSlice,
                previousPageNumber: pages.count,
                nextChapterIndex: nextEntry.index,
                nextTitle: viewModel.displayChapterTitle(
                    for: nextEntry.index,
                    original: ChapterTitleResolver.displayTitle(
                        loaded: nextChapter.title,
                        toc: nextEntry.title,
                        index: nextEntry.index
                    ) ?? nextEntry.title
                ),
                nextText: nextText,
                nextFirstSlice: first,
                nextPageCount: nextPages.count
            )
            showEndCard = false
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.20)) {
                bridge = prepared
            }
            withAnimation(.easeOut(duration: 0.18)) {
                chromeVisible = true
            }
        } catch {
            if Task.isCancelled || bridgePrepCancelled {
                bridgePrepCancelled = false
                bridgeSuppressedChapter = sourceChapter
                return
            }
            if advanceOnFallback {
                advanceToNextChapterNormally()
            } else {
                bridgeSuppressedChapter = sourceChapter
            }
        }
    }

    private func commitBridge(_ bridge: ChapterBridge) {
        guard !isPreparingBridge else { return }
        pendingBridgeOffsetChapter = bridge.nextChapterIndex
        pageOffset = 1
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18)) {
            self.bridge = nil
        }
        Task {
            await viewModel.loadChapter(index: bridge.nextChapterIndex, initialPage: 1)
            if viewModel.currentChapterIndex != bridge.nextChapterIndex {
                pageOffset = 0
                pendingBridgeOffsetChapter = nil
            }
        }
    }

    private func dismissBridge() {
        guard bridge != nil else { return }
        bridgeSuppressedChapter = viewModel.currentChapterIndex
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18)) {
            bridge = nil
        }
        pageOffset = 0
        pendingBridgeOffsetChapter = nil
    }

    // MARK: Chapter turn

    private func beginChapterTurn(direction: ChapterTurnDirection, target: Int?) {
        guard let target else { return }
        let token = UUID()
        chapterTurnToken = token
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.9)
        ) {
            chapterTurn = ChapterTurn(
                direction: direction,
                targetChapter: target,
                startedAt: Date()
            )
        }
        // Safety net: a chapter that never paginates must not leave the reader
        // under a permanent sheet of paper.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard chapterTurnToken == token, chapterTurn?.targetChapter == target else { return }
            finishChapterTurnNow()
        }
    }

    private func chapterPageReady(_ rendered: Int?) {
        guard let turn = chapterTurn,
              rendered == turn.targetChapter,
              !viewModel.isLoading else { return }
        let elapsed = Date().timeIntervalSince(turn.startedAt)
        let delay = max(0, 0.3 - elapsed)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard chapterTurn?.targetChapter == turn.targetChapter else { return }
            finishChapterTurnNow()
        }
    }

    private func finishChapterTurnNow() {
        guard chapterTurn != nil else { return }
        // Fade the sheet away instead of sliding it out: a second horizontal
        // slide read as turning two pages.
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.24)) {
            chapterTurn = nil
        }
    }

    private func chapterTurnTransition(for direction: ChapterTurnDirection) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch direction {
        case .next:
            return .asymmetric(insertion: .move(edge: .trailing), removal: .opacity)
        case .previous:
            return .asymmetric(insertion: .move(edge: .leading), removal: .opacity)
        }
    }

    private var translationErrorMessage: String? {
        if let error = viewModel.translationError { return error }
        // A failed prefetch or title is speculative: the chapter itself may be
        // perfectly fine, so it must not raise a persistent red banner.
        if case .failed(let message) = app.translation.activity,
           !app.translation.lastFailureWasBackground {
            return message
        }
        return nil
    }

    private var readerErrorMessage: String? {
        guard viewModel.chapter != nil else { return nil }
        return viewModel.errorMessage
    }

    private func noteTextInteraction() {
        lastTextInteraction = .now
    }

    private func closeReader() {
        viewModel.updateCurrentPage(pageIndex, count: pages.count)
        app.library.updateProgress(
            code: viewModel.novel.code,
            chapterIndex: viewModel.currentChapterIndex,
            pageIndex: pageIndex,
            pageCount: pages.count
        )
        dismiss()
    }

    // MARK: Term selection

    private func termMenuTitle(for source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "加入术语表" }
        let existing = app.glossary.term(
            matchingSource: trimmed,
            novelCode: viewModel.novel.code
        )
        return existing == nil ? "加入术语表" : "编辑术语"
    }

    private func handleTermSelection(_ source: String) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = app.glossary.term(
            matchingSource: trimmed,
            novelCode: viewModel.novel.code
        )
        if let existing {
            glossaryEditorRequest = ReaderGlossaryEditorRequest(term: existing, isNew: false)
        } else {
            glossaryEditorRequest = ReaderGlossaryEditorRequest(
                term: GlossaryTerm(novelCode: viewModel.novel.code, source: trimmed),
                isNew: true
            )
        }
    }

    // MARK: Pagination

    private func paginationKey(_ metrics: LayoutMetrics) -> String {
        [
            "\(viewModel.currentChapterIndex)",
            viewModel.chapter?.fetchedAt.timeIntervalSince1970.description ?? "none",
            viewModel.readingMode.rawValue,
            viewModel.displayChapterHeadingTitle ?? "",
            viewModel.translation?.createdAt.timeIntervalSince1970.description ?? "none",
            // `themeRaw` is deliberately absent: colours do not change the
            // layout, and keeping it here repaginated the whole chapter on every
            // paper switch.
            "\(fontSize)", "\(lineSpacing)", typefaceRaw,
            "\(Int(metrics.contentSize.width))x\(Int(metrics.contentSize.height))",
            "spread:\(metrics.pagesPerSpread)",
            "offset:\(pageOffset)",
        ].joined(separator: "|")
    }

    private func paginate(metrics: LayoutMetrics) async {
        guard viewModel.chapter != nil else { return }
        let text = displayText
        guard !text.isEmpty else {
            pages = []
            pageCount = 0
            return
        }
        try? await Task.sleep(for: .milliseconds(16))
        guard !Task.isCancelled else { return }
        let newPages = ReaderTextLayout.paginate(
            text: text,
            typography: typography,
            size: metrics.contentSize,
            firstPageHeight: metrics.contentSize.height - metrics.chapterOpeningHeight
        )
        guard !newPages.isEmpty else { return }

        let chapterChanged = lastRenderedChapter != viewModel.currentChapterIndex
        let target: Int
        if chapterChanged {
            if viewModel.desiredInitialPage == Int.max {
                target = newPages.count - 1
            } else if let fraction = viewModel.savedPageProgress,
                      let savedCount = viewModel.savedPageCount,
                      savedCount != newPages.count {
                // The layout changed between sessions (window size, rotation,
                // font size), so the saved index points at different text.
                target = Int((fraction * Double(max(0, newPages.count - 1))).rounded())
            } else {
                target = min(max(0, viewModel.desiredInitialPage), newPages.count - 1)
            }
        } else {
            target = Int(round(lastFraction * Double(max(0, newPages.count - 1))))
        }
        var alignedTarget = min(max(0, target), newPages.count - 1)
        // The comparison view always shows one page per slice, even on a wide
        // canvas where the paged reader uses two-page spreads. Aligning its
        // page to a spread boundary pushed the last page down one (the
        // "previous chapter opens on the second-to-last page" bug).
        let spread = viewModel.readingMode == .bilingual ? 1 : metrics.pagesPerSpread
        if spread > 1 {
            let offset = min(max(0, pageOffset), max(0, newPages.count - 1))
            let relative = max(0, alignedTarget - offset)
            alignedTarget = min(
                offset + (relative / spread) * spread,
                newPages.count - 1
            )
        }
        pages = newPages
        pageCount = newPages.count
        pageIndex = alignedTarget
        lastRenderedChapter = viewModel.currentChapterIndex
        lastFraction = newPages.count > 1 ? Double(pageIndex) / Double(newPages.count - 1) : 0
        viewModel.setPageCount(newPages.count, page: alignedTarget)
        paginationGeneration = UUID()
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetContent(_ sheet: ReaderSheet) -> some View {
        switch sheet {
        case .glossary:
            NavigationStack {
                GlossaryView(novel: viewModel.novel, chapter: viewModel.chapter)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { activeSheet = nil }
                        }
                    }
            }
        case .settings:
            ReaderSettingsSheet()
        }
    }
}

// MARK: - Layout

struct LayoutMetrics {
    var size: CGSize
    var safeArea: EdgeInsets
    var allowsWide: Bool

    /// A true spread is only used on a landscape tablet/desktop canvas.
    /// iPad portrait, narrow Mac windows, and phones stay single-page.
    var pagesPerSpread: Int {
        allowsWide && size.width > size.height && size.width >= 720 ? 2 : 1
    }

    var spreadGutter: CGFloat {
        pagesPerSpread == 2 ? (size.width > 1100 ? 48 : 38) : 0
    }

    var headerInset: CGFloat {
        size.width > 700 ? 24 : 20
    }

    var horizontalInset: CGFloat {
        let safe = safeArea.leading + safeArea.trailing
        if size.width > 820 { return max(56, (size.width - safe - 680) / 2) }
        if size.width > 620 { return 24 + safe / 2 }
        return 20
    }

    var chromeLeading: CGFloat { headerInset + safeArea.leading }
    var chromeTrailing: CGFloat { headerInset + safeArea.trailing }

    var contentSize: CGSize {
        let height = max(160, size.height - safeArea.top - safeArea.bottom - 186)
        let safeWidth = size.width - safeArea.leading - safeArea.trailing
        if pagesPerSpread == 2 {
            // Let the spread use the actual pane instead of pinning it to a
            // 1000pt island. Keep a readable line-length ceiling and a
            // consistent outer margin so the page still feels like paper.
            let outer = max(56, min(120, safeWidth * 0.045))
            let available = min(safeWidth - outer * 2, 1_400)
            let column = min(600, max(230, (available - spreadGutter) / 2))
            return CGSize(width: column, height: height)
        }
        return CGSize(
            width: max(180, min(safeWidth - 2 * horizontalInset, 680)),
            height: height
        )
    }

    var spreadWidth: CGFloat {
        pagesPerSpread == 2
            ? contentSize.width * 2 + spreadGutter
            : contentSize.width
    }

    var topInset: CGFloat { safeArea.top + 68 }
    var bottomInset: CGFloat { safeArea.bottom + 104 }

    /// Space reserved for the chapter number/title block at the top of a
    /// chapter's first page. Pagination must use the same value so the text
    /// never runs underneath the opening block.
    var chapterOpeningHeight: CGFloat {
        let base: CGFloat = pagesPerSpread == 2 ? 104 : 118
        return min(base, max(62, contentSize.height * 0.34))
    }
}

// MARK: - Chapter opening

private struct ChapterOpeningView: View {
    let index: Int
    let title: String?
    let typography: ReaderTypography

    private var theme: ReaderTheme { typography.theme }

    private var resolvedTitle: String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if resolvedTitle == nil {
                Text("第 \(index) 话")
                    .font(Typo.bookTitle(27))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
            } else {
                Text("第 \(index) 话")
                    .font(.system(size: 10.5, weight: .semibold, design: .serif))
                    .tracking(1.4)
                    .foregroundStyle(theme.accent)
                    .lineLimit(1)
                Text(resolvedTitle ?? "")
                    .font(Typo.bookTitle(26))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .lineSpacing(1)
            }

            Rectangle()
                .fill(theme.accent.opacity(0.42))
                .frame(width: 30, height: 1)
                .padding(.top, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("第 \(index) 话 \(resolvedTitle ?? "")")
    }
}

private struct ChapterBridge {
    let previousChapterIndex: Int
    let previousTitle: String
    let previousText: String
    let previousSlice: PageSlice
    let previousPageNumber: Int
    let nextChapterIndex: Int
    let nextTitle: String?
    let nextText: String
    let nextFirstSlice: PageSlice
    let nextPageCount: Int
}

// MARK: - Paged reader

private struct PagedReader: View {
    let pages: [PageSlice]
    let fullText: String
    let typography: ReaderTypography
    let chapterIndex: Int
    let chapterTitle: String?
    let openingHeight: CGFloat
    let pageOffset: Int
    @Binding var pageIndex: Int
    let generation: UUID
    let metrics: LayoutMetrics
    let onPageChanged: (Int, Int) -> Void
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void
    let onPreviousChapterStart: () -> Void
    let hasPreviousChapter: Bool
    let hasNextChapter: Bool
    let previousChapterIndex: Int?
    let nextChapterIndex: Int?
    let allowsTermSelection: Bool
    let termMenuTitle: (String) -> String
    let onTermSelection: (String) -> Void
    let onToggleChrome: () -> Void
    let onTextInteraction: () -> Void

    @State private var scrollID: Int?
    @State private var isProgrammatic = false
    @State private var edgePull = ChapterEdgePullModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var perSpread: Int { metrics.pagesPerSpread }
    private var safeOffset: Int { min(max(0, pageOffset), max(0, pages.count - 1)) }
    private var spreadCount: Int {
        let visiblePages = max(0, pages.count - safeOffset)
        return max(1, (visiblePages + perSpread - 1) / perSpread)
    }
    private var currentSpread: Int {
        let relative = max(0, pageIndex - safeOffset)
        return min(spreadCount - 1, relative / perSpread)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<spreadCount, id: \.self) { spread in
                        spreadPage(spread)
                            .frame(width: metrics.size.width, height: metrics.size.height)
                            .id(spread)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .rotation3DEffect(
                                        .degrees(reduceMotion ? 0 : Double(phase.value) * 8.5),
                                        axis: (x: 0, y: 1, z: 0),
                                        anchor: phase.value < 0 ? .trailing : .leading,
                                        perspective: 0.34
                                    )
                                    .scaleEffect(reduceMotion ? 1 : 1 - min(1, abs(phase.value)) * 0.012)
                                    .opacity(1 - min(1, abs(phase.value)) * 0.04)
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrollID)
            .scrollIndicators(.hidden)
            // Always bounce horizontally so a single-spread chapter can still
            // be pulled toward its neighbours.
            .scrollBounceBehavior(.always)
            .modifier(
                ChapterEdgePullBridge(
                    model: edgePull,
                    canGoPrevious: hasPreviousChapter,
                    canGoNext: hasNextChapter,
                    onPreviousLastPage: onPreviousChapter,
                    onPreviousStart: onPreviousChapterStart,
                    onNext: onNextChapter
                )
            )
            .overlay {
                ChapterEdgePullOverlay(
                    model: edgePull,
                    theme: typography.theme,
                    previousChapterIndex: previousChapterIndex,
                    nextChapterIndex: nextChapterIndex
                )
            }
            .onAppear {
                scrollID = currentSpread
                DispatchQueue.main.async {
                    proxy.scrollTo(currentSpread, anchor: .center)
                }
            }
            .onChange(of: generation) { _, _ in
                edgePull.reset()
                scrollID = currentSpread
                isProgrammatic = true
                DispatchQueue.main.async {
                    proxy.scrollTo(currentSpread, anchor: .center)
                    DispatchQueue.main.async { isProgrammatic = false }
                }
            }
            .onChange(of: chapterIndex) { _, _ in
                edgePull.reset()
            }
            .onChange(of: pageIndex) { _, _ in
                let target = currentSpread
                guard scrollID != target else { return }
                isProgrammatic = true
                withAnimation(reduceMotion ? nil : .spring(response: 0.40, dampingFraction: 0.92)) {
                    proxy.scrollTo(target, anchor: .center)
                }
                scrollID = target
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                    isProgrammatic = false
                }
            }
            .onChange(of: scrollID) { _, newValue in
                guard let newValue, !isProgrammatic else { return }
                let newPageIndex = safeOffset + newValue * perSpread
                guard newPageIndex != pageIndex else { return }
                pageIndex = newPageIndex
                onPageChanged(newPageIndex, pages.count)
            }
        }
    }

    private func spreadPage(_ spread: Int) -> some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: metrics.spreadGutter) {
                ForEach(0..<perSpread, id: \.self) { column in
                    let pageIndex = safeOffset + spread * perSpread + column
                    if pageIndex < pages.count {
                        pageColumn(index: pageIndex, slice: pages[pageIndex])
                    } else {
                        Color.clear
                            .frame(width: metrics.contentSize.width, height: metrics.contentSize.height)
                    }
                }
            }
            .frame(width: metrics.spreadWidth, alignment: .center)
            .padding(.top, metrics.topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .leading) {
                pageEdge(leading: true)
            }
            .overlay(alignment: .trailing) {
                pageEdge(leading: false)
            }

            if perSpread == 2 {
                centerGutter
                    .padding(.top, metrics.topInset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            perSpread == 2
                ? "第 \(spread * perSpread + 1) 至 \(min((spread + 1) * perSpread, pages.count)) 页"
                : "第 \(spread + 1) 页"
        )
    }

    private func pageColumn(index: Int, slice: PageSlice) -> some View {
        let isOpening = index == 0
        let textHeight = max(
            40,
            metrics.contentSize.height - (isOpening ? openingHeight : 0)
        )
        return VStack(spacing: 0) {
            if isOpening {
                ChapterOpeningView(
                    index: chapterIndex,
                    title: chapterTitle,
                    typography: typography
                )
                .frame(
                    width: metrics.contentSize.width,
                    height: openingHeight,
                    alignment: .topLeading
                )
            }

            ReaderSelectableText(
                text: pageString(in: slice),
                typography: typography,
                fontSize: typography.fontSize,
                lineSpacing: typography.lineSpacing,
                paragraphSpacing: typography.paragraphSpacing,
                textColor: typography.theme.text,
                allowsTermAction: allowsTermSelection,
                termMenuTitle: termMenuTitle,
                onTermAction: onTermSelection,
                onInteraction: onTextInteraction,
                onTap: { point in
                    handlePageTap(at: point, index: index)
                }
            )
            .frame(width: metrics.contentSize.width, height: textHeight, alignment: .topLeading)

            if metrics.pagesPerSpread == 2 {
                Text(String(format: "%02d", index + 1))
                    .font(.system(size: 11, weight: .medium, design: .serif))
                    .foregroundStyle(typography.theme.secondaryText.opacity(0.42))
                    .frame(width: metrics.contentSize.width, alignment: index.isMultiple(of: 2) ? .leading : .trailing)
                    .padding(.top, 9)
            }
        }
        .frame(width: metrics.contentSize.width, alignment: .top)
    }

    private func pageString(in slice: PageSlice) -> String {
        var text = ReaderTextLayout.pageText(fullText, slice: slice)
        while text.hasSuffix("\n") || text.hasSuffix("\r") {
            text.removeLast()
        }
        return text
    }

    private func handlePageTap(at point: CGPoint, index: Int) {
        let ratio = min(max(0, point.x / max(1, metrics.contentSize.width)), 1)
        if perSpread == 1 {
            if ratio < 0.27 {
                goToPreviousPage()
            } else if ratio > 0.73 {
                goToNextPage()
            } else {
                onToggleChrome()
            }
            return
        }

        let isLeadingColumn = (index - safeOffset) % perSpread == 0
        if isLeadingColumn {
            if ratio < 0.27 {
                goToPreviousPage()
            } else {
                onToggleChrome()
            }
        } else {
            if ratio > 0.73 {
                goToNextPage()
            } else {
                onToggleChrome()
            }
        }
    }

    private func goToPreviousPage() {
        if pageIndex > safeOffset {
            pageIndex = max(safeOffset, pageIndex - perSpread)
            onPageChanged(pageIndex, pages.count)
        } else {
            onPreviousChapter()
        }
    }

    private func goToNextPage() {
        if pageIndex + perSpread < pages.count {
            pageIndex += perSpread
            onPageChanged(pageIndex, pages.count)
        } else {
            onNextChapter()
        }
    }

    @ViewBuilder
    private func pageEdge(leading: Bool) -> some View {
        if metrics.pagesPerSpread == 2 {
            LinearGradient(
                colors: leading
                    ? [.black.opacity(0.022), .clear]
                    : [.clear, .black.opacity(0.022)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 18)
            .padding(.top, metrics.topInset)
            .padding(.bottom, metrics.safeArea.bottom + 42)
            .allowsHitTesting(false)
        }
    }

    private var centerGutter: some View {
        BookGutter(theme: typography.theme, gutterWidth: metrics.spreadGutter)
            .frame(maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

/// A quiet, narrow spine crease. The shading lives entirely inside the
/// reserved gutter; unlike a broad overlay it never tints the text columns.
private struct BookGutter: View {
    let theme: ReaderTheme
    let gutterWidth: CGFloat

    private var light: Bool { !theme.isDark }
    private var shadow: Color { light ? theme.text : .black }
    private var creaseWidth: CGFloat { min(20, max(12, gutterWidth - 18)) }

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: shadow.opacity(light ? 0.006 : 0.035), location: 0.32),
                    .init(color: shadow.opacity(light ? 0.016 : 0.075), location: 0.50),
                    .init(color: shadow.opacity(light ? 0.006 : 0.035), location: 0.68),
                    .init(color: .clear, location: 1.00),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: creaseWidth)

        }
        .opacity(0.9)
    }
}

private struct CombinedProgress: View {
    let chapterFraction: Double
    let pageFraction: Double
    let totalChapters: Int
    let tint: Color
    let track: Color

    private var value: Double {
        min(1, (chapterFraction + pageFraction / Double(max(1, totalChapters))) )
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(tint)
                    .frame(width: max(2, geo.size.width * value))
            }
        }
        .frame(height: 2.5)
        .frame(maxWidth: 420)
    }
}

// MARK: - Bilingual

struct BilingualReadingView: View {
    let translation: ChapterTranslation?
    let chapter: Chapter
    let typography: ReaderTypography
    let topInset: CGFloat
    let bottomInset: CGFloat
    let horizontalInset: CGFloat
    let pages: [PageSlice]
    let sourceText: String
    @Binding var pageIndex: Int
    let onPageChanged: (Int, Int) -> Void
    let onRequestTranslation: () -> Void
    let allowsTermSelection: Bool
    let termMenuTitle: (String) -> String
    let onTermSelection: (String) -> Void
    let hasPreviousChapter: Bool
    let hasNextChapter: Bool
    let previousChapterIndex: Int?
    let nextChapterIndex: Int?
    let onPreviousChapter: () -> Void
    let onPreviousChapterStart: () -> Void
    let onNextChapter: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var visiblePage: Int? = 0
    @State private var edgePull = ChapterEdgePullModel()
    /// While a programmatic page change is animating, the ScrollView writes
    /// intermediate values back through `visiblePage`. Accepting those values
    /// retargets the scroll and can stop one page short (for example on a
    /// chapter that should open at its last page), so they are ignored until
    /// the requested page is actually reached.
    @State private var isSyncingPage = false
    @State private var pageSyncToken = UUID()

    private var theme: ReaderTheme { typography.theme }

    var body: some View {
        GeometryReader { geo in
            let wide = WideLayoutPolicy.allowsWide(
                horizontal: horizontalSizeClass,
                vertical: verticalSizeClass
            ) && geo.size.width >= 700 && geo.size.height >= 420
            Group {
                if let translation, !pages.isEmpty {
                    pager(translation: translation, size: geo.size, wide: wide)
                } else if translation != nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    missingTranslation
                }
            }
        }
    }

    private func pager(translation: ChapterTranslation, size: CGSize, wide: Bool) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, slice in
                    pageView(index: index, slice: slice, translation: translation, size: size, wide: wide)
                        .frame(width: size.width, height: size.height)
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $visiblePage)
        .scrollIndicators(.hidden)
        // The comparison view usually has as many pages as the chapter needs,
        // but a one-page chapter must still be pullable toward its neighbours.
        .scrollBounceBehavior(.always)
        .modifier(
            ChapterEdgePullBridge(
                model: edgePull,
                canGoPrevious: hasPreviousChapter,
                canGoNext: hasNextChapter,
                onPreviousLastPage: onPreviousChapter,
                onPreviousStart: onPreviousChapterStart,
                onNext: onNextChapter
            )
        )
        .overlay {
            ChapterEdgePullOverlay(
                model: edgePull,
                theme: theme,
                previousChapterIndex: previousChapterIndex,
                nextChapterIndex: nextChapterIndex
            )
        }
        .onAppear {
            syncPage(to: pageIndex, animated: false)
        }
        .onChange(of: visiblePage) { _, newValue in
            guard let newValue, pages.indices.contains(newValue) else { return }
            if isSyncingPage {
                // Clear the guard only once the requested page is on screen;
                // a timeout in `syncPage` covers a scroll that never gets there.
                if newValue == clamped(pageIndex, count: pages.count) {
                    isSyncingPage = false
                }
                return
            }
            if pageIndex != newValue {
                pageIndex = newValue
                onPageChanged(newValue, pages.count)
            }
        }
        .onChange(of: pageIndex) { _, newValue in
            syncPage(to: newValue, animated: true)
        }
        .onChange(of: pages.count) { _, _ in
            edgePull.reset()
            syncPage(to: pageIndex, animated: false)
        }
        .onChange(of: chapter.index) { _, _ in
            edgePull.reset()
        }
    }

    private func syncPage(to target: Int, animated: Bool) {
        let target = clamped(target, count: pages.count)
        guard visiblePage != target else {
            isSyncingPage = false
            return
        }
        let token = UUID()
        pageSyncToken = token
        isSyncingPage = true
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                visiblePage = target
            }
        } else {
            visiblePage = target
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if pageSyncToken == token {
                isSyncingPage = false
            }
        }
    }

    private func pageView(index: Int,
                          slice: PageSlice,
                          translation: ChapterTranslation,
                          size: CGSize,
                          wide: Bool) -> some View {
        ScrollView(.vertical) {
            if wide {
                widePageContent(index: index, slice: slice, translation: translation, size: size)
            } else {
                stackedPageContent(index: index, slice: slice, translation: translation, size: size)
            }
        }
        .scrollIndicators(.hidden)
        #if os(macOS)
        // The nested vertical scroll view consumes one direction of horizontal
        // trackpad swipes before the pager sees it. Wide pages are paginated to
        // fit, so trade their safety-net vertical scroll for reliable
        // horizontal paging and the chapter-edge pull. The stacked narrow
        // layout still needs to scroll: the translation can exceed the page.
        .scrollDisabled(wide)
        #endif
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private func widePageContent(index: Int,
                                 slice: PageSlice,
                                 translation: ChapterTranslation,
                                 size: CGSize) -> some View {
        let outer = max(56, min(120, size.width * 0.045))
        let contentWidth = min(size.width - outer * 2, 1_400)
        let gutter: CGFloat = size.width > 1_000 ? 54 : 44
        let columnWidth = min(600, max(220, (contentWidth - gutter) / 2))

        return VStack(alignment: .leading, spacing: 0) {
            if index == 0 {
                ChapterOpeningView(
                    index: chapter.index,
                    title: chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : chapter.title,
                    typography: typography
                )
                .padding(.bottom, 4)
            }

            HStack(alignment: .bottom, spacing: gutter) {
                languageHeading("原文", detail: "日本語", alignTrailing: false)
                    .frame(width: columnWidth, alignment: .leading)
                languageHeading("译文", detail: translation.language.promptName, alignTrailing: true)
                    .frame(width: columnWidth, alignment: .trailing)
            }
            .frame(width: contentWidth)
            .padding(.bottom, 12)
            .overlay(alignment: .bottom) { PageRule().opacity(0.45) }

            ZStack(alignment: .top) {
                // Two independent columns: source flows on the left,
                // translation flows on the right. No row pairing — forced
                // alignment broke whenever pagination split a paragraph.
                HStack(alignment: .top, spacing: gutter) {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(sourceParagraphs(in: slice).enumerated()), id: \.offset) { _, paragraph in
                            ReaderSelectableText(
                                text: paragraph,
                                typography: typography,
                                fontSize: typography.fontSize - 1.5,
                                lineSpacing: typography.lineSpacing,
                                textColor: theme.text.opacity(0.72),
                                allowsTermAction: allowsTermSelection,
                                termMenuTitle: termMenuTitle,
                                onTermAction: onTermSelection
                            )
                            .frame(width: columnWidth, alignment: .leading)
                        }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(targetParagraphs(in: slice, translation: translation).enumerated()), id: \.offset) { _, paragraph in
                            ReaderSelectableText(
                                text: paragraph.target,
                                typography: typography,
                                fontSize: typography.fontSize - 0.5,
                                lineSpacing: typography.lineSpacing + 1,
                                textColor: theme.text
                            )
                            .frame(width: columnWidth, alignment: .leading)
                        }
                    }
                }
                .frame(width: contentWidth, alignment: .center)
                .padding(.top, 20)

                BookGutter(theme: theme, gutterWidth: gutter)
                    .frame(maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            pageFooter(index: index, translation: translation, width: contentWidth)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, outer)
        .padding(.top, topInset + 10)
        .padding(.bottom, bottomInset + 84)
    }

    private func stackedPageContent(index: Int,
                                    slice: PageSlice,
                                    translation: ChapterTranslation,
                                    size: CGSize) -> some View {
        let sourceParagraphs = sourceParagraphs(in: slice)
        let targetParagraphs = targetParagraphs(in: slice, translation: translation)

        return VStack(alignment: .leading, spacing: 0) {
            if index == 0 {
                ChapterOpeningView(
                    index: chapter.index,
                    title: chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : chapter.title,
                    typography: typography
                )
                .padding(.bottom, 4)
            }

            HStack(alignment: .bottom) {
                Text("原文 · 译文")
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(theme.secondaryText)
                Spacer()
                Text(translation.language.promptName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.accent)
            }
            .padding(.bottom, 11)
            .overlay(alignment: .bottom) { PageRule().opacity(0.4) }

            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(sourceParagraphs.enumerated()), id: \.offset) { _, paragraph in
                    ReaderSelectableText(
                        text: paragraph,
                        typography: typography,
                        fontSize: typography.fontSize - 1.5,
                        lineSpacing: typography.lineSpacing,
                        textColor: theme.text.opacity(0.66),
                        allowsTermAction: allowsTermSelection,
                        termMenuTitle: termMenuTitle,
                        onTermAction: onTermSelection
                    )
                }
                Rectangle()
                    .fill(theme.accent.opacity(0.28))
                    .frame(width: 28, height: 1)
                ForEach(Array(targetParagraphs.enumerated()), id: \.offset) { _, paragraph in
                    ReaderSelectableText(
                        text: paragraph.target,
                        typography: typography,
                        fontSize: typography.fontSize,
                        lineSpacing: typography.lineSpacing + 1,
                        textColor: theme.text
                    )
                }
            }
            .padding(.top, 20)

            pageFooter(index: index, translation: translation, width: size.width - horizontalInset * 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalInset)
        .padding(.top, topInset + 10)
        .padding(.bottom, bottomInset + 84)
    }

    private func sourceParagraphs(in slice: PageSlice) -> [String] {
        ReaderTextLayout.pageText(sourceText, slice: slice)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func targetParagraphs(in slice: PageSlice,
                                  translation: ChapterTranslation) -> [TranslatedParagraph] {
        guard !sourceText.isEmpty else { return [] }
        let ns = sourceText as NSString
        var cursor = 0
        var starts: [(location: Int, paragraph: TranslatedParagraph)] = []

        for paragraph in translation.paragraphs {
            let source = paragraph.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { continue }
            let searchRange = NSRange(location: cursor, length: max(0, ns.length - cursor))
            let range = ns.range(of: source, options: [], range: searchRange)
            guard range.location != NSNotFound else { continue }
            starts.append((range.location, paragraph))
            cursor = range.location + range.length
        }

        let page = slice.range
        let pageEnd = page.location + page.length
        var selected = starts
            .filter { $0.location >= page.location && $0.location < pageEnd }
            .map(\.paragraph)

        if selected.isEmpty {
            selected = starts
                .filter { item in
                    let range = NSRange(location: item.location, length: (item.paragraph.source as NSString).length)
                    return NSIntersectionRange(range, slice.range).length > 0
                }
                .map(\.paragraph)
        }
        return selected
    }

    private func pageFooter(index: Int,
                            translation: ChapterTranslation,
                            width: CGFloat) -> some View {
        Group {
            if index == pages.count - 1 {
                HStack(spacing: 6) {
                    Text("本地译文")
                    Text("·")
                    Text(translation.modelName)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.secondaryText.opacity(0.5))
                .frame(width: max(0, width), alignment: .center)
                .padding(.top, 28)
            }
        }
    }

    private func languageHeading(_ title: String, detail: String, alignTrailing: Bool) -> some View {
        VStack(alignment: alignTrailing ? .trailing : .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .serif))
                .foregroundStyle(alignTrailing ? theme.accent : theme.secondaryText)
            Text(detail)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.secondaryText.opacity(0.55))
        }
    }

    private func clamped(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index), count - 1)
    }

    private var missingTranslation: some View {
        VStack(spacing: 14) {
            Image(systemName: "character.bubble")
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(theme.accent)
            Text("这一话还没有译文")
                .font(Typo.bookTitle(20))
                .foregroundStyle(theme.text)
            Button {
                onRequestTranslation()
            } label: {
                Text("翻译本章")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.isDark ? theme.background : Palette.cream)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.accent)
                    )
            }
            .buttonStyle(PressableStyle(scale: 0.97))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30)
        .padding(.top, topInset)
    }
}

/// Bottom toast layer for the reader. It is a separate `View` so the reader's
/// body stays within the type-checker's limits, and because the reader is its
/// own presentation the root-level host would be hidden behind it.
struct ReaderToastLayer: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let toast = app.toast {
                ToastView(message: toast)
                    .padding(.bottom, 122)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.text).post()
                        try? await Task.sleep(for: .seconds(2.6))
                        guard app.toast?.id == toast.id else { return }
                        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9)) {
                            app.toast = nil
                        }
                    }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9), value: app.toast?.id)
        .allowsHitTesting(false)
    }
}

/// Claims failures raised while the reader is presented. The root alert cannot
/// present over a `fullScreenCover`/`sheet`, so without this every failure that
/// happened during reading (saving a translation, clearing it, …) was dropped.
private struct ReaderFailureClaim: ViewModifier {
    @Binding var failure: AppFailure?
    @State private var reporter = AppErrorReporter.shared

    func body(content: Content) -> some View {
        content.onChange(of: reporter.current?.id) { _, _ in
            guard let next = reporter.current else { return }
            reporter.dismiss()
            withAnimation(.easeOut(duration: 0.2)) { failure = next }
        }
    }
}

/// Reading keyboard shortcuts. Extracted from the reader body so that
/// expression stays within the type-checker's limits.
private struct ReaderKeyboardShortcuts: ViewModifier {
    var isEnabled: Bool
    var previousPage: () -> Void
    var nextPage: () -> Void
    var toggleChrome: () -> Void
    var escape: () -> Void

    func body(content: Content) -> some View {
        content
            .onKeyPress(.leftArrow) { page { previousPage() } }
            .onKeyPress(.rightArrow) { page { nextPage() } }
            .onKeyPress(.space) { page { nextPage() } }
            .onKeyPress(.pageUp) { page { previousPage() } }
            .onKeyPress(.pageDown) { page { nextPage() } }
            .onKeyPress(.escape) {
                escape()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "hjkl")) { press in
                guard isEnabled else { return .ignored }
                switch press.characters {
                case "h": previousPage()
                case "l", "j": nextPage()
                case "k": toggleChrome()
                default: break
                }
                return .handled
            }
    }

    private func page(_ action: () -> Void) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        action()
        return .handled
    }
}

// MARK: - Translation capsule

/// Bottom-right capsule that carries every translate action and all translation
/// progress. Idle it is two buttons; while a run is active it becomes one
/// progress readout, so the page never grows a second floating element.
struct ReaderTranslationCapsule: View {
    let viewModel: ReaderViewModel
    let operations: BatchLibraryOperations
    let isChromeVisible: Bool
    let isTOCVisible: Bool
    let metrics: LayoutMetrics

    @Environment(AppEnvironment.self) private var app
    @AppStorage("reader.theme") private var themeRaw = ReaderTheme.washi.rawValue

    private var theme: ReaderTheme { ReaderTheme(rawValue: themeRaw) ?? .washi }

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer(minLength: 0)
                content
                    .opacity(hidesForTOC ? 0 : 1)
                    .allowsHitTesting(!hidesForTOC)
                    .accessibilityHidden(hidesForTOC)
                    .padding(.trailing, max(14, metrics.chromeTrailing))
            }
        }
        // Docked into the chrome band so it never covers body text or the page
        // numbers in the margin; with the chrome hidden it drops to the very
        // bottom of the safe area.
        .padding(.bottom, isChromeVisible
                 ? max(56, metrics.safeArea.bottom + 46)
                 : max(14, metrics.safeArea.bottom + 8))
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.18), value: operations.isRunning)
        .animation(.easeInOut(duration: 0.18), value: app.translation.activity)
        .onChange(of: operations.finishedRuns) { _, _ in
            // A range run may have produced this chapter's translation.
            Task { await viewModel.reloadCurrentTranslation() }
        }
    }

    /// The drawer footer already reports range progress and results, so the
    /// capsule stays out of the way while it is open. It is hidden rather than
    /// removed: swapping the whole capsule for `EmptyView()` left SwiftUI with a
    /// new identity, and after dismissing the drawer the pill did not always
    /// come back.
    private var hidesForTOC: Bool {
        isTOCVisible && (operations.isRunning || operations.notice != nil)
    }

    @ViewBuilder
    private var content: some View {
        if operations.isRunning {
            batchCapsule
        } else if app.translation.activity.isBusy {
            chapterCapsule
        } else if operations.notice != nil {
            noticeCapsule
        } else if isChromeVisible {
            idleCapsule(compact: metrics.size.width < 480)
        }
    }

    private var noticeCapsule: some View {
        HStack(spacing: 9) {
            if let notice = operations.notice {
                Image(systemName: notice.symbol)
                    .foregroundStyle(notice.isWarning ? theme.accent : theme.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(notice.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text(notice.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(2)
                }
            }
            Button("关闭") { operations.dismissNotice() }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accent)
                .buttonStyle(.plain)
                .fixedSize()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(theme.secondaryText.opacity(0.18), lineWidth: 0.6))
    }

    private func idleCapsule(compact: Bool) -> some View {
        let showsNext = viewModel.showsPrefetchButton
            && viewModel.hasNextChapter
            && !viewModel.nextChapterHasTranslation
        return HStack(spacing: 0) {
            Button {
                viewModel.requestTranslation()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text(title(compact: compact))
                        .lineLimit(1)
                }
                .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.96))
            .help(title(compact: false))

            if showsNext {
                Rectangle()
                    .fill(theme.secondaryText.opacity(0.18))
                    .frame(width: 0.6, height: 18)
                Button {
                    viewModel.prefetchNextChapter(manual: true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.append")
                            .font(.system(size: 11, weight: .semibold))
                        Text(compact ? "下一话" : "翻译下一话")
                            .lineLimit(1)
                    }
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.96))
                .help("提前翻译下一话")
                .accessibilityLabel("翻译下一话")
            }
        }
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(theme.secondaryText.opacity(0.18), lineWidth: 0.6))
    }

    private func title(compact: Bool) -> String {
        if app.translation.activity.isBusy, !app.translation.isBusyWithPrefetch {
            return "翻译中…"
        }
        if viewModel.translation == nil { return compact ? "翻译" : "翻译本章" }
        if viewModel.translationIsStale {
            return compact ? "更新后重译" : "更新术语后重译"
        }
        return compact ? "重译" : "重新翻译本章"
    }

    /// One chapter, or the speculative prefetch of the next one.
    private var chapterCapsule: some View {
        let prefetching = app.translation.isBusyWithPrefetch
        let index = prefetching
            ? (viewModel.nextChapterIndex ?? viewModel.currentChapterIndex)
            : viewModel.currentChapterIndex
        let total = max(1, viewModel.toc.count)
        return HStack(spacing: 9) {
            ProgressView(value: min(max(app.translation.progress, 0), 1))
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .tint(theme.accent)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(prefetching
                     ? "预译第 \(index) / \(total) 话"
                     : "正在翻译第 \(index) / \(total) 话")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                if let detail = chapterActivityDetail {
                    Text(detail)
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }
            }
            Button("取消") {
                if prefetching {
                    viewModel.cancelPrefetch()
                } else {
                    app.translation.cancel()
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(theme.accent)
            .buttonStyle(.plain)
            .accessibilityLabel("取消翻译")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(theme.secondaryText.opacity(0.18), lineWidth: 0.6))
    }

    /// Second line for a single-chapter run: the page being translated (with how
    /// many remain), or the glossary phase while terms are being prepared.
    private var chapterActivityDetail: String? {
        if let detail = app.translation.phaseDetail { return detail }
        return app.translation.progressText.isEmpty ? nil : app.translation.progressText
    }

    /// Several chapters at once, started from the TOC drawer's selection.
    private var batchCapsule: some View {
        let caching = operations.kind == .caching
        let done = operations.completedStepsCount
        let total = operations.expectedStepsCount
        let position = max(1, operations.currentStepIndex)
        let remaining = max(0, total - position)
        let chapter = operations.currentChapterIndex
        return HStack(spacing: 9) {
            ProgressView(value: min(max(operations.progress, 0), 1))
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .tint(theme.accent)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(caching ? "缓存" : "翻译")第 \(chapter ?? 0) 话 · \(position) / \(total)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text(app.translation.phaseDetail ?? "已完成 \(done) 话 · 还剩 \(remaining) 话")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }
            Button("取消") { operations.cancel() }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accent)
                .buttonStyle(.plain)
                .disabled(operations.isCancelling)
                .accessibilityLabel("取消所选章节的任务")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(theme.secondaryText.opacity(0.18), lineWidth: 0.6))
    }
}

