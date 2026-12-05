import SwiftUI

/// Destinations pushed inside a section's navigation stack.
enum AppRoute: Hashable, Identifiable {
    case settings
    case data
    case rankings
    case anime
    case glossary
    case appIcon
    case modelSettings
    case prefetchSettings
    case about

    var id: String { String(describing: self) }

    /// Compact layouts have no tab for these sections; the shell pushes them
    /// inside the active tab instead of leaving `selectedSection` pointing at a
    /// tab that does not exist.
    init?(section: AppSection) {
        switch section {
        case .settings: self = .settings
        case .rankings: self = .rankings
        case .anime: self = .anime
        case .glossary: self = .glossary
        default: return nil
        }
    }
}

/// Pushed pages report the title shown in the persistent masthead (macOS).
/// Returning nil keeps the section label.
private struct MastheadTitleKey: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        if let next = nextValue() { value = next }
    }
}

/// Pushed pages contribute trailing actions rendered inside the masthead (macOS).
fileprivate struct MastheadActions: Equatable {
    let id = UUID()
    let content: AnyView

    static func == (lhs: MastheadActions, rhs: MastheadActions) -> Bool {
        lhs.id == rhs.id
    }
}

private struct MastheadActionsKey: PreferenceKey {
    static let defaultValue: MastheadActions? = nil
    static func reduce(value: inout MastheadActions?, nextValue: () -> MastheadActions?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func mastheadTitle(_ title: String?) -> some View {
        preference(key: MastheadTitleKey.self, value: title)
    }

    func mastheadActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        preference(key: MastheadActionsKey.self, value: MastheadActions(content: AnyView(content())))
    }
}

struct RootView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Wide split shells keep a persistent sidebar; the user can collapse it.
    @State private var sidebarCollapsed = false
    /// Narrow split shells use an overlay drawer, which starts closed.
    @State private var drawerPresented = false
    @State private var drawerDragOffset: CGFloat = 0
    /// Sections stay alive after their first visit so their navigation paths,
    /// scroll positions and filters survive a sidebar switch.
    @State private var visitedSections: Set<AppSection> = [.home]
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
        #if os(macOS)
        // The app draws its own masthead; a native window toolbar would put a
        // second back button in the titlebar for pushed pages.
        .toolbar(.hidden, for: .windowToolbar)
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                app.icons.refresh()
            } else {
                app.library.saveNow()
                app.glossary.saveNow()
                app.icons.suspendScheduling()
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: app.selectedSection)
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
        .toastHost(bottomPadding: usesSplitLayout ? 24 : 74)
        .onChange(of: app.commandSection) { _, section in
            guard let section else { return }
            app.commandSection = nil
            app.open(section, in: usesSplitLayout ? .split : .tabs)
        }
        .onAppear {
            visitedSections.insert(app.selectedSection)
        }
        .onChange(of: app.selectedSection) { _, section in
            visitedSections.insert(section)
        }
        .alert(item: Binding(
            // Suppress the alert while the reader is up: the reader owns its own
            // failure surface, and presenting from a covered hierarchy fails
            // silently. Anything still pending shows as soon as it closes.
            get: { app.readerRequest == nil ? errorReporter.current : nil },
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
            app.icons.start()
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
            app.open(.rankings, in: usesSplitLayout ? .split : .tabs)
        case "anime":
            app.open(.anime, in: usesSplitLayout ? .split : .tabs)
        case "bookshelf":
            app.selectedSection = .bookshelf
        case "library":
            app.selectedSection = .library
        case "glossary", "bookGlossary":
            app.open(.glossary, in: usesSplitLayout ? .split : .tabs)
        case "settings", "settingsSection", "model", "data":
            app.open(.settings, in: usesSplitLayout ? .split : .tabs)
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
        .pageChrome(.tabs)
    }

    // MARK: iPad & Mac

    private var splitLayout: some View {
        @Bindable var app = app
        // Read the observed values in RootView's own body, not inside the
        // GeometryReader's lazily evaluated content. Otherwise the sidebar can
        // update its highlight while the content never re-evaluates.
        let selectedSection = app.selectedSection
        let visited = visitedSections
        return GeometryReader { proxy in
            let sidebarFits = proxy.size.width >= 980
            let showsSidebar = sidebarFits && !sidebarCollapsed
            let showsDrawer = !sidebarFits && drawerPresented
            let chrome = PageChrome.split(hasPersistentSidebar: showsSidebar)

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

                ZStack(alignment: .topLeading) {
                    ForEach(AppSection.allCases.filter { visited.contains($0) }) { section in
                        let isActive = selectedSection == section
                        SectionNavigation(
                            section: section,
                            showsBrand: !showsSidebar,
                            onToggleSidebar: {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) {
                                    if sidebarFits {
                                        sidebarCollapsed.toggle()
                                    } else {
                                        drawerPresented.toggle()
                                    }
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(isActive ? 1 : 0)
                        .allowsHitTesting(isActive)
                        .disabled(!isActive)
                        .accessibilityHidden(!isActive)
                        .zIndex(isActive ? 1 : 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .pageChrome(chrome)
            }
            .background(Palette.paper)
            .overlay(alignment: .leading) {
                if showsDrawer {
                    Color.black.opacity(0.16)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) {
                                drawerPresented = false
                            }
                        }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .leading) {
                if showsDrawer {
                    SidebarView()
                        .frame(width: 268)
                        .background(Palette.paper)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(Palette.line.opacity(0.7))
                                .frame(width: 0.6)
                        }
                        .shadow(color: .black.opacity(0.14), radius: 20, x: 8)
                        .offset(x: min(0, drawerDragOffset))
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onChanged { value in
                                    guard value.translation.width < 0 else { return }
                                    drawerDragOffset = value.translation.width
                                }
                                .onEnded { value in
                                    if value.translation.width < -80
                                        || value.predictedEndTranslation.width < -160 {
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)) {
                                            drawerPresented = false
                                        }
                                    }
                                    drawerDragOffset = 0
                                }
                        )
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showsSidebar)
            .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9), value: showsDrawer)
            .onChange(of: app.selectedSection) {
                if !sidebarFits, drawerPresented {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) {
                        drawerPresented = false
                    }
                }
            }
            .onChange(of: sidebarFits) { _, fits in
                if fits {
                    // Crossing into a wide window turns the drawer into a
                    // persistent sidebar; do not let it reappear on the next
                    // resize back to narrow.
                    drawerPresented = false
                } else if drawerPresented {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) {
                        drawerPresented = false
                    }
                }
            }
        }
    }
}

private struct SectionNavigation: View {
    let section: AppSection
    var showsBrand = true
    var onToggleSidebar: (() -> Void)?
    @Environment(AppEnvironment.self) private var app
    @Environment(\.pageChrome) private var chrome
    @State private var path = NavigationPath()
    @State private var pageTitle: String?
    @State private var pageActions: MastheadActions?

    private var masthead: some View {
        AppMasthead(
            section: section,
            showsBrand: showsBrand,
            canPop: !path.isEmpty,
            onBack: {
                guard !path.isEmpty else { return }
                path.removeLast()
            },
            onToggleSidebar: onToggleSidebar,
            onOpenSettings: { app.open(.settings, in: chrome.shell) },
            onOpenDiscover: { destination in
                app.open(destination, in: chrome.shell)
            },
            pageTitle: pageTitle,
            pageActions: pageActions
        )
    }

    /// A command-menu shortcut can ask for a tool page while a tab is active.
    /// Only the selected section may consume the request, otherwise every
    /// kept-alive section would push the same route.
    private func consumePendingRoute() {
        guard section == app.selectedSection,
              let pending = app.pendingRoute else { return }
        app.pendingRoute = nil
        path.append(pending.route)
    }

    var body: some View {
        NavigationStack(path: $path) {
            SectionContentView(section: section)
                #if !os(macOS)
                .safeAreaInset(edge: .top, spacing: 0) { masthead }
                #endif
                .hidesNavigationChrome()
                .navigationDestination(for: Novel.self) { novel in
                    NovelDetailView(novel: novel)
                }
                .navigationDestination(for: AppRoute.self) { route in
                    appRouteView(route)
                }
                #if DEBUG
                .onAppear {
                    guard section == .home, path.isEmpty else { return }
                    if ProcessInfo.processInfo.arguments.contains("-pushAppIcon") {
                        path.append(AppRoute.appIcon)
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-pushModelSettings") {
                        path.append(AppRoute.settings)
                        path.append(AppRoute.modelSettings)
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-pushSettings") {
                        path.append(AppRoute.settings)
                        return
                    }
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
        #if os(macOS)
        // Attached to the stack (not the root page) so the bar — including the
        // back button — stays in place across pushed pages.
        .safeAreaInset(edge: .top, spacing: 0) { masthead }
        #endif
        .onPreferenceChange(MastheadTitleKey.self) { pageTitle = $0 }
        .onPreferenceChange(MastheadActionsKey.self) { pageActions = $0 }
        .onChange(of: app.pendingRoute) { _, _ in
            consumePendingRoute()
        }
        .onAppear {
            consumePendingRoute()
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

fileprivate struct AppMasthead: View {
    let section: AppSection
    var showsBrand = true
    var canPop = false
    var onBack: (() -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenDiscover: ((AppSection) -> Void)?
    var pageTitle: String?
    var pageActions: MastheadActions?
    @Environment(AppEnvironment.self) private var app
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.pageChrome) private var chrome

    @ScaledMetric(relativeTo: .headline) private var brandSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var sectionSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var pageTitleSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var menuTextSize: CGFloat = 11.5

    var body: some View {
        HStack(spacing: 11) {
            if canPop, let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: min(iconSize, 17), weight: .semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 32, height: 32)
                        // Visual size stays 32 pt; the hit area meets the 44 pt
                        // minimum for motor-impaired users.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                .help("返回")
                .accessibilityLabel("返回")
            }
            if showsBrand {
                SealMark(size: 25)
                HStack(spacing: 8) {
                    Text("栞")
                        .font(.system(size: min(brandSize, 24), weight: .semibold, design: .serif))
                        .foregroundStyle(Palette.ink)
                    Rectangle()
                        .fill(Palette.lineStrong.opacity(0.55))
                        .frame(width: 0.6, height: 12)
                }
            }
            if let pageTitle {
                Text(pageTitle)
                    .font(.system(size: min(pageTitleSize, 18), weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if chrome.showsSectionLabel {
                Text(section.label)
                    .font(.system(size: min(sectionSize, 16), weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 12)
            if let pageActions {
                pageActions.content
            }
            if let onToggleSidebar, horizontalSizeClass != .compact {
                mastheadButton("sidebar.left", label: "显示或隐藏侧边栏", action: onToggleSidebar)
            }
            if let onOpenDiscover, !chrome.hasPersistentSidebar {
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
                    Divider()
                    Button {
                        onOpenDiscover(.glossary)
                    } label: {
                        Label("术语表", systemImage: AppSection.glossary.symbol)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "safari")
                            .font(.system(size: min(iconSize, 17), weight: .medium))
                        Text("发现")
                            .font(.system(size: min(menuTextSize, 16), weight: .medium))
                    }
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .iconMenuStyle()
                .help("发现")
                .accessibilityLabel("发现")
            }
            if section != .settings, pageTitle != "设置", !chrome.hasPersistentSidebar {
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
                .font(.system(size: min(iconSize, 17), weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: 32, height: 32)
                // Keep the glyph at 32 pt but give it the 44 pt minimum hit area.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The iOS sidebar normally inherits `List(.sidebar)` row insets, which makes
/// the selection capsule look narrow on a wide iPad. The macOS sidebar already
/// stretches to the edge, so normalize only on iOS.
private struct SidebarRowChrome: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        #else
        content
        #endif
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
            #if os(iOS)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            #endif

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
        .modifier(SidebarRowChrome())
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
        #if os(iOS)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Palette.vermilionSoft.opacity(0.48) : Color.clear)
                .padding(.horizontal, 10)
            label
                .padding(.horizontal, 40)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Palette.vermilion)
                    .frame(width: 2, height: 15)
                    .padding(.leading, 13)
            }
        }
        .contentShape(Rectangle())
        #else
        label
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
        #endif
    }

    private var label: some View {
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

/// Renders the shared toast queue. It has to be applied both at the app root and
/// inside the reader: a toast raised while a `fullScreenCover`/`sheet` is up would
/// otherwise be drawn underneath the presentation and never seen, which made
/// "install a translation model first" look like a dead button.
struct ToastHostModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var bottomPadding: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = app.toast {
                    ToastView(message: toast)
                        .padding(.bottom, bottomPadding)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: toast.id) {
                            AccessibilityNotification.Announcement(toast.text).post()
                            try? await Task.sleep(for: .seconds(2.6))
                            guard app.toast?.id == toast.id else { return }
                            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.9)) {
                                app.toast = nil
                            }
                        }
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9), value: app.toast?.id)
    }
}

extension View {
    func toastHost(bottomPadding: CGFloat) -> some View {
        modifier(ToastHostModifier(bottomPadding: bottomPadding))
    }
}

/// Shared destination builder for `AppRoute`, used by the per-section navigation
/// stack and by the compact-layout sheet.
@ViewBuilder
private func appRouteView(_ route: AppRoute) -> some View {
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
    case .appIcon:
        AppIconSettingsView()
    case .modelSettings:
        ModelSettingsView()
    case .prefetchSettings:
        PrefetchSettingsView()
    case .about:
        AboutView()
    }
}
