import SwiftUI

struct RecommendationSection: Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String
    var novels: [Novel]
    var genre: BigGenre? = nil
}

struct RecommendationsView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var sections: [RecommendationSection] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// A section failed while the rest succeeded; shown above the content.
    @State private var partialFailure: String?
    @State private var hasLoaded = false

    private var tasteGenres: [(genre: BigGenre, count: Int)] {
        let counts = Dictionary(grouping: app.library.books.map(\.novel.bigGenre), by: { $0 })
            .mapValues(\.count)
        return counts
            .filter { $0.key != .none && $0.key != .noGenre }
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { (genre: $0.key, count: $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if isLoading && sections.isEmpty {
                    loadingView
                } else if sections.isEmpty {
                    InlineErrorCard(message: errorMessage ?? "暂时无法生成推荐。") {
                        Task { await load(force: true) }
                    }
                } else {
                    if let errorMessage {
                        InlineErrorCard(message: errorMessage) {
                            Task { await load(force: true) }
                        }
                    }
                    ForEach(sections) { section in
                        recommendationSection(section)
                    }
                }
            }
            .padding(.horizontal, PageLayout.gutter)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: PageLayout.contentMaxWidth)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .refreshable { await load(force: true) }
        .task {
            guard !hasLoaded else { return }
            await load()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("为你的阅读口味\n挑几本书。")
                .font(Typo.display(31))
                .foregroundStyle(Palette.ink)
                .lineSpacing(2)
                .tracking(-0.4)

            if !tasteGenres.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Text("你的口味")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                        ForEach(Array(tasteGenres.enumerated()), id: \.element.genre.id) { index, item in
                            if index > 0 {
                                Text("·").foregroundStyle(Palette.inkTertiary)
                            }
                            Text("\(item.genre.label) ×\(item.count)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.vermilion)
                        }
                    }
                }
                .pageScrollIndicators()
            }
        }
        .padding(.top, 8)
    }

    private func recommendationSection(_ section: RecommendationSection) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionHeading(section.title) {
                Button {
                    if let genre = section.genre {
                        app.openSearch(genre: genre)
                    } else {
                        app.openSearch()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 22)], spacing: 0) {
                ForEach(section.novels) { novel in
                    NavigationLink(value: novel) {
                        RecommendationRow(novel: novel)
                    }
                    .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                    .macHoverRow(cornerRadius: 8)
                    .contextMenu { NovelContextActions(novel: novel) }
                }
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 13) {
                    RoundedRectangle(cornerRadius: 8).fill(Palette.paperDeep).frame(width: 62, height: 93)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 13)
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.6)).frame(width: 130, height: 10)
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(height: 10)
                    }
                }
                .padding(.vertical, 14)
                .redacted(reason: .placeholder)
            }
        }
    }

    private func load(force: Bool = false) async {
        guard force || !hasLoaded else { return }
        isLoading = true
        errorMessage = nil
        partialFailure = nil
        let libraryCodes = Set(app.library.books.map(\.novel.code))
        var newSections: [RecommendationSection] = []

        do {
            if let top = tasteGenres.first {
                async let genreTask = app.api.novelsByGenre(top.genre, order: .hyoka, limit: 18)
                async let trendTask = app.api.trending(limit: 14)
                let genreNovels = (try? await genreTask) ?? []
                let trendNovels = (try? await trendTask) ?? []
                let filtered = genreNovels.filter { !libraryCodes.contains($0.code) }
                if !filtered.isEmpty {
                    newSections.append(RecommendationSection(
                        title: "更多\(top.genre.label)故事",
                        subtitle: "因为你在读\(top.genre.label)",
                        novels: Array(filtered.prefix(8)),
                        genre: top.genre
                    ))
                }
                let trendFiltered = trendNovels.filter { !libraryCodes.contains($0.code) }
                if !trendFiltered.isEmpty {
                    newSections.append(RecommendationSection(
                        title: "这周大家都在读",
                        subtitle: "本周全站人气",
                        novels: Array(trendFiltered.prefix(8))
                    ))
                } else {
                    // An empty heading with no rows was rendered because the
                    // failed request was swallowed into an empty array.
                    partialFailure = trendNovels.isEmpty
                        ? "本周人气榜暂时没有送达。"
                        : partialFailure
                }

                if tasteGenres.count > 1 {
                    let second = tasteGenres[1]
                    if let secondNovels = try? await app.api.novelsByGenre(second.genre, order: .weeklypoint, limit: 8) {
                        let filteredSecond = secondNovels.filter { !libraryCodes.contains($0.code) }
                        if !filteredSecond.isEmpty {
                            newSections.append(RecommendationSection(
                                title: "换一种\(second.genre.label)",
                                subtitle: "换一种心情",
                                novels: Array(filteredSecond.prefix(6)),
                                genre: second.genre
                            ))
                        }
                    }
                }
            } else {
                async let trendingTask = app.api.trending(limit: 16)
                async let fantasyTask = app.api.novelsByGenre(.fantasy, order: .hyoka, limit: 12)
                let trending = (try? await trendingTask) ?? []
                let fantasy = (try? await fantasyTask) ?? []
                if !trending.isEmpty {
                    newSections.append(RecommendationSection(
                        title: "从热榜开始",
                        subtitle: "从热榜开始",
                        novels: Array(trending.prefix(8))
                    ))
                }
                if !fantasy.isEmpty {
                    newSections.append(RecommendationSection(
                        title: "想象力的入口",
                        subtitle: "幻想类精选",
                        novels: Array(fantasy.prefix(8)),
                        genre: .fantasy
                    ))
                }
            }

            guard !Task.isCancelled else {
                isLoading = false
                hasLoaded = !sections.isEmpty
                return
            }

            if newSections.isEmpty {
                if sections.isEmpty {
                    errorMessage = "网络暂时没有回应，稍后再试。"
                } else {
                    // Keep the failure visible on a pull-to-refresh that produced
                    // nothing; the old code cleared the spinner and said nothing.
                    errorMessage = "刷新失败，正在显示上次的推荐。"
                }
                isLoading = false
                hasLoaded = !sections.isEmpty
                return
            }

            withAnimation(.easeOut(duration: 0.3)) {
                sections = newSections
                errorMessage = partialFailure
                isLoading = false
                hasLoaded = true
            }
        }
    }
}

private struct RecommendationRow: View {
    let novel: Novel

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            BookCover(title: novel.title, author: novel.author, code: novel.code, compact: true)
                .frame(width: 68, height: 102)
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(Typo.bookTitle(15.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(novel.author)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
                Text(novel.synopsis.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(2)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 2)
                HStack(spacing: 5) {
                    Text(novel.genreLabel)
                        .foregroundStyle(Palette.vermilion)
                    Text("·")
                    if novel.isCompleted {
                        Text("完结")
                            .foregroundStyle(Palette.moss)
                        Text("·")
                    }
                    Text("\(novel.chapterCount) 话")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
        .overlay(alignment: .bottom) { PageRule().opacity(0.72) }
    }
}
