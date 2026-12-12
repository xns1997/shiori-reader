import SwiftUI

/// Fully expanded table of contents pushed from the novel detail page. Unlike
/// the compact inline column, every group is shown at once and the list uses the
/// full page height.
///
/// The page owns its own navigation: tapping a chapter dismisses it and opens
/// the reader, matching the reader's TOC drawer. Keeping the tap action inside
/// the page (rather than a closure that writes the work page's `@State`) also
/// avoids a macOS update loop in the pushed destination.
struct NovelTOCPage: View {
    let groups: [ChapterGroup]
    let currentChapterIndex: Int
    let novel: Novel
    let language: TranslationLanguage
    /// Owned by the work page so a run started here keeps reporting progress
    /// after this page is popped, instead of continuing invisibly.
    let operations: BatchLibraryOperations

    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var isSelecting = false
    @State private var selection = ChapterSelection()

    @ScaledMetric(relativeTo: .caption) private var countSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var selectSize: CGFloat = 11.5

    private var filteredGroups: [ChapterGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return groups }
        return groups.compactMap { group in
            let chapters = group.chapters.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                    || String($0.index) == trimmed
                    || (translatedTitle($0.index)?
                        .localizedCaseInsensitiveContains(trimmed) ?? false)
            }
            return chapters.isEmpty ? nil : ChapterGroup(title: group.title, chapters: chapters)
        }
    }

    private var chapterCount: Int {
        groups.reduce(0) { $0 + $1.chapters.count }
    }

    private var orderIndexes: [Int] {
        groups.flatMap(\.chapters).map(\.index)
    }

    private var selectedChapters: [TOCChapter] {
        groups.flatMap(\.chapters).filter { selection.contains($0.index) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            if filteredGroups.isEmpty {
                EmptyStateView(
                    symbol: "list.bullet",
                    title: "没有匹配的章节",
                    message: "换一个关键词，或清除搜索。"
                ) {
                    Button("清除搜索") { query = "" }
                        .buttonStyle(SecondaryButtonStyle())
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(filteredGroups) { group in
                                Section {
                                    chapterRows(group)
                                } header: {
                                    ChapterListGroupHeader(title: group.title, count: group.chapters.count)
                                        .background(Palette.paper.opacity(0.97))
                                }
                            }
                        }
                        .padding(.bottom, 28)
                    }
                    .scrollIndicators(.visible)
                    .scrollDismissesKeyboard(.interactively)
                    .task {
                        // Wait one layout pass so the lazy rows exist before the
                        // scroll target is resolved.
                        try? await Task.sleep(for: .milliseconds(150))
                        proxy.scrollTo(currentChapterIndex, anchor: .center)
                    }
                }
            }
        }
        .background(Palette.paper)
        .task {
            await app.chapterStatus.load(book: novel.code, language: language)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting || operations.isRunning || operations.notice != nil {
                bottomBar
            }
        }
        .navigationTitle("目录")
        #if os(iOS)
        .inlineNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(false)
        #endif
        .onChange(of: operations.finishedRuns) { _, _ in
            selection.clear()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            PaperSearchField(text: $query, prompt: "搜索章节")
            Text("\(chapterCount) 话")
                .font(.system(size: min(countSize, 14), weight: .medium, design: .rounded))
                .foregroundStyle(Palette.inkTertiary)
                .lineLimit(1)
                .fixedSize()
            Button(isSelecting ? "完成" : "选择") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSelecting.toggle()
                    if !isSelecting { selection.clear() }
                }
            }
            .font(.system(size: min(selectSize, 15), weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityHint("进入后可以按章节多选，批量缓存或翻译")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isSelecting, !operations.isRunning, operations.notice == nil {
                ChapterSelectionBar(
                    selection: selection,
                    order: orderIndexes,
                    isRunning: operations.isRunning,
                    onExtend: { selection.extendForward(length: $0, order: orderIndexes) },
                    onSelectAll: { selection.selectAll(orderIndexes) },
                    onClear: { selection.clear() },
                    onCache: cacheSelected,
                    onTranslate: translateSelected
                )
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
            ChapterBatchOperationCard(operations: operations)
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func chapterRows(_ group: ChapterGroup) -> some View {
        ForEach(group.chapters) { chapter in
            chapterRow(chapter)
            Hairline().padding(.leading, 59)
        }
    }

    private func translatedTitle(_ index: Int) -> String? {
        app.chapterStatus.translatedTitle(index, book: novel.code, language: language)
    }

    private func isTranslated(_ index: Int) -> Bool {
        app.chapterStatus.isTranslated(index, book: novel.code, language: language)
    }

    private func chapterRow(_ chapter: TOCChapter) -> some View {
        Button {
            if isSelecting {
                selection.toggle(chapter.index)
                return
            }
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                app.openReader(novel: novel, chapterIndex: chapter.index)
            }
        } label: {
            ChapterListRow(
                chapter: chapter,
                translatedTitle: translatedTitle(chapter.index),
                isCurrent: chapter.index == currentChapterIndex,
                isCached: app.chapterStatus.isCached(chapter.index, book: novel.code),
                isTranslated: isTranslated(chapter.index),
                isSelecting: isSelecting,
                isSelected: selection.contains(chapter.index),
                liveBookCode: novel.code,
                liveLanguage: language
            )
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 8)
        .accessibilityAddTraits(isSelecting && selection.contains(chapter.index) ? .isSelected : [])
        .id(chapter.index)
    }

    private func cacheSelected() {
        let chapters = selectedChapters
        guard !chapters.isEmpty else { return }
        let book = app.library.book(code: novel.code) ?? ShelfBook.new(novel)
        operations.startCaching(chapters: chapters, book: book, app: app)
    }

    private func translateSelected() {
        let chapters = selectedChapters
        guard !chapters.isEmpty else { return }
        guard app.modelStore.isInstalled else {
            app.showToast("请先在设置中安装翻译模型", symbol: "cpu")
            return
        }
        // The pipeline is single-tenant: a run started while the current chapter
        // is still translating would be cancelled immediately.
        guard !app.translation.activity.isBusy else {
            operations.announce(.init(
                symbol: "hourglass",
                title: "正在翻译其他章节",
                detail: "请等当前翻译结束后再开始。",
                isWarning: true
            ))
            return
        }
        let book = app.library.book(code: novel.code) ?? ShelfBook.new(novel)
        operations.startTranslating(chapters: chapters, book: book, app: app)
    }
}
