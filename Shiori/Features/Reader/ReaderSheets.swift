import SwiftUI

// MARK: - Table of contents

struct ReaderTOCDrawer: View {
    let viewModel: ReaderViewModel
    let onClose: () -> Void
    @Environment(AppEnvironment.self) private var app
    /// Owned by the reader so the bottom-right capsule can show a run's progress
    /// even after the drawer closes.
    let operations: BatchLibraryOperations
    @State private var query = ""
    @State private var dragOffset: CGFloat = 0
    @State private var selection = ChapterSelection()
    @State private var isSelecting = false

    private var groups: [ChapterGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return viewModel.chapterGroups }
        return viewModel.chapterGroups.compactMap { group in
            let filtered = group.chapters.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                    || String($0.index) == trimmed
                    || (viewModel.translatedChapterTitle(for: $0.index)?
                        .localizedCaseInsensitiveContains(trimmed) ?? false)
            }
            return filtered.isEmpty ? nil : ChapterGroup(title: group.title, chapters: filtered)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(420, max(260, geo.size.width - 38))
            ZStack(alignment: .leading) {
                Color.black.opacity(0.20)
                    .ignoresSafeArea()
                    .onTapGesture { onClose() }
                    .transition(.opacity)

                VStack(alignment: .leading, spacing: 0) {
                    header
                    PageRule().opacity(0.55)
                    PaperSearchField(text: $query, prompt: "搜索章节")
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 8)

                    if groups.isEmpty {
                        EmptyStateView(
                            symbol: "list.bullet",
                            title: "没有匹配的章节",
                            message: "换一个关键词，或清除搜索。"
                        ) {
                            Button("清除搜索") { query = "" }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        .padding(.horizontal, 20)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                                    ForEach(groups) { group in
                                        Section {
                                            ForEach(group.chapters) { chapter in
                                                chapterRow(chapter)
                                                Hairline().padding(.leading, 52)
                                            }
                                        } header: {
                                            HStack(spacing: 7) {
                                                Text(group.title)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundStyle(Palette.inkSecondary)
                                                Text("\(group.chapters.count)")
                                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                                    .foregroundStyle(Palette.inkTertiary)
                                                Spacer()
                                            }
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 9)
                                            .background(Palette.paper.opacity(0.97))
                                        }
                                    }
                                }
                                .padding(.bottom, 28)
                            }
                            .scrollIndicators(.visible)
                            .scrollDismissesKeyboard(.interactively)
                            .onAppear {
                                DispatchQueue.main.async {
                                    proxy.scrollTo(viewModel.currentChapterIndex, anchor: .center)
                                }
                            }
                        }
                    }
                    if isSelecting || operations.isRunning || operations.notice != nil {
                        PageRule().opacity(0.55)
                        selectionFooter
                    }
                }
                .frame(width: width, height: geo.size.height)
                .background(Palette.paper.ignoresSafeArea())
                .shadow(color: .black.opacity(0.22), radius: 24, x: 8, y: 0)
                .offset(x: dragOffset)
                .transition(.move(edge: .leading))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .onChange(of: operations.finishedRuns) { _, _ in
            selection.clear()
        }
        .task {
            // Cached / translated marks come from the shared status store so a
            // chapter translated in the reader or cached by a prefetch shows up
            // here without waiting for a reload.
            await app.chapterStatus.load(
                book: viewModel.novel.code,
                language: viewModel.translationLanguage
            )
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("目录")
                    .font(Typo.bookTitle(21))
                    .foregroundStyle(Palette.ink)
                Text("\(viewModel.currentChapterIndex) / \(viewModel.toc.count) 话")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer()
            Button(isSelecting ? "完成" : "选择") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSelecting.toggle()
                    if !isSelecting { selection.clear() }
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityHint("进入后可以按章节多选，批量缓存或翻译")
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Palette.paperDeep.opacity(0.7)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle(scale: 0.92))
            .help("关闭目录")
            .accessibilityLabel("关闭目录")
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard value.translation.width < 0 else { return }
                    dragOffset = value.translation.width
                }
                .onEnded { value in
                    if value.translation.width < -80
                        || value.predictedEndTranslation.width < -160 {
                        onClose()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
                            dragOffset = 0
                        }
                    }
                }
        )
    }

    /// Range helpers and the two actions, shown while selecting. While a run is
    /// active the same area shows its progress (and a cancel), then its result.
    @ViewBuilder
    private var selectionFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if operations.isRunning {
                HStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.vermilion)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(operations.headline)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if !operations.detail.isEmpty {
                            Text(operations.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                        }
                        // Page progress and the glossary phase live on the shared
                        // coordinator, so the drawer can report them too.
                        if let phase = app.translation.phaseDetail {
                            Text(phase)
                                .font(.system(size: 10.5, design: .rounded))
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Button("取消") { operations.cancel() }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .buttonStyle(.plain)
                        .disabled(operations.isCancelling)
                        .accessibilityLabel("取消本次任务")
                }
                ProgressView(value: min(max(operations.progress, 0), 1))
                    .tint(Palette.vermilion)
            } else if let notice = operations.notice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: notice.symbol)
                        .foregroundStyle(notice.isWarning ? Palette.vermilion : Palette.inkSecondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(notice.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(notice.detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(3)
                    }
                    Spacer(minLength: 6)
                    Button("关闭") { operations.dismissNotice() }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .buttonStyle(.plain)
                }
            } else if isSelecting {
                HStack(spacing: 6) {
                    Text(selection.isEmpty ? "点章节开始选择" : "已选 \(selection.count) 话")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("清除") { selection.clear() }
                        .buttonStyle(SelectionChipStyle())
                        .disabled(selection.isEmpty)
                }

                HStack(spacing: 6) {
                    ForEach([10, 20, 50], id: \.self) { length in
                        Button("后 \(length)") {
                            selection.extendForward(length: length, order: orderIndexes)
                        }
                        .buttonStyle(SelectionChipStyle())
                        .accessibilityLabel("向后选中 \(length) 章")
                    }
                    Button("全部") { selection.selectAll(orderIndexes) }
                        .buttonStyle(SelectionChipStyle())
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    Button {
                        cacheSelected()
                    } label: {
                        Label("缓存所选", systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(SelectionActionStyle())
                    .disabled(selection.isEmpty || operations.isRunning)

                    Button {
                        translateSelected()
                    } label: {
                        Label("翻译所选", systemImage: "character.bubble")
                    }
                    .buttonStyle(SelectionActionStyle(isPrimary: true))
                    .disabled(selection.isEmpty || operations.isRunning)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Palette.paper)
    }

    private var orderIndexes: [Int] {
        viewModel.toc.map(\.index)
    }

    private var selectedChapters: [TOCChapter] {
        viewModel.toc.filter { selection.contains($0.index) }
    }

    private func cacheSelected() {
        let chapters = selectedChapters
        guard !chapters.isEmpty else { return }
        operations.startCaching(
            chapters: chapters,
            book: ShelfBook.new(viewModel.novel),
            app: app
        )
    }

    private func translateSelected() {
        let chapters = selectedChapters
        guard !chapters.isEmpty else { return }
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
        operations.startTranslating(
            chapters: chapters,
            book: ShelfBook.new(viewModel.novel),
            app: app
        )
    }

    private func titleLines(for chapter: TOCChapter) -> (primary: String, secondary: String?) {
        let translated = viewModel.translatedChapterTitle(for: chapter.index)
        guard let translated, translated != chapter.title else {
            return (chapter.title, nil)
        }
        if viewModel.readingMode == .original {
            return (chapter.title, translated)
        }
        return (translated, chapter.title)
    }

    private func isCached(_ index: Int) -> Bool {
        app.chapterStatus.isCached(index, book: viewModel.novel.code)
    }

    private func isTranslated(_ index: Int) -> Bool {
        app.chapterStatus.isTranslated(
            index,
            book: viewModel.novel.code,
            language: viewModel.translationLanguage
        )
    }

    private func chapterRow(_ chapter: TOCChapter) -> some View {
        Button {
            if isSelecting {
                selection.toggle(chapter.index)
                return
            }
            // Close first so the reader's own loading overlay is what the user
            // sees. Leaving the drawer up made the tap look dead (the overlay is
            // rendered behind it), and a second tap was silently dropped because
            // the chapter load was already in flight.
            onClose()
            Task { await viewModel.jump(to: chapter.index) }
        } label: {
            HStack(spacing: 9) {
                if isSelecting {
                    Image(systemName: selection.contains(chapter.index)
                          ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selection.contains(chapter.index)
                                         ? Palette.vermilion : Palette.inkTertiary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                }
                Text(String(format: "%03d", chapter.index))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(chapter.index == viewModel.currentChapterIndex ? Palette.vermilion : Palette.inkTertiary)
                    .frame(width: 30, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    let lines = titleLines(for: chapter)
                    Text(lines.primary)
                        .font(.system(size: 13))
                        .foregroundStyle(chapter.index == viewModel.currentChapterIndex ? Palette.vermilion : Palette.ink)
                        .lineLimit(2)
                    if let secondary = lines.secondary {
                        Text(secondary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                ChapterStatusBadges(
                    isTranslated: isTranslated(chapter.index),
                    isCached: isCached(chapter.index)
                )
                if chapter.index == viewModel.currentChapterIndex {
                    Text("读到这里")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Palette.vermilionSoft))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 8)
        .accessibilityAddTraits(isSelecting && selection.contains(chapter.index) ? .isSelected : [])
        .id(chapter.index)
    }
}

// MARK: - Reader settings

struct ReaderSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reader.fontSize") private var fontSize = 18.0
    @AppStorage("reader.lineSpacing") private var lineSpacing = 7.0
    @AppStorage("reader.typeface") private var typefaceRaw = ReaderTypeface.mincho.rawValue
    @AppStorage("reader.theme") private var themeRaw = ReaderTheme.washi.rawValue

    private var theme: ReaderTheme { ReaderTheme(rawValue: themeRaw) ?? .washi }
    private var typeface: ReaderTypeface { ReaderTypeface(rawValue: typefaceRaw) ?? .mincho }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    preview
                    typeSection
                    spacingSection
                    themeSection
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 38)
                .contentColumn(maxWidth: 620)
            }
            .pageScrollIndicators()
            .background(PaperBackdrop())
            .navigationTitle("阅读设置")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var preview: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            PaperGrain(opacity: 0.35)
            LinearGradient(
                colors: [Color.white.opacity(theme.isDark ? 0.012 : 0.14), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 10) {
                Text("静かな夜に、物語を。")
                    .font(typeface.swiftUIFont(size: CGFloat(fontSize) + 3))
                    .foregroundStyle(theme.text)
                    .lineSpacing(CGFloat(lineSpacing))
                Text("頁をめくる音だけが、部屋のなかに残る。")
                    .font(typeface.swiftUIFont(size: CGFloat(fontSize)))
                    .foregroundStyle(theme.secondaryText)
                    .lineSpacing(CGFloat(lineSpacing))
                Spacer(minLength: 0)
                HStack {
                    Text("17")
                        .font(.system(size: 11, weight: .medium, design: .serif))
                        .foregroundStyle(theme.secondaryText.opacity(0.75))
                    Spacer()
                    Text(theme.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.secondaryText.opacity(0.75))
                }
            }
            .padding(20)
        }
        .frame(height: 170)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.secondaryText.opacity(0.12), lineWidth: 0.7)
        )
    }

    private var typeSection: some View {
        ReaderSettingsGroup(title: "字体") {
            HStack(spacing: 0) {
                ForEach(ReaderTypeface.allCases) { option in
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { typefaceRaw = option.rawValue }
                    } label: {
                        VStack(spacing: 4) {
                            Text(option.label)
                                .font(.system(size: 13.5, weight: .medium, design: .serif))
                                .foregroundStyle(typefaceRaw == option.rawValue ? Palette.vermilion : Palette.ink)
                            Rectangle()
                                .fill(typefaceRaw == option.rawValue ? Palette.vermilion : Color.clear)
                                .frame(height: 1.2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .overlay(alignment: .topTrailing) {
                            if typefaceRaw == option.rawValue {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Palette.vermilion)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(typefaceRaw == option.rawValue ? .isSelected : [])
                }
            }
        }
    }

    private var spacingSection: some View {
        ReaderSettingsGroup(title: "排版") {
            VStack(spacing: 16) {
                valueSlider(
                    title: "字号",
                    value: $fontSize,
                    range: 14...30,
                    step: 1,
                    suffix: "pt"
                )
                PageRule()
                valueSlider(
                    title: "行距",
                    value: $lineSpacing,
                    range: 2...16,
                    step: 1,
                    suffix: "pt"
                )
            }
            .padding(.vertical, 4)
        }
    }

    private func valueSlider(title: String,
                             value: Binding<Double>,
                             range: ClosedRange<Double>,
                             step: Double,
                             suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text("\(Int(value.wrappedValue)) \(suffix)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.inkSecondary)
            }
            Slider(value: value, in: range, step: step)
                .tint(Palette.vermilion)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int(value.wrappedValue)) \(suffix)")
        }
    }

    private var themeSection: some View {
        ReaderSettingsGroup(title: "纸张") {
            HStack(spacing: 12) {
                ForEach(ReaderTheme.allCases) { option in
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { themeRaw = option.rawValue }
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(option.background)
                                Text("文")
                                    .font(.system(size: 17, weight: .regular, design: .serif))
                                    .foregroundStyle(option.text)
                            }
                            .frame(height: 54)
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        themeRaw == option.rawValue ? Palette.vermilion : Palette.line.opacity(0.7),
                                        lineWidth: themeRaw == option.rawValue ? 1.4 : 0.6
                                    )
                            }
                            HStack(spacing: 4) {
                                Text(option.label)
                                if themeRaw == option.rawValue {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                            }
                            .font(.system(size: 11, weight: themeRaw == option.rawValue ? .semibold : .regular))
                            .foregroundStyle(themeRaw == option.rawValue ? Palette.vermilion : Palette.inkSecondary)
                        }
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityAddTraits(themeRaw == option.rawValue ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
    }

}

private struct ReaderSettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Typo.section(18))
                .foregroundStyle(Palette.ink)
            PageRule()
            content
        }
    }
}
