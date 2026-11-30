import SwiftUI

/// Fully expanded table of contents pushed from the novel detail page. Unlike
/// the compact inline column, every group is shown at once and the list uses the
/// full page height.
struct NovelTOCPage: View {
    let groups: [ChapterGroup]
    let currentChapterIndex: Int
    let bookCode: String
    let language: TranslationLanguage
    let onSelect: (Int) -> Void

    @Environment(AppEnvironment.self) private var app
    @State private var query = ""
    @State private var availableWidth: CGFloat = 400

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

    var body: some View {
        VStack(spacing: 0) {
            PaperSearchField(text: $query, prompt: "搜索章节")
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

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
                                    ForEach(group.chapters) { chapter in
                                        chapterRow(chapter)
                                        Hairline().padding(.leading, 62)
                                    }
                                } header: {
                                    HStack(spacing: 8) {
                                        Text(group.title)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(Palette.inkSecondary)
                                        Text("\(group.chapters.count)")
                                            .font(.system(size: 11, weight: .medium, design: .rounded))
                                            .foregroundStyle(Palette.inkTertiary)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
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
                            proxy.scrollTo(currentChapterIndex, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(Palette.paper)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .task {
            await app.chapterStatus.load(book: bookCode, language: language)
        }
        .navigationTitle("目录")
        #if os(iOS)
        .inlineNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        #endif
    }

    private func translatedTitle(_ index: Int) -> String? {
        app.chapterStatus.translatedTitle(index, book: bookCode, language: language)
    }

    private func chapterRow(_ chapter: TOCChapter) -> some View {
        Button {
            onSelect(chapter.index)
        } label: {
            HStack(spacing: 12) {
                Text(String(format: "%03d", chapter.index))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(chapter.index == currentChapterIndex ? Palette.vermilion : Palette.inkTertiary)
                    .frame(width: 39, alignment: .trailing)

                VStack(alignment: .leading, spacing: 2) {
                    Text(translatedTitle(chapter.index) ?? chapter.title)
                        .font(.system(size: 14.5))
                        .foregroundStyle(chapter.index == currentChapterIndex ? Palette.vermilion : Palette.ink)
                        .lineLimit(2)
                    if let translated = translatedTitle(chapter.index),
                       translated != chapter.title {
                        Text(chapter.title)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ChapterStatusBadges(
                    isTranslated: app.chapterStatus.isTranslated(
                        chapter.index,
                        book: bookCode,
                        language: language
                    ),
                    isCached: app.chapterStatus.isCached(chapter.index, book: bookCode)
                )
                if chapter.index == currentChapterIndex, availableWidth >= 360 {
                    Text("读到这里")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.vermilion)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Palette.vermilionSoft))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 8)
        .id(chapter.index)
    }
}
