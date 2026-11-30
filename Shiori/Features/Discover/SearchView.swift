import SwiftUI

struct SearchView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var query = ""
    @State private var filters = SearchFilters()
    @State private var results: [Novel] = []
    @State private var totalCount = 0
    @State private var page = 0
    @State private var isLoading = false
    @State private var isLoadingMore = false
    /// The visible error came from loading the next page, not from a fresh
    /// search, so retry must resume that page instead of restarting at page 1.
    @State private var loadMoreFailed = false
    @State private var errorMessage: String?
    @State private var lastRequestKey = ""
    @State private var activeSearchID = UUID()
    @State private var isWide = false

    private let presetTags: [(label: String, query: String)] = [
        ("异世界", "異世界"),
        ("转生", "転生"),
        ("恶役千金", "悪役令嬢"),
        ("作弊", "チート"),
        ("恋爱", "恋愛"),
        ("奇幻", "ファンタジー"),
        ("校园", "学園"),
        ("日常", "日常"),
        ("动画化", "アニメ化"),
        ("书籍化", "書籍化"),
        ("慢生活", "スローライフ"),
        ("复仇", "ざまぁ"),
        ("迷宫", "ダンジョン"),
        ("魔法", "魔法"),
        ("悬疑", "ミステリー"),
        ("科幻", "SF"),
    ]

    private var searchKey: String {
        "\(query)|\(filters.bigGenre?.rawValue ?? 0)|\(filters.order.rawValue)|\(filters.completion.rawValue)|\(filters.longOnly)"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                pageHeader
                if query.trimmingCharacters(in: .whitespaces).isEmpty,
                   !app.searchHistory.queries.isEmpty {
                    historySection
                }
                resultContent
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .measureWideLayout(isWide: $isWide)
        .task {
            applyIntentIfAvailable()
        }
        .onChange(of: app.searchIntent) { _, _ in
            applyIntentIfAvailable()
        }
        .task(id: searchKey) {
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            await search(reset: true)
        }
        .refreshable { await search(reset: true, force: true) }
    }

    // MARK: Header

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("找一本书")
                        .font(Typo.display(31))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                }
                Spacer()
            }
            PaperSearchField(text: $query, prompt: "搜索作品、作者或标签") {
                app.searchHistory.record(query)
                Task { await search(reset: true, force: true) }
            }
            filterBar
            presetTagsSection
        }
        .padding(.bottom, 2)
    }

    private var presetTagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("标签")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(presetTags, id: \.label) { tag in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                query = query == tag.query ? "" : tag.query
                            }
                            if query == tag.query {
                                app.searchHistory.record(tag.query)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(tag.label)
                                if query == tag.query {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8, weight: .bold))
                                }
                            }
                            .font(.system(size: 12, weight: query == tag.query ? .semibold : .medium))
                            .foregroundStyle(query == tag.query ? Palette.vermilion : Palette.inkSecondary)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(query == tag.query ? Palette.vermilionSoft : Palette.surface.opacity(0.9))
                            )
                            .overlay(
                                Capsule().stroke(
                                    query == tag.query ? Palette.vermilion.opacity(0.24) : Palette.line.opacity(0.55),
                                    lineWidth: 0.6
                                )
                            )
                            .contentShape(Capsule())
                            .minimumHitTarget()
                        }
                        .buttonStyle(.plain)
                        .macHoverRow(cornerRadius: 16)
                        .accessibilityLabel("\(tag.label)标签")
                    }
                }
                .padding(.vertical, 1)
            }
            .pageScrollIndicators()
        }
        .padding(.top, 2)
    }

    // MARK: Filters

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu {
                    Button("全部大类") { filters.bigGenre = nil }
                    Divider()
                    ForEach([BigGenre.romance, .fantasy, .literature, .scienceFiction, .other, .noGenre]) { genre in
                        Button(genre.label) { filters.bigGenre = genre }
                    }
                } label: {
                    filterLabel(
                        filters.bigGenre?.label ?? "全部大类",
                        active: filters.bigGenre != nil,
                        showsChevron: true
                    )
                }
                .iconMenuStyle()

                Menu {
                    ForEach(SearchOrder.allCases) { order in
                        Button(order.label) { filters.order = order }
                    }
                } label: {
                    filterLabel(filters.order.label, active: filters.order != .hyoka, showsChevron: true)
                }
                .iconMenuStyle()

                Menu {
                    ForEach(CompletionFilter.allCases) { completion in
                        Button(completion.label) { filters.completion = completion }
                    }
                } label: {
                    filterLabel(filters.completion.label, active: filters.completion != .any, showsChevron: true)
                }
                .iconMenuStyle()

                Button {
                    filters.longOnly.toggle()
                } label: {
                    filterLabel("长篇", active: filters.longOnly, showsChevron: false)
                }
                .buttonStyle(.plain)

                if hasActiveFilters {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            filters = SearchFilters()
                        }
                    } label: {
                        Text("清除")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
                    .macHoverRow(cornerRadius: 16)
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .pageScrollIndicators()
    }

    private func filterLabel(_ text: String, active: Bool, showsChevron: Bool) -> some View {
        HStack(spacing: 5) {
            if active {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
            }
            Text(text)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(active ? Palette.vermilion : Palette.inkSecondary)
            }
        }
        .foregroundStyle(active ? Palette.vermilion : Palette.ink)
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(Capsule().fill(active ? Palette.vermilionSoft : Palette.surface.opacity(0.92)))
        .overlay(Capsule().stroke(active ? Palette.vermilion.opacity(0.28) : Palette.lineStrong.opacity(0.55), lineWidth: 0.7))
        .lineLimit(1)
        .contentShape(Capsule())
        .accessibilityValue(active ? "已筛选" : "未筛选")
    }

    private var hasActiveFilters: Bool {
        filters.bigGenre != nil || filters.order != .hyoka || filters.completion != .any || filters.longOnly
    }

    // MARK: Content

    @ViewBuilder
    private var resultContent: some View {
        if isLoading && results.isEmpty {
            VStack(alignment: .leading, spacing: 13) {
                resultHeading
                if isWide {
                    LazyVGrid(columns: resultColumns, alignment: .leading, spacing: 0) {
                        ForEach(0..<6, id: \.self) { _ in
                            SearchResultSkeleton()
                                .frame(height: 136, alignment: .top)
                                .overlay(alignment: .bottom) { Hairline() }
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(0..<6, id: \.self) { _ in
                            SearchResultSkeleton()
                        }
                    }
                }
            }
        } else if let errorMessage, results.isEmpty {
            InlineErrorCard(message: errorMessage) {
                Task { await search(reset: true, force: true) }
            }
            .padding(.top, 10)
        } else if results.isEmpty {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 0) {
                resultHeading
                    .padding(.bottom, 4)

                if isWide {
                    resultGrid
                } else {
                    resultList
                }

                if isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 18)
                } else if !results.isEmpty, results.count >= totalCount || page >= 100 {
                    // The heading advertises the real total, so the list must say
                    // when it has stopped short of it (the page cap is 100).
                    Text(page >= 100 && results.count < totalCount
                         ? "已显示前 \(results.count) 部，翻页上限已到。"
                         : "已到末尾。")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                } else if let errorMessage {
                    InlineErrorCard(message: errorMessage) {
                        if loadMoreFailed {
                            Task { await loadMoreIfNeeded() }
                        } else {
                            Task { await search(reset: true, force: true) }
                        }
                    }
                    .padding(.top, 14)
                }
            }
        }
    }

    private var resultColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 30, alignment: .top)]
    }

    private var resultList: some View {
        VStack(spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.element.id) { index, novel in
                NavigationLink(value: novel) {
                    SearchResultRow(novel: novel)
                }
                .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                .macHoverRow(cornerRadius: 8)
                .contextMenu { NovelContextActions(novel: novel) }
                .onAppear {
                    if index >= results.count - 3 {
                        Task { await loadMoreIfNeeded() }
                    }
                }
                Hairline()
                    .padding(.leading, 76)
            }
        }
    }

    private var resultGrid: some View {
        LazyVGrid(columns: resultColumns, alignment: .leading, spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.element.id) { index, novel in
                NavigationLink(value: novel) {
                    SearchResultRow(novel: novel)
                        .frame(height: 136, alignment: .top)
                }
                .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                .macHoverRow(cornerRadius: 8)
                .contextMenu { NovelContextActions(novel: novel) }
                .overlay(alignment: .bottom) { Hairline() }
                .onAppear {
                    if index >= results.count - 3 {
                        Task { await loadMoreIfNeeded() }
                    }
                }
            }
        }
    }

    private var resultHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline) {
                Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "热门作品" : "「\(query)」的结果")
                    .font(Typo.section(20))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Spacer()
                if totalCount > 0 {
                    Text("\(totalCount.formatted()) 部")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            PageRule().opacity(0.7)
        }
        .padding(.top, 8)
    }

    private var emptyState: some View {
        let hasQuery = !query.trimmingCharacters(in: .whitespaces).isEmpty
        return EmptyStateView(
            symbol: "text.magnifyingglass",
            title: hasQuery ? "没有找到作品" : "作品暂时没有送达",
            message: hasQuery ? "换一个关键词，或清除筛选再试。" : "稍后重试，或刷新页面。"
        ) {
            HStack(spacing: 10) {
                if hasQuery {
                    Button("清除搜索") { query = "" }
                        .buttonStyle(SecondaryButtonStyle())
                }
                if hasActiveFilters {
                    Button("清除筛选") { filters = SearchFilters() }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Button("刷新") { Task { await search(reset: true, force: true) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("最近搜索") {
                Button("清除") { app.searchHistory.clear() }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
            }
            FlowLayout(spacing: 8) {
                ForEach(app.searchHistory.queries, id: \.self) { recent in
                    Button {
                        query = recent
                        app.searchHistory.record(recent)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .regular))
                            Text(recent)
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(Palette.inkSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(Palette.paperDeep.opacity(0.45)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .macHoverRow(cornerRadius: 14)
                }
            }
        }
        .padding(.top, 20)
    }

    // MARK: Search

    private func applyIntentIfAvailable() {
        guard let intent = app.searchIntent else { return }
        app.searchIntent = nil
        query = intent.query
        filters.bigGenre = intent.bigGenre
    }

    private func search(reset: Bool, force: Bool = false) async {
        if reset {
            // Re-running the identical query is a no-op only once a result for it
            // actually exists; `lastRequestKey` is committed on success below.
            guard force || lastRequestKey != searchKey || results.isEmpty else { return }
            if lastRequestKey != searchKey {
                // Different query: drop the previous rows so a failure cannot
                // show the old result set under the new heading.
                results = []
                totalCount = 0
                page = 1
            }
        }

        let requestID = UUID()
        activeSearchID = requestID
        isLoading = true
        errorMessage = nil
        if reset { loadMoreFailed = false }
        let requestedQuery = query
        let requestedFilters = filters
        let requestedKey = searchKey

        do {
            let response = try await app.api.search(query: requestedQuery, page: 1, filters: requestedFilters)
            guard activeSearchID == requestID else { return }
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            withAnimation(.easeOut(duration: 0.25)) {
                results = response.novels
                totalCount = response.totalCount
                page = 1
                lastRequestKey = requestedKey
                isLoading = false
            }
        } catch {
            guard activeSearchID == requestID else { return }
            // A cancelled request must never leave `isLoading` set: that used to
            // disable infinite scrolling for the rest of the session.
            isLoading = false
            if error.isAppCancellation {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore else { return }
        guard results.count < totalCount, page < 100 else { return }
        let requestID = activeSearchID
        let requestedQuery = query
        let requestedPage = page + 1
        let requestedFilters = filters
        isLoadingMore = true
        do {
            let response = try await app.api.search(query: requestedQuery, page: requestedPage, filters: requestedFilters)
            guard activeSearchID == requestID, !Task.isCancelled else {
                isLoadingMore = false
                return
            }
            let existing = Set(results.map(\.code))
            results.append(contentsOf: response.novels.filter { !existing.contains($0.code) })
            totalCount = response.totalCount
            page = requestedPage
            errorMessage = nil
            loadMoreFailed = false
        } catch {
            guard activeSearchID == requestID, !Task.isCancelled else {
                isLoadingMore = false
                return
            }
            if error.isAppCancellation {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
                loadMoreFailed = true
            }
        }
        isLoadingMore = false
    }
}

struct SearchResultRow: View {
    let novel: Novel

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            BookCover(title: novel.title, author: novel.author, code: novel.code, compact: true, showSpine: false)
                .frame(width: 54, height: 81)

            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(Typo.bookTitle(16))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(novel.author)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                Text(novel.synopsis.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(2)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 7) {
                    Text(novel.genreLabel)
                        .foregroundStyle(Palette.vermilion)
                    Text("·")
                    Text(novel.isShortStory ? "短篇" : "\(novel.chapterCount) 话")
                    Text("·")
                    Text("\(novel.characterCount / 1000)k 字")
                    if novel.isCompleted {
                        Text("·")
                        Text("完结")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkTertiary.opacity(0.5))
                .padding(.top, 22)
        }
        .padding(.vertical, 13)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
    }
}

private struct SearchResultSkeleton: View {
    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            RoundedRectangle(cornerRadius: 7).fill(Palette.paperDeep).frame(width: 54, height: 81)
            VStack(alignment: .leading, spacing: 7) {
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 14)
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.7)).frame(width: 110, height: 9)
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 9)
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(width: 190, height: 9)
            }
        }
        .padding(.vertical, 13)
        .redacted(reason: .placeholder)
    }
}

// A modest wrapping layout for chips; Layout is available on all target platforms.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
