import SwiftUI

@main
struct ShioriApp: App {
    @State private var app = AppEnvironment()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(nil)
                .onAppear { app.icons.start() }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active: app.icons.refresh()
                    case .background: app.icons.suspendScheduling()
                    default: break
                    }
                }
        }
        #if os(macOS)
        .defaultSize(width: 1240, height: 850)
        .windowToolbarStyle(.unified(showsTitle: false))
        #endif
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandMenu("前往") {
                Button("首页") { app.selectedSection = .home }
                    .keyboardShortcut("1", modifiers: .command)
                Button("推荐") { app.selectedSection = .recommendations }
                    .keyboardShortcut("2", modifiers: .command)
                Button("搜索") { app.selectedSection = .search }
                    .keyboardShortcut("3", modifiers: .command)
                Button("书架") { app.selectedSection = .bookshelf }
                    .keyboardShortcut("4", modifiers: .command)
                Button("书籍管理") { app.selectedSection = .library }
                    .keyboardShortcut("5", modifiers: .command)
                Divider()
                Button("排行榜") { app.selectedSection = .rankings }
                    .keyboardShortcut("6", modifiers: .command)
                Button("动画化小说") { app.selectedSection = .anime }
                    .keyboardShortcut("7", modifiers: .command)
                Divider()
                Button("全局术语表") { app.selectedSection = .glossary }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("设置") { app.selectedSection = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
