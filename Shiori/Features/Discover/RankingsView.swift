import SwiftUI

enum RankingPeriod: String, CaseIterable, Identifiable {
    case daily
    case weekly
    case monthly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .daily: "日榜"
        case .weekly: "周榜"
        case .monthly: "月榜"
        }
    }

    var symbol: String {
        switch self {
        case .daily: "sun.max"
        case .weekly: "calendar"
        case .monthly: "calendar.badge.clock"
        }
    }
}

struct RankingEntry: Identifiable {
    var novel: Novel
    var rank: Int
    var point: Int
    var id: String { novel.code }
}

struct RankingsView: View {
    var showsPageHeader = true
    @Environment(AppEnvironment.self) private var app
    @State private var period: RankingPeriod = .daily
    @State private var genre: BigGenre?
    @State private var entries: [RankingEntry] = []
    @State private var cache: [RankingPeriod: [RankingEntry]] = [:]
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Identity of the newest request, so a superseded one cannot overwrite the
    /// state of the period the user is actually looking at.
    @State private var loadToken = UUID()
    @State private var isWide = false

    private var filteredEntries: [RankingEntry] {
        guard let genre else { return entries }
        return entries.filter { $0.novel.bigGenre == genre }
    }

    private let rowsLimit = 100

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                header
                if isLoading && entries.isEmpty {
                    loadingRows
                } else if let errorMessage, entries.isEmpty {
                    InlineErrorCard(message: errorMessage) {
                        Task { await load(force: true) }
                    }
                } else {
                    if let errorMessage, !entries.isEmpty {
                        InlineErrorCard(message: errorMessage) {
                            Task { await load(force: true) }
                        }
                        .padding(.bottom, 12)
                    }
                    genreFilter
                    if filteredEntries.isEmpty {
                        EmptyStateView(
                            symbol: "chart.bar.xaxis",
                            title: "这一栏暂时空着",
                            message: "换一个分类，或稍后刷新榜单。"
                        ) {
                            Button("看全部") { genre = nil }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        .padding(.top, 18)
                    } else {
                        rankingList
                    }
                }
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
        .navigationTitle("排行榜")
        .mastheadTitle(showsPageHeader ? nil : "排行榜")
        #if os(iOS)
        .inlineNavigationTitle()
        #endif
        .task(id: period) {
            if let cached = cache[period], !cached.isEmpty {
                entries = cached
                isLoading = false
            } else {
                entries = []
                await load()
            }
        }
        .refreshable { await load(force: true) }
        .onChange(of: app.feedRefreshToken) { _, _ in
            guard app.selectedSection == .rankings else { return }
            Task { await load(force: true) }
        }
        #if os(macOS)
        .mastheadActions {
            FeedRefreshButton(isLoading: isLoading) { app.requestFeedRefresh() }
        }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showsPageHeader {
                HStack(alignment: .lastTextBaseline) {
                    Text("排行榜")
                        .font(Typo.display(31))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                    Spacer()
                    if !entries.isEmpty {
                        Text("\(filteredEntries.count) 部")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
            }

            HStack(alignment: .center, spacing: 10) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(RankingPeriod.allCases) { option in
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    period = option
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: option.symbol)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(option.label)
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(period == option ? Palette.cream : Palette.inkSecondary)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(
                                    Capsule().fill(period == option ? Palette.vermilionFill : Palette.surface.opacity(0.92))
                                )
                                .overlay(
                                    Capsule().stroke(period == option ? Color.clear : Palette.lineStrong.opacity(0.55), lineWidth: 0.7)
                                )
                                .contentShape(Capsule())
                                .minimumHitTarget()
                            }
                            .buttonStyle(.plain)
                            .macHoverRow(cornerRadius: 18)
                            .accessibilityAddTraits(period == option ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
                }
                .pageScrollIndicators()

                if !showsPageHeader, !entries.isEmpty {
                    Text("\(filteredEntries.count) 部")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize()
                }
            }

            PageRule()
        }
    }

    private var genreFilter: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                genreChip(nil, title: "全部")
                ForEach([BigGenre.romance, .fantasy, .literature, .scienceFiction, .other, .noGenre]) { option in
                    genreChip(option, title: option == .noGenre ? "无类型" : option.label)
                }
            }
            .padding(.vertical, 1)
        }
        .pageScrollIndicators()
    }

    private func genreChip(_ option: BigGenre?, title: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) { genre = option }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: genre == option ? .semibold : .regular))
                .foregroundStyle(genre == option ? Palette.vermilion : Palette.inkSecondary)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(Capsule().fill(genre == option ? Palette.vermilionSoft : Color.clear))
                .overlay(Capsule().stroke(genre == option ? Palette.vermilion.opacity(0.22) : Palette.line.opacity(0.55), lineWidth: 0.6))
                .contentShape(Capsule())
                .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 16)
        .accessibilityAddTraits(genre == option ? .isSelected : [])
    }

    private var rankingList: some View {
        LazyVStack(spacing: 0) {
            PageRule()
            ForEach(filteredEntries) { entry in
                NavigationLink(value: entry.novel) {
                    RankingEntryRow(entry: entry)
                }
                .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                .macHoverRow(cornerRadius: 8)
                .contextMenu { NovelContextActions(novel: entry.novel) }
                Hairline().padding(.leading, 82)
            }
        }
    }

    private var loadingRows: some View {
        VStack(spacing: 0) {
            PageRule()
            ForEach(0..<7, id: \.self) { index in
                HStack(spacing: 13) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Palette.paperDeep)
                        .frame(width: 34, height: 28)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Palette.paperDeep)
                        .frame(width: 54, height: 81)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep).frame(height: 12)
                        RoundedRectangle(cornerRadius: 3).fill(Palette.paperDeep.opacity(0.6)).frame(width: 150, height: 9)
                    }
                }
                .padding(.vertical, 13)
                .redacted(reason: .placeholder)
                if index < 6 { Hairline().padding(.leading, 82) }
            }
            PageRule()
        }
    }

    private func load(force: Bool = false) async {
        let requestedPeriod = period
        let token = UUID()
        loadToken = token

        if !force, let cached = cache[requestedPeriod], !cached.isEmpty {
            entries = cached
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let result: [(novel: Novel, rank: Int, point: Int)]
            switch requestedPeriod {
            case .daily:
                result = try await app.api.dailyRanking()
            case .weekly:
                result = try await app.api.weeklyRanking()
            case .monthly:
                result = try await app.api.monthlyRanking()
            }
            // A superseded request must not write anything: re-reading `period`
            // after the await used to cache daily rows under the weekly key and
            // clear the new period's error message.
            guard loadToken == token, requestedPeriod == period, !Task.isCancelled else { return }
            let mapped = result.prefix(rowsLimit).map {
                RankingEntry(novel: $0.novel, rank: $0.rank, point: $0.point)
            }
            entries = Array(mapped)
            cache[requestedPeriod] = entries
            errorMessage = nil
        } catch {
            guard loadToken == token, requestedPeriod == period else { return }
            if error.isAppCancellation {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
        }
        if loadToken == token, requestedPeriod == period {
            isLoading = false
        }
    }
}

private struct RankingEntryRow: View {
    let entry: RankingEntry

    private var rankColor: Color {
        switch entry.rank {
        case 1: Palette.gold
        case 2: Palette.inkSecondary
        case 3: Palette.vermilion
        default: Palette.inkTertiary
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            Text(String(format: "%02d", entry.rank))
                .font(.system(size: 21, weight: .medium, design: .serif))
                .foregroundStyle(rankColor)
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)

            BookCover(
                title: entry.novel.title,
                author: entry.novel.author,
                code: entry.novel.code,
                compact: true,
                showSpine: false
            )
            .frame(width: 54, height: 81)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.novel.title)
                    .font(Typo.bookTitle(16))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(entry.novel.author)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                HStack(spacing: 7) {
                    Text(entry.novel.genreLabel)
                        .foregroundStyle(Palette.vermilion)
                    Text("·")
                    Text(entry.novel.isShortStory ? "短篇" : "\(entry.novel.chapterCount) 话")
                    if entry.novel.isCompleted {
                        Text("·")
                        Text("完结")
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                Text("\(entry.point.formatted()) pt")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.inkSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
            }
            .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.vertical, 13)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
    }
}
