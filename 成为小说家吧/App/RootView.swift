import SwiftUI

private enum AppRoute: Hashable {
    case settings
    case data
    case rankings
    case anime
    case glossary
}

struct RootView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var sidebarVisible = true
    @State private var errorReporter = AppErrorReporter.shared
    @State private var hostSize = CGSize(width: 1_200, height: 820)

    private var usesSplitLayout: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular && verticalSizeClass == .regular
        #endif
    }

    var body: some View {
        @Bindable var app = app
        Group {
            if usesSplitLayout {
                splitLayout
            } else {
                phoneTabs
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            hostSize = size
        }
        .tint(Palette.vermilion)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            app.library.saveNow()
            app.glossary.saveNow()
        }
        .animation(.easeInOut(duration: 0.22), value: app.selectedSection)
        #if os(macOS)
        .sheet(item: $app.readerRequest) { request in
            // The reader follows the main window instead of using a fixed
            // sheet size. Wide windows get a spread; tall/narrow windows get
            // a single page automatically from LayoutMetrics.
            let horizontalInset: CGFloat = hostSize.width > 900 ? 48 : 24
            let verticalInset: CGFloat = hostSize.height > 700 ? 48 : 24
            let readerWidth = max(360, hostSize.width - horizontalInset)
            let readerHeight = max(360, hostSize.height - verticalInset)
            ReaderScreen(request: request, app: app)
                .frame(width: readerWidth, height: readerHeight)
                .environment(app)
        }
        #else
        .fullScreenCover(item: $app.readerRequest) { request in
            ReaderScreen(request: request, app: app)
                .environment(app)
        }
        #endif
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                ToastView(message: toast)
                    .padding(.bottom, usesSplitLayout ? 24 : 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(2.6))
                        guard app.toast?.id == toast.id else { return }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                            app.toast = nil
                        }
                    }
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.9), value: app.toast?.id)
        .alert(item: Binding(
            get: { errorReporter.current },
            set: { if $0 == nil { errorReporter.dismiss() } }
        )) { failure in
            if let retry = failure.retry {
                Alert(
                    title: Text(failure.title),
                    message: Text(failure.message),
                    primaryButton: .default(Text("重试"), action: retry),
                    secondaryButton: .cancel(Text("关闭")) { errorReporter.dismiss() }
                )
            } else {
                Alert(
                    title: Text(failure.title),
                    message: Text(failure.message),
                    dismissButton: .default(Text("确定")) { errorReporter.dismiss() }
                )
            }
        }
        .task {
            #if DEBUG
            handleDemoArguments()
            #endif
        }
    }

    #if DEBUG
    private func handleDemoArguments() {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-demo"), index + 1 < args.count else { return }
        switch args[index + 1] {
        case "reader":
            var novel = Novel.placeholder(code: "N7972MZ")
            novel.title = "勇気を出せば？"
            novel.author = "結城絡繰"
            app.openReader(novel: novel, chapterIndex: 1)
        case "readerLast":
            var novel = Novel.placeholder(code: "N7972MZ")
            novel.title = "勇気を出せば？"
            novel.author = "結城絡繰"
            app.openReader(novel: novel, chapterIndex: 3, pageIndex: 2)
        case "search":
            app.selectedSection = .search
            app.searchIntent = SearchIntent(query: "転生", bigGenre: nil)
        case "recommendations":
            app.selectedSection = .recommendations
        case "rankings":
            app.selectedSection = .rankings
        case "anime":
            app.selectedSection = .anime
        case "bookshelf":
            app.selectedSection = .bookshelf
        case "library":
            app.selectedSection = .library
        case "glossary", "bookGlossary":
            app.selectedSection = .glossary
        case "settings", "settingsSection", "model", "data":
            app.selectedSection = .settings
        default:
            break
        }
    }
    #endif

    // MARK: Phone

    private var phoneTabs: some View {
        @Bindable var app = app
        return TabView(selection: $app.selectedSection) {
            ForEach(AppSection.phoneTabs) { section in
                SectionNavigation(section: section, onToggleSidebar: nil)
                    .tabItem { Label(section.label, systemImage: section.symbol) }
                    .tag(section)
            }
        }
        .background(Palette.paper)
        #if os(iOS)
        .toolbarBackground(Palette.surface.opacity(0.96), for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        #endif
    }

    // MARK: iPad & Mac

    private var splitLayout: some View {
        @Bindable var app = app
        return GeometryReader { proxy in
            let sidebarFits = proxy.size.width >= 980
            let showsSidebar = sidebarVisible && sidebarFits
            HStack(spacing: 0) {
                if showsSidebar {
                    SidebarView()
                        .frame(width: min(268, max(232, proxy.size.width * 0.23)))
                        .background(Palette.paper)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }

                if showsSidebar {
                    Rectangle()
                        .fill(Palette.line.opacity(0.7))
                        .frame(width: 0.6)
                        .ignoresSafeArea()
                }

                SectionNavigation(
                    section: app.selectedSection,
                    onToggleSidebar: sidebarFits ? {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) {
                            sidebarVisible.toggle()
                        }
                    } : nil
                )
                .id(app.selectedSection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Palette.paper)
            .animation(.easeInOut(duration: 0.22), value: showsSidebar)
        }
    }
}

private struct SectionNavigation: View {
    let section: AppSection
    var onToggleSidebar: (() -> Void)?
    @Environment(AppEnvironment.self) private var app
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            SectionContentView(section: section)
                .safeAreaInset(edge: .top, spacing: 0) {
                    AppMasthead(
                        section: section,
                        onToggleSidebar: onToggleSidebar,
                        onOpenSettings: { path.append(AppRoute.settings) },
                        onOpenDiscover: { destination in
                            switch destination {
                            case .rankings: path.append(AppRoute.rankings)
                            case .anime: path.append(AppRoute.anime)
                            default: break
                            }
                        }
                    )
                }
                .hidesNavigationChrome()
                .navigationDestination(for: Novel.self) { novel in
                    NovelDetailView(novel: novel)
                }
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .settings:
                        SettingsView()
                    case .data:
                        DataManagementView()
                    case .rankings:
                        RankingsView(showsPageHeader: false)
                    case .anime:
                        AnimeNovelsView(showsPageHeader: false)
                    case .glossary:
                        GlossaryView(novel: nil)
                    }
                }
                #if DEBUG
                .onAppear {
                    guard path.isEmpty else { return }
                    if ProcessInfo.processInfo.arguments.contains("-pushData") {
                        path.append(AppRoute.data)
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-pushRankings") {
                        path.append(AppRoute.rankings)
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-pushAnime") {
                        path.append(AppRoute.anime)
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-pushGlossary") {
                        path.append(AppRoute.glossary)
                        return
                    }
                    guard ProcessInfo.processInfo.arguments.contains("-pushDetail") else { return }
                    var novel = Novel.placeholder(code: "N7972MZ")
                    novel.title = "勇気を出せば？"
                    novel.author = "結城絡繰"
                    path.append(novel)
                }
                #endif
        }
        .background(Palette.paper)
    }
}

struct SectionContentView: View {
    let section: AppSection
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        Group {
            switch section {
            case .home:
                HomeView()
            case .recommendations:
                RecommendationsView()
            case .rankings:
                RankingsView()
            case .anime:
                AnimeNovelsView()
            case .search:
                SearchView()
            case .bookshelf:
                BookshelfView()
            case .library:
                LibraryManagementView()
            case .glossary:
                GlossaryScreen()
            case .settings:
                SettingsView()
            }
        }
    }
}

struct AppMasthead: View {
    let section: AppSection
    var onToggleSidebar: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenDiscover: ((AppSection) -> Void)?
    @Environment(AppEnvironment.self) private var app
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        HStack(spacing: 11) {
            SealMark(size: 25)
            HStack(spacing: 8) {
                Text("栞")
                    .font(.system(size: 17, weight: .semibold, design: .serif))
                    .foregroundStyle(Palette.ink)
                Rectangle()
                    .fill(Palette.lineStrong.opacity(0.55))
                    .frame(width: 0.6, height: 12)
                Text(section.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
            }
            Spacer(minLength: 12)
            if let onToggleSidebar, horizontalSizeClass != .compact {
                mastheadButton("sidebar.left", label: "显示或隐藏侧边栏", action: onToggleSidebar)
            }
            if let onOpenDiscover {
                Menu {
                    Button {
                        onOpenDiscover(.rankings)
                    } label: {
                        Label("排行榜", systemImage: AppSection.rankings.symbol)
                    }
                    Button {
                        onOpenDiscover(.anime)
                    } label: {
                        Label("动画化小说", systemImage: AppSection.anime.symbol)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "safari")
                            .font(.system(size: 13, weight: .medium))
                        Text("发现")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .iconMenuStyle()
                .help("发现")
                .accessibilityLabel("发现")
            }
            if section != .settings {
                mastheadButton("gearshape", label: "设置") {
                    onOpenSettings?()
                }
            }
        }
        .padding(.horizontal, horizontalSizeClass == .compact ? 16 : 22)
        .padding(.top, 7)
        .padding(.bottom, 9)
        .background(
            Palette.paper
                .opacity(0.97)
                .ignoresSafeArea(edges: .top)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Palette.lineStrong.opacity(0.38), Palette.line.opacity(0.06)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 0.6)
        }
    }

    private func mastheadButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct SidebarView: View {
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 10) {
                    SealMark(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("栞")
                            .font(.system(size: 28, weight: .semibold, design: .serif))
                            .foregroundStyle(Palette.ink)
                        Text("SHIORI")
                            .font(.system(size: 8.5, weight: .semibold))
                            .tracking(2.1)
                            .foregroundStyle(Palette.vermilion)
                    }
                }
                Text("小説家になろう · 静かな読書")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 14)

            List {
                Section {
                    ForEach([AppSection.home, .recommendations, .search, .bookshelf, .library]) { section in
                        sidebarButton(section)
                    }
                }
                Section("发现") {
                    sidebarButton(.rankings)
                    sidebarButton(.anime)
                }
                Section("工具") {
                    sidebarButton(.glossary)
                    sidebarButton(.settings)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            sidebarFooter
        }
        .background(Palette.paper)
    }

    private func sidebarButton(_ section: AppSection) -> some View {
        Button {
            app.selectedSection = section
        } label: {
            SidebarRow(section: section, isSelected: app.selectedSection == section)
        }
        .buttonStyle(PressableStyle(scale: 0.992, dim: 0.86))
        .listRowBackground(Color.clear)
    }

    private var sidebarFooter: some View {
        Button {
            app.selectedSection = .settings
        } label: {
            HStack(spacing: 8) {
                Image(systemName: app.modelStore.isInstalled ? "checkmark.seal" : "arrow.down.circle")
                    .font(.system(size: 12, weight: .medium))
                Text(app.modelStore.isInstalled ? "翻译模型已就绪" : "配置翻译模型")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
            }
            .foregroundStyle(app.modelStore.isInstalled ? Palette.moss : Palette.inkSecondary)
            .padding(.horizontal, 18)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99, dim: 0.85))
        .macHoverRow(cornerRadius: 0)
        .help("打开翻译模型设置")
        .overlay(alignment: .top) { Hairline() }
        .padding(.top, 6)
    }
}

private struct SidebarRow: View {
    let section: AppSection
    var isSelected = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: section.symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSelected ? Palette.vermilion : Palette.inkSecondary)
                .frame(width: 20, alignment: .leading)
            Text(section.label)
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium, design: .serif))
                .foregroundStyle(isSelected ? Palette.vermilion : Palette.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Palette.vermilionSoft.opacity(0.48) : Color.clear)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Palette.vermilion)
                .frame(width: 2, height: 15)
                .opacity(isSelected ? 1 : 0)
                .offset(x: 3)
        }
    }
}

struct ToastView: View {
    let message: ToastMessage

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: message.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.vermilion)
            Text(message.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(Capsule().stroke(Palette.line.opacity(0.7), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.13), radius: 14, y: 6)
        )
        .accessibilityAddTraits(.isStaticText)
    }
}
