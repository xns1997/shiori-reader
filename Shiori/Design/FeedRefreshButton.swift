import SwiftUI

/// Small refresh affordance for the macOS masthead. Touch platforms keep
/// pull-to-refresh, so this button is only contributed on macOS.
struct FeedRefreshButton: View {
    let isLoading: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isLoading ? Palette.inkTertiary : Palette.inkSecondary)
                .frame(width: 32, height: 32)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .disabled(isLoading)
        .help("刷新")
        .accessibilityLabel("刷新")
    }
}
