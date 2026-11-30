import SwiftUI

/// How the app is currently navigating. The shell owns which top-level
/// container is in use; pages only read this value through `PageChrome`.
enum ShellKind: Hashable {
    /// iPhone, plus iPad in a compact width. Navigation lives in the tab bar.
    case tabs
    /// iPad regular and macOS. Navigation lives in the sidebar, either
    /// persistent or as an overlay drawer when the window is too narrow.
    case split
}

/// Shared page frame for top-level feeds. Forms may declare narrower widths,
/// but they should not invent their own gutters.
enum PageLayout {
    static let contentMaxWidth: CGFloat = 1120
    static let formMaxWidth: CGFloat = 680
    static let gutter: CGFloat = 24
}

/// Layout decisions that depend on the shell rather than the operating system.
/// Pages read this from the environment instead of branching on `#if os(...)`.
struct PageChrome: Equatable {
    var shell: ShellKind = .tabs
    var hasPersistentSidebar = false
    /// Space to keep clear at the bottom of a page. The tab bar needs 104 pt;
    /// a sidebar window only needs the home-indicator margin; a sheet has no
    /// bar at all.
    var bottomInset: CGFloat = 104
    var showsScrollIndicators = false
    var pointerHover = false
    var showsSectionLabel = true

    static let tabs = PageChrome(
        shell: .tabs,
        bottomInset: 104,
        showsScrollIndicators: false,
        pointerHover: false,
        showsSectionLabel: true
    )

    static func split(hasPersistentSidebar: Bool) -> PageChrome {
        PageChrome(
            shell: .split,
            hasPersistentSidebar: hasPersistentSidebar,
            bottomInset: 64,
            showsScrollIndicators: true,
            pointerHover: true,
            // Keep the section label at the root: hiding it leaves a mostly
            // empty 44pt bar on wide Macs and iPad. Pushed pages override it
            // with their own masthead title.
            showsSectionLabel: true
        )
    }

    /// Compact tool pages presented as a sheet have no tab bar and no sidebar.
    static let sheet = PageChrome(
        shell: .tabs,
        bottomInset: 24,
        showsScrollIndicators: true,
        pointerHover: true,
        showsSectionLabel: false
    )
}

private struct PageChromeKey: EnvironmentKey {
    static let defaultValue = PageChrome()
}

extension EnvironmentValues {
    var pageChrome: PageChrome {
        get { self[PageChromeKey.self] }
        set { self[PageChromeKey.self] = newValue }
    }
}

extension View {
    func pageChrome(_ chrome: PageChrome) -> some View {
        environment(\.pageChrome, chrome)
    }
}
