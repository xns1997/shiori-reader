import SwiftUI

/// Trailing marks shared by every chapter list: a chapter already saved for
/// offline reading (moss) and a chapter that already has a translation for the
/// language the list is showing (gold). The work page's inline TOC, the expanded
/// TOC page and the reader's drawer all render these from `ChapterStatusStore`,
/// so they always agree.
struct ChapterStatusBadges: View {
    var isTranslated: Bool
    var isCached: Bool
    var size: CGFloat = 11

    @ScaledMetric(relativeTo: .caption2) private var scaledSize: CGFloat = 11

    private var iconSize: CGFloat { max(size, min(scaledSize, 16)) }

    var body: some View {
        if isTranslated || isCached {
            HStack(spacing: 5) {
                if isTranslated {
                    Image(systemName: "character.bubble.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(Palette.gold)
                        .accessibilityLabel("已翻译")
                        .help("已翻译")
                }
                if isCached {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(Palette.moss.opacity(0.85))
                        .accessibilityLabel("已缓存")
                        .help("已缓存")
                }
            }
        }
    }
}
