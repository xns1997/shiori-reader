import SwiftUI

/// Trailing marks shared by every chapter list: a chapter already saved for
/// offline reading (moss) and a chapter that already has a translation for the
/// language the list is showing (gold). Both the work page and the reader's TOC
/// drawer render these from `ChapterStatusStore`, so they always agree.
struct ChapterStatusBadges: View {
    var isTranslated: Bool
    var isCached: Bool
    var size: CGFloat = 11

    var body: some View {
        if isTranslated || isCached {
            HStack(spacing: 5) {
                if isTranslated {
                    Image(systemName: "character.bubble.fill")
                        .font(.system(size: size))
                        .foregroundStyle(Palette.gold)
                        .accessibilityLabel("已翻译")
                        .help("已翻译")
                }
                if isCached {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: size))
                        .foregroundStyle(Palette.moss.opacity(0.85))
                        .accessibilityLabel("已缓存")
                        .help("已缓存")
                }
            }
        }
    }
}
