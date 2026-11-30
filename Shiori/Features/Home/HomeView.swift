import SwiftUI

struct RankedNovel: Identifiable, Hashable {
    var novel: Novel
    var rank: Int
    var point: Int
    var id: String { novel.code }
}

struct HomeView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var ranking: [RankedNovel] = []
    @State private var trending: [Novel] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showsAllRanking = false
    @State private var hasLoaded = false
    @State private var isWide = false
    @State private var availableWidth: CGFloat = 1_120

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                header
                if isWide {
                    wideHome
                } else {
                    narrowHome
                }
                footer
            }
            .padding(.horizontal, PageLayout.gutter)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: PageLayout.contentMaxWidth)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .measureWideLayout(isWide: $isWide)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .refreshable { await load(force: true) }
        .onChange(of: app.feedRefreshToken) { _, _ in
            guard app.selectedSection == .home else { return }
            Task { await load(force: true) }
        }
        #if os(macOS)
        .mastheadActions {
            FeedRefreshButton(isLoading: isLoading) { app.requestFeedRefresh() }
        }
        #endif
        .task {
            guard !hasLoaded else { return }
            await load()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dateLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .tracking(0.3)
            Text(greeting)
                .font(Typo.display(35))
                .foregroundStyle(Palette.ink)
                .tracking(-0.7)
                .lineSpacing(2)
            PageRule()
                .padding(.top, 10)
        }
        .padding(.top, 4)
    }
    private var dateLine: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 · EEEE"
        return formatter.string(from: .now)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        switch hour {
        case 5..<11: return "早安，读一章吧。"
        case 11..<14: return "午后的故事时间。"
        case 14..<18: return "今天，想读点什么？"
        case 18..<23: return "把夜晚，留给故事。"
        default: return "深夜，故事正好。"
        }
    }

    // MARK: Continue

    @ViewBuilder
    private var narrowHome: some View {
        VStack(alignment: .leading, spacing: 38) {
            continueSection()
            rankingSection
            trendingSection
            genreSection
        }
    }

    private var wideHome: some View {
        let railWidth = min(340, max(270, availableWidth * 0.27))
        return HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 36) {
                continueSection(wide: true)
                rankingSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 30) {
                trendingRail
                genreSection
            }
            .frame(width: railWidth, alignment: .leading)
        }
    }

    @ViewBuilder
    private func continueSection(wide: Bool = false) -> some View {
        if let book = app.library.continueReading {
            ContinueReadingCard(book: book, isWide: wide) {
                app.continueReading(book)
            }
        } else {
            firstReadCard
        }
    }

    private var firstReadCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Palette.paperDeep.opacity(0.7))
                        .frame(width: 42, height: 58)
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(Palette.lineStrong.opacity(0.45), lineWidth: 0.6)
                        .frame(width: 34, height: 50)
                    Image(systemName: "bookmark")
                        .font(.system(size: 16, weight: .light, design: .serif))
                        .foregroundStyle(Palette.vermilion)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("从今晚的第一本开始")
                        .font(Typo.section(25))
                        .foregroundStyle(Palette.ink)
                }
            }

            HStack(spacing: 14) {
                Button {
                    app.openSearch()
                } label: {
                    HStack(spacing: 7) {
                        Text("去找一本书")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())

                Button {
                    app.selectedSection = .recommendations
                } label: {
                    Text("看看推荐")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.top, 1)
        }
        .padding(.vertical, 6)
    }

    // MARK: Rankings

    private var rankingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading("今日热榜") {
                if !ranking.isEmpty {
                    Button(showsAllRanking ? "收起" : "查看全部") {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                            showsAllRanking.toggle()
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
                }
            }

            if isLoading && ranking.isEmpty {
                VStack(spacing: 0) {
                    PageRule()
                    ForEach(0..<5, id: \.self) { index in
                        LoadingRankRow(index: index)
                        if index < 4 { Hairline().padding(.leading, 64) }
                    }
                    PageRule()
                }
            } else if ranking.isEmpty {
                InlineErrorCard(message: errorMessage ?? "暂时没有获取到排行榜。") {
                    Task { await load(force: true) }
                }
            } else {
                // A failed pull-to-refresh used to be completely silent whenever
                // the previous data was still on screen.
                if let errorMessage {
                    InlineErrorCard(message: "刷新失败，正在显示上次的内容：\(errorMessage)") {
                        Task { await load(force: true) }
                    }
                    .padding(.vertical, 8)
                }
                LazyVStack(spacing: 0) {
                    PageRule()
                    ForEach(Array(ranking.prefix(showsAllRanking ? ranking.count : 5))) { item in
                        NavigationLink(value: item.novel) {
                            RankRow(item: item)
                        }
                        .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                        .macHoverRow(cornerRadius: 8)
                        .contextMenu { NovelContextActions(novel: item.novel) }
                        if item.id != (showsAllRanking ? ranking.last?.id : ranking.prefix(5).last?.id) {
                            Hairline().padding(.leading, 66)
                        }
                    }
                    PageRule()
                }
            }
        }
    }

    // MARK: Trending

    private var trendingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading("本周人气") {
                Button("更多") { app.openSearch() }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
            }

            if trending.isEmpty && isLoading {
                ScrollView(.horizontal) {
                    HStack(spacing: 16) {
                        ForEach(0..<4, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Palette.paperDeep)
                                    .frame(width: 118, height: 176)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Palette.paperDeep)
                                    .frame(width: 92, height: 10)
                            }
                            .redacted(reason: .placeholder)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .pageScrollIndicators()
            } else if trending.isEmpty {
                InlineErrorCard(message: errorMessage ?? "人气榜暂时没有送达。") {
                    Task { await load(force: true) }
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(trending) { novel in
                            NavigationLink(value: novel) {
                                TrendingBookCard(novel: novel)
                            }
                            .buttonStyle(PressableStyle(scale: 0.975))
                            .macHoverRow(cornerRadius: 10)
                            .contextMenu { NovelContextActions(novel: novel) }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .pageScrollIndicators()
                PageRule().padding(.top, 1)
            }
        }
    }

    private var trendingRail: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading("本周人气") {
                Button("更多") { app.openSearch() }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
            }

            if trending.isEmpty && isLoading {
                VStack(spacing: 0) {
                    PageRule()
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 6).fill(Palette.paperDeep).frame(width: 62, height: 93)
                            VStack(alignment: .leading, spacing: 7) {
                                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 11)
                                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.6)).frame(width: 85, height: 8)
                                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.5)).frame(width: 120, height: 8)
                            }
                        }
                        .padding(.vertical, 11)
                        .redacted(reason: .placeholder)
                    }
                    PageRule()
                }
            } else if trending.isEmpty {
                InlineErrorCard(message: errorMessage ?? "人气榜暂时没有送达。") {
                    Task { await load(force: true) }
                }
            } else {
                VStack(spacing: 0) {
                    PageRule()
                    ForEach(Array(trending.prefix(4))) { novel in
                        NavigationLink(value: novel) {
                            TrendingRailRow(novel: novel)
                        }
                        .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                        .macHoverRow(cornerRadius: 8)
                        .contextMenu { NovelContextActions(novel: novel) }
                        if novel.id != trending.prefix(4).last?.id {
                            Hairline().padding(.leading, 74)
                        }
                    }
                    PageRule()
                }
            }
        }
    }

    // MARK: Genres

    private var genreSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading("按心情找书") { EmptyView() }
            VStack(spacing: 0) {
                ForEach(Array([BigGenre.romance, .fantasy, .literature, .scienceFiction, .other].enumerated()), id: \.element.id) { index, genre in
                    Button {
                        app.openSearch(genre: genre)
                    } label: {
                        GenreIndexRow(genre: genre)
                    }
                    .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                    if index < 4 { Hairline().padding(.leading, 0) }
                }
                PageRule()
            }
            .padding(.top, -2)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            Hairline()
            HStack(alignment: .top, spacing: 8) {
                Text("作品信息与正文来自 小説家になろう。\n栞 是非官方阅读器，作品权利归各作者所有。")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineSpacing(2.5)
                Spacer()
                Link(destination: URL(string: "https://syosetu.com/")!) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.inkTertiary)
                }
                .accessibilityLabel("在浏览器中打开小説家になろう")
            }
        }
        .padding(.top, 4)
    }

    // MARK: Loading

    private func load(force: Bool = false) async {
        isLoading = true
        errorMessage = nil
        async let rankTask = app.api.dailyRanking()
        async let trendTask = app.api.trending(limit: 10)

        let trendNovels: [Novel]
        var trendFailure: Error?
        do {
            trendNovels = try await trendTask
        } catch {
            trendNovels = []
            trendFailure = error
        }
        do {
            let raw = try await rankTask
            guard !Task.isCancelled else {
                isLoading = false
                hasLoaded = !ranking.isEmpty || !trending.isEmpty
                return
            }
            let loaded = raw.map { RankedNovel(novel: $0.novel, rank: $0.rank, point: $0.point) }
            withAnimation(.easeOut(duration: 0.3)) {
                ranking = loaded
                // Keep the previous rail if the new request returned no
                // usable items; a failed refresh must not erase content.
                if !trendNovels.isEmpty || trending.isEmpty {
                    trending = trendNovels
                }
                errorMessage = trendFailure?.isAppCancellation == true
                    ? nil
                    : trendFailure?.localizedDescription
                isLoading = false
                hasLoaded = true
            }
        } catch {
            if !trendNovels.isEmpty || trending.isEmpty {
                trending = trendNovels
            }
            if error.isAppCancellation {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
            isLoading = false
            hasLoaded = !ranking.isEmpty || !trending.isEmpty
        }
    }
}

// MARK: - Continue card

private struct ContinueReadingCard: View {
    let book: ShelfBook
    var isWide = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: isWide ? 24 : 18) {
                BookCover(
                    title: book.novel.title,
                    author: book.novel.author,
                    code: book.novel.code
                )
                .frame(width: isWide ? 108 : 92, height: isWide ? 162 : 138)

                VStack(alignment: .leading, spacing: 6) {
                    Text(book.novel.title)
                        .font(Typo.bookTitle(isWide ? 26 : 23))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("\(book.novel.author) · \(book.currentChapterLabel)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                        .padding(.bottom, 3)

                    HStack(spacing: 8) {
                        ProgressTrack(value: book.progress, height: 2.5)
                            .frame(maxWidth: isWide ? 360 : 170)
                        Text("\(Int(book.progress * 100))%")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkTertiary)
                    }

                    if !isWide {
                        HStack(spacing: 7) {
                            Text(book.progress > 0 ? "继续阅读" : "开始阅读")
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .padding(.top, 5)
                    }
                }
                .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)

                if isWide {
                    VStack(alignment: .trailing, spacing: 7) {
                        Text(book.progress > 0 ? "继续阅读" : "开始阅读")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.vermilion)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.vermilion)
                    }
                    .padding(.leading, 22)
                    .padding(.trailing, 20)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Palette.line.opacity(0.75))
                            .frame(width: 0.7, height: 38)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 8)
        }
        .buttonStyle(PressableStyle(scale: 0.992, dim: 0.9))
        .accessibilityLabel("继续阅读《\(book.novel.title)》，进度 \(Int(book.progress * 100))%")
    }
}

// MARK: - Rank row

private struct RankRow: View {
    let item: RankedNovel

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(String(format: "%02d", item.rank))
                    .font(.system(size: 23, weight: .regular, design: .serif))
                    .foregroundStyle(item.rank <= 3 ? Palette.vermilion : Palette.inkTertiary)
                Rectangle()
                    .fill(item.rank <= 3 ? Palette.vermilion.opacity(0.5) : Palette.lineStrong.opacity(0.35))
                    .frame(width: 17, height: 0.6)
            }
            .frame(width: 36, alignment: .trailing)

            BookCover(
                title: item.novel.title,
                author: item.novel.author,
                code: item.novel.code,
                compact: true,
                showSpine: false
            )
            .frame(width: 39, height: 58)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.novel.title)
                    .font(Typo.bookTitle(15.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(item.novel.author) · \(item.novel.genreLabel)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text("\(item.point.formatted()) pt")
                    Text("\(item.novel.chapterCount) 话")
                    if item.novel.isCompleted { Text("完结") }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
            }
            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkTertiary.opacity(0.45))
        }
        .padding(.vertical, 13)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
    }
}

private struct LoadingRankRow: View {
    let index: Int

    var body: some View {
        HStack(spacing: 13) {
            Text(String(format: "%02d", index + 1))
                .font(.system(size: 19, weight: .medium, design: .serif))
                .foregroundStyle(Palette.inkTertiary.opacity(0.4))
                .frame(width: 34, alignment: .leading)
            RoundedRectangle(cornerRadius: 5).fill(Palette.paperDeep).frame(width: 40, height: 60)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(width: 210, height: 12)
                RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.6)).frame(width: 130, height: 9)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .redacted(reason: .placeholder)
    }
}

// MARK: - Trending rail

private struct TrendingRailRow: View {
    let novel: Novel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BookCover(
                title: novel.title,
                author: novel.author,
                code: novel.code,
                compact: true,
                showSpine: false
            )
            .frame(width: 62, height: 93)

            VStack(alignment: .leading, spacing: 5) {
                Text(novel.title)
                    .font(Typo.bookTitle(13.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(novel.author)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(novel.genreLabel)
                        .foregroundStyle(Palette.vermilion)
                    if novel.isCompleted {
                        Text("·")
                        Text("完结")
                            .foregroundStyle(Palette.moss)
                    }
                    Text("·")
                    Text("\(novel.chapterCount) 话")
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .padding(.top, 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

// MARK: - Trending card

private struct TrendingBookCard: View {
    let novel: Novel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BookCover(
                title: novel.title,
                author: novel.author,
                code: novel.code,
                compact: true
            )
            .frame(width: 124, height: 186)

            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(Typo.bookTitle(14))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(height: 38, alignment: .top)
                Text(novel.author)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                Text(novel.genreLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .padding(.top, 1)
            }
            .frame(width: 124, alignment: .leading)
        }
    }
}

private struct GenreIndexRow: View {
    let genre: BigGenre

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                Circle()
                    .stroke(genreTint.opacity(0.45), lineWidth: 0.7)
                    .frame(width: 26, height: 26)
                Image(systemName: genre.symbol)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(genreTint)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(genre.label)
                    .font(.system(size: 14, weight: .medium, design: .serif))
                    .foregroundStyle(Palette.ink)
                Text(genre.japaneseLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkTertiary.opacity(0.45))
        }
        .padding(.vertical, 11)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
    }

    private var genreTint: Color {
        switch genre {
        case .romance: Palette.vermilion
        case .fantasy: Palette.gold
        case .literature: Palette.moss
        case .scienceFiction: Palette.indigo
        case .other: Palette.inkSecondary
        default: Palette.inkSecondary
        }
    }
}

struct InlineErrorCard: View {
    var title: String = "没能连接上作品库"
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 16))
                .foregroundStyle(Palette.vermilion)
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(3)
                Button("重试", action: retry)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(PressableStyle(scale: 0.95, dim: 0.8))
            }
            Spacer()
        }
        .padding(16)
        .cardSurface(cornerRadius: 16)
    }
}

