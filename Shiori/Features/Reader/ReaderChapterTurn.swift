import SwiftUI

/// The direction of a chapter-to-chapter page turn.
enum ChapterTurnDirection: Equatable {
    case next
    case previous
}

/// A chapter page turn that is currently covering the reader while the
/// neighbouring chapter loads.
struct ChapterTurn: Equatable {
    var direction: ChapterTurnDirection
    var targetChapter: Int
    var startedAt: Date
}

/// A sheet of paper that slides over the reader between chapters. It hides the
/// loading swap and gives the reader the same horizontal page-turn language as
/// the rest of the pager — no floating text capsule required.
struct ChapterTurnCurtain: View {
    let theme: ReaderTheme
    let targetChapter: Int

    var body: some View {
        ZStack {
            ReaderPagePaper(theme: theme)

            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(theme.accent)
                Text("第 \(targetChapter) 话")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.secondaryText.opacity(0.8))
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.accent.opacity(0.22))
                .frame(height: 1)
                .padding(.top, 74)
        }
        .shadow(
            color: .black.opacity(theme.isDark ? 0.5 : 0.16),
            radius: 26,
            x: 0,
            y: 0
        )
    }
}
