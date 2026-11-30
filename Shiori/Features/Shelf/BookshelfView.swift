import SwiftUI

struct BookshelfView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var filter: ReadingStatus?
    @State private var sort: ShelfSort = .recent
    @State private var localQuery = ""
    @State private var pendingRemoval: ShelfBook?
    @State private var batchRequest: BatchManagementRequest?

    private var books: [ShelfBook] {
        var result = app.library.sortedBooks(status: filter, sort: sort)
        let query = localQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter {
                $0.novel.title.localizedCaseInsensitiveContains(query)
                    || $0.novel.author.localizedCaseInsensitiveContains(query)
            }
        }
        return result
    }

    private let columns = [GridItem(.adaptive(minimum: 126, maximum: 176), spacing: 16, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                PaperSearchField(text: $localQuery, prompt: "在书架中查找")
                filterBar
                if books.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(books) { book in
                            ShelfBookCard(book: book) {
                                app.continueReading(book)
                            }
                            .contextMenu {
                                Button {
                                    app.continueReading(book)
                                } label: {
                                    Label("继续阅读", systemImage: "book")
                                }
                                Button {
                                    app.openReader(novel: book.novel, chapterIndex: 1, pageIndex: 0)
                                } label: {
                                    Label("从头开始", systemImage: "arrow.counterclockwise")
                                }
                                Divider()
                                Menu("阅读状态") {
                                    ForEach(ReadingStatus.allCases) { status in
                                        Button {
                                            app.library.setStatus(status, code: book.novel.code)
                                        } label: {
                                            Label(status.label, systemImage: status.symbol)
                                        }
                                    }
                                }
                                Button {
                                    app.library.togglePinned(code: book.novel.code)
                                } label: {
                                    Label(book.isPinned ? "取消置顶" : "置顶", systemImage: "pin")
                                }
                                Divider()
                                Button {
                                    openBatchManager(seededWith: book)
                                } label: {
                                    Label("批量管理", systemImage: "checklist")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    pendingRemoval = book
                                } label: {
                                    Label("移出书架", systemImage: "trash")
                                }
                            }
                        }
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
        .confirmationDialog(
            "移出书架？",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移出书架", role: .destructive) {
                if let book = pendingRemoval {
                    app.removeFromShelf(code: book.novel.code)
                    app.showToast("已从书架移除", symbol: "books.vertical")
                }
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("阅读进度会一并移除；已缓存章节仍保留在设备上。")
        }
        .sheet(item: $batchRequest) { request in
            BatchManagementView(initialSelection: request.selection)
                .id(request.id)
                .pageChrome(.sheet)
        }
    }

    private func openBatchManager(seededWith book: ShelfBook? = nil) {
        batchRequest = BatchManagementRequest(
            selection: book.map { Set([$0.novel.code]) } ?? []
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("我的书架")
                        .font(Typo.display(32))
                        .foregroundStyle(Palette.ink)
                        .tracking(-0.4)
                }
                Spacer()
                Button {
                    openBatchManager()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checklist")
                            .font(.system(size: 11, weight: .semibold))
                        Text("批量管理")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.95, dim: 0.85))
                .macHoverRow(cornerRadius: 8)
                .help("批量缓存、翻译或整理藏书")
                .accessibilityLabel("批量管理")
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(ShelfSort.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(sort.label)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .iconMenuStyle()
                .macHoverRow(cornerRadius: 8)
                .help("书架排序")
                .accessibilityLabel("书架排序")
            }

            HStack(spacing: 14) {
                Text("\(app.library.count) 本藏书")
                Text("·")
                Text("\(app.library.readingCount) 本在读")
                Text("·")
                Text("\(app.library.completedCount) 本读完")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.inkTertiary)
        }
        .padding(.top, 10)
    }

    private var filterBar: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .bottom, spacing: 22) {
                filterTab(nil, title: "全部", count: app.library.count)
                ForEach(ReadingStatus.allCases) { status in
                    let count = app.library.books.filter { $0.status == status }.count
                    if count > 0 || filter == status {
                        filterTab(status, title: status.label, count: count)
                    }
                }
            }
            .padding(.horizontal, 1)
        }
        .pageScrollIndicators()
        .padding(.bottom, 1)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func filterTab(_ status: ReadingStatus?, title: String, count: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) { filter = status }
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: filter == status ? .semibold : .medium))
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .opacity(0.65)
                }
                .foregroundStyle(filter == status ? Palette.vermilion : Palette.inkSecondary)
                Rectangle()
                    .fill(filter == status ? Palette.vermilion : Color.clear)
                    .frame(height: 1.2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 8)
    }

    private var emptyState: some View {
        // `books` is already filtered. Without this split, a status filter that
        // hides everything claimed the whole shelf was empty and offered "去搜索"
        // instead of a way back to the full list.
        let isSearching = !localQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isFiltering = filter != nil
        return EmptyStateView(
            symbol: isSearching ? "magnifyingglass" : (isFiltering ? "line.3.horizontal.decrease.circle" : "books.vertical"),
            title: isSearching ? "没有匹配的书" : (isFiltering ? "这一栏还是空的" : "书架还是空的"),
            message: isSearching
                ? "换一个关键词，或看看其他阅读状态。"
                : (isFiltering
                    ? "「\(filter?.label ?? "")」里还没有书，切换到全部看看。"
                    : "在搜索或首页找到喜欢的作品，加入书架后，阅读进度会一直留在这里。")
        ) {
            if isSearching {
                Button("清除搜索") { localQuery = "" }
                    .buttonStyle(SecondaryButtonStyle())
            } else if isFiltering {
                Button("显示全部") { filter = nil }
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                Button {
                    app.openSearch()
                } label: {
                    Label("去搜索作品", systemImage: "magnifyingglass")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(.top, 40)
    }
}

private struct ShelfBookCard: View {
    let book: ShelfBook
    let onContinue: () -> Void
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: book.novel) {
                ZStack(alignment: .topTrailing) {
                    BookCover(
                        title: book.novel.title,
                        author: book.novel.author,
                        code: book.novel.code,
                        progress: book.progress > 0 ? book.progress : nil
                    )
                    if book.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.cream)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Palette.vermilionFill.opacity(0.9)))
                            .padding(6)
                            .accessibilityLabel("已置顶")
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.975))

            // A hairline shelf under each book object.
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Palette.lineStrong.opacity(0.12), Palette.lineStrong.opacity(0.55), Palette.lineStrong.opacity(0.10)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 0.7)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                NavigationLink(value: book.novel) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.novel.title)
                            .font(Typo.bookTitle(14))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(minHeight: 34, alignment: .top)
                        HStack(spacing: 5) {
                            Text(book.status.label)
                                .foregroundStyle(Palette.vermilion)
                            Text("·")
                            Text(book.currentChapterLabel)
                                .lineLimit(1)
                            if book.progress > 0 {
                                Text("·")
                                Text("\(Int(book.progress * 100))%")
                            }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.995, dim: 0.9))

                Button(action: onContinue) {
                    HStack(spacing: 4) {
                        Text(book.progress > 0 ? "继续阅读" : "开始阅读")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                    .frame(minHeight: 26, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.97, dim: 0.8))
                .accessibilityLabel("\(book.progress > 0 ? "继续阅读" : "开始阅读")《\(book.novel.title)》")
            }
        }
        .macHoverCard(cornerRadius: 10)
    }
}
