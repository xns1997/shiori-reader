import SwiftUI

struct AnimeNovelsView: View {
    var showsPageHeader = true
    @Environment(AppEnvironment.self) private var app
    @State private var results: [Novel] = []
    @State private var totalCount = 0
    @State private var page = 1
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @State private var isWide = false

    private let query = "アニメ化"
    private let columns = [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 22, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                header
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .measureWideLayout(isWide: $isWide)
        .navigationTitle("动画化小说")
        #if os(iOS)
        .inlineNavigationTitle()
        #endif
        .task {
            guard !hasLoaded else { return }
            await load(reset: true)
        }
        .refreshable { await load(reset: true, force: true) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsPageHeader {
                HStack(alignment: .lastTextBaseline) {
                    Text("动画化小说")
                        .font(Typo.display(31))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                    Spacer()
                    if totalCount > 0 {
                        Text("\(totalCount.formatted()) 部")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                Text("按作品初次连载年份分组")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
            }
            PageRule()
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && results.isEmpty {
            loadingView
        } else if results.isEmpty, let errorMessage {
            InlineErrorCard(message: errorMessage) {
                Task { await load(reset: true, force: true) }
            }
        } else if results.isEmpty {
            EmptyStateView(
                symbol: "play.tv",
                title: "暂时没有找到动画化作品",
                message: "稍后刷新，或换一个关键词搜索。"
            ) {
                Button("刷新") { Task { await load(reset: true, force: true) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
        } else {
            resultGrid
        }
    }

    private struct AnimeYearGroup: Identifiable {
        let year: Int?
        let novels: [Novel]

        var id: String { year.map(String.init) ?? "unknown" }
        var label: String { year.map { "\($0) 年" } ?? "年份未知" }
    }

    private var yearGroups: [AnimeYearGroup] {
        let calendar = Calendar(identifier: .gregorian)
        let grouped = Dictionary(grouping: results) { novel -> Int? in
            guard let first = novel.firstPublishedAt else { return nil }
            return calendar.component(.year, from: first)
        }
        return grouped
            .map { AnimeYearGroup(year: $0.key, novels: $0.value) }
            .sorted { ($0.year ?? Int.min) > ($1.year ?? Int.min) }
    }

    private var resultGrid: some View {
        VStack(spacing: 18) {
            ForEach(yearGroups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(group.label)
                            .font(Typo.section(19))
                            .foregroundStyle(Palette.ink)
                        Text("\(group.novels.count) 部")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkTertiary)
                        Spacer()
                    }
                    .padding(.top, 2)
                    .overlay(alignment: .bottom) { PageRule() }
                    .padding(.bottom, 3)
                    .accessibilityLabel(
                        group.year.map { "\($0) 年初次连载的作品" } ?? "初次连载年份未知的作品"
                    )

                    LazyVGrid(
                        columns: isWide ? columns : [GridItem(.flexible(), spacing: 0)],
                        alignment: .leading,
                        spacing: 0
                    ) {
                        ForEach(group.novels) { novel in
                            NavigationLink(value: novel) {
                                SearchResultRow(novel: novel)
                                    .frame(height: isWide ? 136 : nil, alignment: .top)
                            }
                            .buttonStyle(PressableStyle(scale: 0.995, dim: 0.88))
                            .macHoverRow(cornerRadius: 8)
                            .contextMenu { NovelContextActions(novel: novel) }
                            .overlay(alignment: .bottom) { Hairline() }
                            .onAppear {
                                if novel.id == results.last?.id {
                                    Task { await loadMoreIfNeeded() }
                                }
                            }
                        }
                    }
                }
            }

            if isLoadingMore {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(Palette.vermilion)
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(2)
                    Spacer()
                    Button("重试") {
                        Task { await load(reset: false, force: true) }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                }
                .padding(14)
                .cardSurface(cornerRadius: 12)
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { index in
                HStack(spacing: 13) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Palette.paperDeep)
                        .frame(width: 54, height: 81)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 13)
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.6)).frame(width: 140, height: 9)
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 9)
                    }
                }
                .padding(.vertical, 13)
                .redacted(reason: .placeholder)
                if index < 4 { Hairline() }
            }
        }
    }

    private func load(reset: Bool, force: Bool = false, allowRetry: Bool = true) async {
        if !reset {
            guard !isLoading, results.count < totalCount else { return }
        }
        if reset {
            if !force, hasLoaded { return }
            isLoading = true
            errorMessage = nil
        }
        do {
            let response = try await app.api.search(
                query: query,
                page: reset ? 1 : page + 1,
                filters: SearchFilters(order: .firstup),
                limit: 40
            )
            if reset {
                results = response.novels
                page = 1
            } else {
                let existing = Set(results.map(\.code))
                results.append(contentsOf: response.novels.filter { !existing.contains($0.code) })
                page += 1
            }
            totalCount = response.totalCount
            errorMessage = nil
            hasLoaded = true
        } catch {
            if error.isAppCancellation {
                // SwiftUI cancels the owning task when the screen goes away.
                // Do not turn that into a "cancelled" network error card. If
                // the app is still active, retry once because URLSession can
                // also surface a transient cancellation.
                errorMessage = nil
                hasLoaded = !results.isEmpty
                if allowRetry, !Task.isCancelled {
                    isLoading = false
                    isLoadingMore = false
                    try? await Task.sleep(for: .milliseconds(220))
                    if !Task.isCancelled {
                        await load(reset: reset, force: true, allowRetry: false)
                    }
                    return
                }
            } else {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
        isLoadingMore = false
    }

    private func loadMoreIfNeeded() async {
        guard !isLoading, !isLoadingMore, results.count < totalCount else { return }
        isLoadingMore = true
        await load(reset: false)
    }
}
