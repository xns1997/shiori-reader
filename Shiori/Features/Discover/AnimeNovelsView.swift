import SwiftUI

struct AnimeNovelsView: View {
    var showsPageHeader = true
    @Environment(AppEnvironment.self) private var app
    @State private var entries: [AnimeCatalogEntry] = []
    @State private var years: [Int] = []
    @State private var selectedYear: Int?
    @State private var loadedYear: Int?
    @State private var seasonOrder: [AnimeSeason] = []
    @State private var totalCount = 0
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @State private var loadToken = UUID()
    @State private var isWide = false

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
        .bambooCorner()
        .measureWideLayout(isWide: $isWide)
        .navigationTitle("动画化小说")
        .mastheadTitle(showsPageHeader ? nil : "动画化小说")
        #if os(iOS)
        .inlineNavigationTitle()
        #endif
        .task {
            guard !hasLoaded else { return }
            await load(force: false)
        }
        .refreshable { await load(force: true) }
        .onChange(of: app.feedRefreshToken) { _, _ in
            guard app.selectedSection == .anime else { return }
            Task { await load(force: true) }
        }
        #if os(macOS)
        .mastheadActions {
            FeedRefreshButton(isLoading: isLoading) { app.requestFeedRefresh() }
        }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsPageHeader {
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    Text("动画化小说")
                        .font(Typo.display(31))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                    Spacer(minLength: 8)
                    if totalCount > 0 {
                        Text("\(totalCount.formatted()) 部")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                Text("来自官方网站 · 按动画季度分组")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
            }
            // The year picker is the only way to reach other years, so it must
            // live outside the page-header branch: on iPhone this screen is only
            // ever reached through a push that hides the header.
            HStack(alignment: .center, spacing: 10) {
                if !showsPageHeader, totalCount > 0 {
                    Text("\(totalCount.formatted()) 部")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkSecondary)
                }
                Spacer(minLength: 8)
                yearMenu
            }
            PageRule()
        }
    }

    private var yearMenu: some View {
        let displayedYear = selectedYear ?? loadedYear ?? Calendar.current.component(.year, from: .now)
        return Menu {
            ForEach(years, id: \.self) { year in
                Button {
                    selectedYear = year
                    Task { await load(year: year, force: true) }
                } label: {
                    HStack(spacing: 6) {
                        if year == displayedYear {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(verbatim: "\(year) 年")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "\(displayedYear) 年")
                    .font(.system(size: 11.5, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(Palette.paperDeep.opacity(0.72)))
            .overlay(Capsule().stroke(Palette.line.opacity(0.7), lineWidth: 0.6))
        }
        .iconMenuStyle()
        .disabled(years.isEmpty)
        .accessibilityLabel("选择动画年份")
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            loadingView
        } else if entries.isEmpty, let errorMessage {
            InlineErrorCard(message: errorMessage) {
                Task { await load(year: selectedYear, force: true) }
            }
        } else if entries.isEmpty {
            EmptyStateView(
                symbol: "play.tv",
                title: "暂时没有找到动画化作品",
                message: "稍后刷新，或切换其他年份。"
            ) {
                Button("刷新") { Task { await load(year: selectedYear, force: true) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
        } else {
            catalogList
        }
    }

    private struct SeasonGroup: Identifiable {
        let year: Int
        let season: AnimeSeason
        let entries: [AnimeCatalogEntry]

        var id: String { "\(year)-\(season.rawValue)" }
        var label: String { "\(year) \(season.label)动画" }
    }

    private var groups: [SeasonGroup] {
        var buckets: [String: [AnimeCatalogEntry]] = [:]
        for entry in entries {
            buckets["\(entry.year)-\(entry.season.rawValue)", default: []].append(entry)
        }

        let order = seasonOrder.enumerated().reduce(into: [AnimeSeason: Int]()) {
            $0[$1.element] = $1.offset
        }
        return buckets.map { key, values in
            SeasonGroup(year: values.first?.year ?? loadedYear ?? 0,
                        season: values.first?.season ?? .winter,
                        entries: values)
        }
        .sorted {
            if $0.year != $1.year { return $0.year > $1.year }
            let lhs = order[$0.season] ?? 0
            let rhs = order[$1.season] ?? 0
            if lhs != rhs { return lhs < rhs }
            return $0.season.rawValue < $1.season.rawValue
        }
    }

    private var catalogList: some View {
        VStack(spacing: 18) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(group.label)
                            .font(Typo.section(19))
                            .foregroundStyle(Palette.ink)
                        Text("\(group.entries.count) 部")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkTertiary)
                        Spacer()
                    }
                    .padding(.top, 2)
                    .overlay(alignment: .bottom) { PageRule() }
                    .padding(.bottom, 3)

                    LazyVGrid(
                        columns: isWide ? columns : [GridItem(.flexible(), spacing: 0)],
                        alignment: .leading,
                        spacing: 0
                    ) {
                        ForEach(group.entries) { entry in
                            NavigationLink(value: entry.novel) {
                                AnimeCatalogRow(entry: entry)
                                    .frame(height: isWide ? 136 : nil, alignment: .top)
                            }
                            .buttonStyle(PressableStyle(scale: 0.995, dim: 0.86))
                            .macHoverRow(cornerRadius: 8)
                            .contextMenu { NovelContextActions(novel: entry.novel) }
                            .overlay(alignment: .bottom) { Hairline() }
                        }
                    }
                }
            }

            if isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let errorMessage {
                InlineErrorCard(message: errorMessage) {
                    Task { await load(year: selectedYear, force: true) }
                }
                .padding(.top, 8)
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

    private func load(year: Int? = nil, force: Bool = false, allowRetry: Bool = true) async {
        let requestedYear = year ?? loadedYear ?? selectedYear
        if !force, hasLoaded, selectedYear == requestedYear { return }

        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil
        let previousYear = loadedYear

        do {
            let page = try await app.web.animeCatalog(year: requestedYear)
            guard loadToken == token else { return }
            guard !Task.isCancelled else {
                // The token still matches, so no newer load owns the spinner;
                // leaving `isLoading` set made it spin forever under the list.
                isLoading = false
                return
            }
            entries = page.entries
            years = page.years
            selectedYear = page.year
            loadedYear = page.year
            seasonOrder = page.seasonOrder
            totalCount = page.entries.count
            errorMessage = nil
            hasLoaded = true
        } catch {
            guard loadToken == token else { return }
            if error.isAppCancellation {
                errorMessage = nil
                hasLoaded = !entries.isEmpty
                if allowRetry, !Task.isCancelled {
                    isLoading = false
                    try? await Task.sleep(for: .milliseconds(220))
                    if !Task.isCancelled {
                        await load(year: requestedYear, force: true, allowRetry: false)
                    }
                    return
                }
            } else {
                errorMessage = error.localizedDescription
                // Keep the menu on the year whose entries are still visible.
                selectedYear = previousYear
            }
        }
        isLoading = false
    }
}

private struct AnimeCatalogCover: View {
    let entry: AnimeCatalogEntry

    var body: some View {
        Group {
            if let imageURL = entry.imageURL {
                AsyncImage(url: imageURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .empty:
                        fallback
                            .overlay {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(Palette.inkSecondary)
                            }
                    case .failure:
                        fallback
                    @unknown default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: 54, height: 81)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Palette.line.opacity(0.55), lineWidth: 0.6)
        }
        .accessibilityLabel("《\(entry.novel.title)》动画主视觉")
    }

    private var fallback: some View {
        BookCover(
            title: entry.novel.title,
            author: entry.novel.author,
            code: entry.novel.code,
            compact: true,
            showSpine: false
        )
    }
}

private struct AnimeCatalogRow: View {
    let entry: AnimeCatalogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            AnimeCatalogCover(entry: entry)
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
                Text(entry.novel.synopsis.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(2)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 7) {
                    Text(entry.novel.genreLabel)
                        .foregroundStyle(Palette.vermilion)
                    Text("·")
                    Text(verbatim: "\(entry.year) \(entry.season.label)动画")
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
