import Observation
import QuartzCore
import SwiftUI

/// Which chapter a horizontal pull at the edge of a chapter is heading toward.
enum ChapterEdgeDirection: Equatable {
    case previous
    case next
}

/// How far a chapter-edge pull has travelled.
enum ChapterEdgeStage: Equatable {
    /// Not far enough to commit; releasing springs back.
    case resting
    /// Releasing lands on the adjacent edge page of the neighbouring chapter.
    case pageEdge
    /// Releasing opens the previous chapter at its first page. Reached only by
    /// pulling farther than `pageEdge`, so a short pull stays continuous.
    case chapterStart
}

/// The action a completed pull asks the reader to perform.
enum ChapterEdgeIntent: Equatable {
    case previousChapterLastPage
    case previousChapterStart
    case nextChapter
}

/// A chapter shown by the pull indicator.
struct ChapterEdgeTarget: Equatable {
    var index: Int
    var title: String?
}

/// The pager geometry the pull model needs, kept small so SwiftUI only
/// invalidates the overlay when the scroll position actually moves.
///
/// Overscroll is read from `visibleRect` instead of raw offsets: `visibleRect`
/// is expressed in content coordinates, so the resting position is exactly 0
/// even when the pager carries horizontal safe-area insets.
struct ChapterEdgeScrollMetrics: Equatable {
    var leadingOverscroll: CGFloat
    var trailingOverscroll: CGFloat
    var containerWidth: CGFloat
}

/// Tracks the rubber-band overscroll of a horizontal reader pager and turns a
/// release into a chapter change.
///
/// The model deliberately mirrors what the finger is doing: the native scroll
/// view owns the one-to-one drag and the spring back, while this model only
/// observes the overscroll. That keeps text selection, nested vertical
/// scrolling and trackpad momentum intact — a hand-rolled drag gesture would
/// fight all three — and still lets the reader distinguish a short pull
/// (continue reading at the previous chapter's last page) from a long one
/// (open the previous chapter from its first page).
@MainActor
@Observable
final class ChapterEdgePullModel {
    private(set) var direction: ChapterEdgeDirection?
    private(set) var overscroll: CGFloat = 0
    /// 0…1 toward the first commit threshold.
    private(set) var progress: CGFloat = 0
    /// 0…1 from the first threshold to the chapter-start threshold.
    private(set) var extendedProgress: CGFloat = 0
    private(set) var stage: ChapterEdgeStage = .resting
    private(set) var isAvailable = true

    /// Monotonic counters used as `sensoryFeedback` triggers so a tick only
    /// fires when a threshold is actually reached, not on every geometry frame.
    private(set) var armTick = 0
    private(set) var startTick = 0
    private(set) var commitTick = 0
    private(set) var boundaryTick = 0

    private var phase: ScrollPhase = .idle
    private var armDistance: CGFloat = 44
    private var startDistance: CGFloat = 96
    private var lastOffset: CGFloat?
    private var lastSampleTime: TimeInterval?
    private var outwardVelocity: CGFloat = 0
    private var didCommit = false
    /// Blocks a second commit from the same physical gesture when the chapter
    /// load resets the pager while the scroll event stream is still draining.
    private var cooldownUntil: TimeInterval = 0
    /// The commit the current pull has already earned. SwiftUI can deliver the
    /// scroll-phase end after the rubber band has sprung back, so the peak
    /// intent must be captured while the finger is still down.
    private var armedIntent: ChapterEdgeIntent?

    private var isInteracting: Bool {
        phase == .interacting || phase == .tracking
    }

    /// Feeds one scroll-geometry update. Safe to call every frame: the model
    /// only mutates observable state when the pull actually changes.
    ///
    /// Returns an intent when the rubber band starts springing back while the
    /// peak is armed. That is the release path SwiftUI sometimes reports only
    /// after the bounce has already finished; without it the chapter change
    /// would be lost.
    @discardableResult
    func update(metrics: ChapterEdgeScrollMetrics,
                canGoPrevious: Bool,
                canGoNext: Bool) -> ChapterEdgeIntent? {
        // The rubber band of a native scroll view is proportionally slower on
        // a wide canvas, so scale the two thresholds with the pager width but
        // cap them: an iPad/Mac pull should feel the same as an iPhone pull.
        let reference = min(max(metrics.containerWidth, 240), 900)
        armDistance = min(96, max(38, reference * 0.105))
        startDistance = armDistance * 2.1

        let leading = max(0, metrics.leadingOverscroll)
        let trailing = max(0, metrics.trailingOverscroll)

        let newDirection: ChapterEdgeDirection?
        let amount: CGFloat
        if leading >= trailing, leading > 0.5 {
            newDirection = .previous
            amount = leading
        } else if trailing > 0.5 {
            newDirection = .next
            amount = trailing
        } else {
            newDirection = nil
            amount = 0
        }

        let previousStage = stage
        direction = newDirection
        overscroll = amount
        progress = newDirection == nil ? 0 : min(1, amount / armDistance)
        extendedProgress = newDirection == nil
            ? 0
            : min(1, max(0, (amount - armDistance) / max(1, startDistance - armDistance)))
        isAvailable = {
            switch newDirection {
            case .previous: canGoPrevious
            case .next: canGoNext
            case nil: true
            }
        }()

        guard let newDirection else {
            stage = .resting
            armedIntent = nil
            resetVelocity()
            if !isInteracting { didCommit = false }
            return nil
        }

        let newStage: ChapterEdgeStage
        if newDirection == .previous, amount >= startDistance {
            newStage = .chapterStart
        } else if amount >= armDistance {
            newStage = .pageEdge
        } else {
            newStage = .resting
        }
        stage = newStage

        if isInteracting, newStage != previousStage, newStage != .resting {
            if newStage == .pageEdge {
                armTick += 1
                if !isAvailable { boundaryTick += 1 }
            } else if newStage == .chapterStart, isAvailable {
                startTick += 1
            }
        }

        if isInteracting {
            sample(offset: amount)
            if !didCommit, isAvailable, let intent = intent(for: newDirection, stage: newStage) {
                armedIntent = intent
            }
            // The scroll view has started to spring back. A fast retreat is the
            // release, not an intentional reverse: commit the peak now while
            // the intent is still fresh. A slow reverse that falls back below
            // the threshold disarms instead.
            if !didCommit,
               CACurrentMediaTime() >= cooldownUntil,
               let intent = armedIntent,
               outwardVelocity < -450 {
                didCommit = true
                cooldownUntil = CACurrentMediaTime() + 0.7
                commitTick += 1
                armedIntent = nil
                return intent
            }
            if newStage == .resting, outwardVelocity > -450 {
                armedIntent = nil
            }
        } else {
            resetVelocity()
        }

        if amount < 1, !isInteracting {
            didCommit = false
            armedIntent = nil
        }
        return nil
    }

    private func intent(for direction: ChapterEdgeDirection,
                        stage: ChapterEdgeStage) -> ChapterEdgeIntent? {
        switch direction {
        case .previous:
            switch stage {
            case .resting: return nil
            case .pageEdge: return .previousChapterLastPage
            case .chapterStart: return .previousChapterStart
            }
        case .next:
            return stage == .resting ? nil : .nextChapter
        }
    }

    /// Consumes a scroll-phase transition and returns the chapter change to
    /// perform when the finger lifts past a threshold. The native pager springs
    /// back on its own; the model never animates the scroll offset.
    func phaseChanged(from oldPhase: ScrollPhase,
                      to newPhase: ScrollPhase) -> ChapterEdgeIntent? {
        phase = newPhase
        let wasInteracting = oldPhase == .interacting || oldPhase == .tracking
        let ended = wasInteracting && !isInteracting
        guard ended else {
            if isInteracting { resetVelocity() }
            return nil
        }

        let flickVelocity = outwardVelocity
        resetVelocity()

        guard let direction, !didCommit, CACurrentMediaTime() >= cooldownUntil else { return nil }
        // A quick flick counts as a short pull, but never as the long pull
        // that jumps to the beginning of the chapter.
        let isFlick = flickVelocity > 780
        let reachedPageEdge = overscroll >= armDistance
            || (isFlick && overscroll >= armDistance * 0.66)
        let resolved = armedIntent ?? (reachedPageEdge ? intent(for: direction, stage: stage) : nil)
        guard let resolved, isAvailable else { return nil }

        didCommit = true
        cooldownUntil = CACurrentMediaTime() + 0.7
        commitTick += 1
        armedIntent = nil
        return resolved
    }

    /// Called when the underlying chapter or pagination changes.
    func reset() {
        direction = nil
        overscroll = 0
        progress = 0
        extendedProgress = 0
        stage = .resting
        isAvailable = true
        if didCommit { cooldownUntil = CACurrentMediaTime() + 0.7 }
        didCommit = false
        armedIntent = nil
        outwardVelocity = 0
        lastOffset = nil
        lastSampleTime = nil
        phase = .idle
    }

    private func sample(offset: CGFloat) {
        let now = CACurrentMediaTime()
        if let lastOffset, let lastSampleTime {
            let delta = now - lastSampleTime
            if delta > 0.0005, delta < 0.25 {
                // `offset` is the positive overscroll on whichever edge is
                // active, so growth always means the pull is heading outward.
                let movement = offset - lastOffset
                outwardVelocity = outwardVelocity * 0.55 + (movement / delta) * 0.45
            }
        }
        lastOffset = offset
        lastSampleTime = now
    }

    private func resetVelocity() {
        outwardVelocity = 0
        lastOffset = nil
        lastSampleTime = nil
    }
}

/// Attaches chapter-edge tracking to a horizontal pager. Kept separate from the
/// two pagers so the 原文 / 译文 / 对照 views all get identical physics.
struct ChapterEdgePullBridge: ViewModifier {
    let model: ChapterEdgePullModel
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onPreviousLastPage: () -> Void
    let onPreviousStart: () -> Void
    let onNext: () -> Void

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ChapterEdgeScrollMetrics.self) { geometry in
                ChapterEdgeScrollMetrics(
                    leadingOverscroll: max(0, -geometry.visibleRect.minX),
                    trailingOverscroll: max(0, geometry.visibleRect.maxX - geometry.contentSize.width),
                    containerWidth: geometry.containerSize.width
                )
            } action: { _, metrics in
                if let intent = model.update(
                    metrics: metrics,
                    canGoPrevious: canGoPrevious,
                    canGoNext: canGoNext
                ) {
                    perform(intent)
                }
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                if let intent = model.phaseChanged(from: oldPhase, to: newPhase) {
                    perform(intent)
                }
            }
    }

    private func perform(_ intent: ChapterEdgeIntent) {
        switch intent {
        case .previousChapterLastPage:
            onPreviousLastPage()
        case .previousChapterStart:
            onPreviousStart()
        case .nextChapter:
            onNext()
        }
    }
}

/// The floating chapter hint that follows a pull. It is intentionally read-only
/// and non-hit-testable: the gesture belongs to the scroll view underneath.
struct ChapterEdgePullOverlay: View {
    let model: ChapterEdgePullModel
    let theme: ReaderTheme
    let previousChapter: ChapterEdgeTarget?
    let nextChapter: ChapterEdgeTarget?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let direction = model.direction, model.progress > 0.004 {
                edgeGlow(direction)
                indicator(direction)
                    .frame(
                        maxWidth: .infinity,
                        alignment: direction == .previous ? .leading : .trailing
                    )
                    .opacity(visibility)
                    .offset(x: reduceMotion
                        ? 0
                        : (1 - visibility) * (direction == .previous ? -56 : 56))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .sensoryFeedback(.impact(weight: .light), trigger: model.armTick)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.startTick)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.9), trigger: model.commitTick)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.7), trigger: model.boundaryTick)
    }

    private var visibility: CGFloat {
        let raw = min(1, max(0, model.progress / 0.55))
        return raw * raw * (3 - 2 * raw)
    }

    @ViewBuilder
    private func edgeGlow(_ direction: ChapterEdgeDirection) -> some View {
        LinearGradient(
            colors: direction == .previous
                ? [theme.text.opacity(0.06 * model.progress + 0.05 * model.extendedProgress), .clear]
                : [.clear, theme.text.opacity(0.06 * model.progress + 0.05 * model.extendedProgress)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 170)
        .frame(maxWidth: .infinity, alignment: direction == .previous ? .leading : .trailing)
    }

    private func indicator(_ direction: ChapterEdgeDirection) -> some View {
        let isPrevious = direction == .previous
        let target = isPrevious ? previousChapter : nextChapter
        let available = model.isAvailable
        return HStack(spacing: 10) {
            if isPrevious {
                badge(isPrevious: true, available: available)
            }
            textStack(isPrevious: isPrevious, available: available, target: target)
            if !isPrevious {
                badge(isPrevious: false, available: available)
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, isPrevious ? 9 : 15)
        .padding(.trailing, isPrevious ? 15 : 9)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(theme.isDark ? Color.black.opacity(0.26) : Color.white.opacity(0.26))
                )
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    available && model.stage != .resting
                        ? theme.accent.opacity(0.40)
                        : theme.secondaryText.opacity(0.14),
                    lineWidth: 0.8
                )
        }
        .shadow(
            color: .black.opacity(theme.isDark ? 0.42 : 0.12),
            radius: 20,
            x: 0,
            y: 8
        )
        .padding(.horizontal, 18)
    }

    private func textStack(isPrevious: Bool,
                           available: Bool,
                           target: ChapterEdgeTarget?) -> some View {
        VStack(alignment: isPrevious ? .leading : .trailing, spacing: 2) {
            Text(primaryLabel(isPrevious: isPrevious, available: available))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.text.opacity(available ? 1 : 0.62))
                .lineLimit(1)

            Text(secondaryLabel(isPrevious: isPrevious, available: available, target: target))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.secondaryText.opacity(available ? 1 : 0.7))
                .lineLimit(1)

            if let hint = hintLabel(isPrevious: isPrevious, available: available) {
                Text(hint)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.accent.opacity(available ? 0.88 : 0.55))
                    .lineLimit(1)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: 188, alignment: isPrevious ? .leading : .trailing)
        .contentTransition(.opacity)
        .animation(reduceMotion ? .easeOut(duration: 0.1) : .easeOut(duration: 0.16), value: model.stage)
    }

    private func primaryLabel(isPrevious: Bool, available: Bool) -> String {
        guard available else { return isPrevious ? "已是第一话" : "已是最后一话" }
        if isPrevious {
            switch model.stage {
            case .chapterStart: return "松手回到上一话开头"
            case .pageEdge: return "松手回到上一话末页"
            case .resting: return "上一话"
            }
        }
        return model.stage == .resting ? "下一话" : "松手进入下一话"
    }

    private func secondaryLabel(isPrevious: Bool,
                                available: Bool,
                                target: ChapterEdgeTarget?) -> String {
        guard available else {
            return isPrevious ? "这里没有更多章节" : "全书已经读完"
        }
        if let target {
            let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let compact = title.replacingOccurrences(of: " ", with: "")
            if compact.isEmpty
                || compact == "第\(target.index)话"
                || compact == "第\(target.index)話" {
                return "第 \(target.index) 话"
            }
            return "第 \(target.index) 话 · \(title)"
        }
        return isPrevious ? "回到上一话" : "继续阅读"
    }

    private func hintLabel(isPrevious: Bool, available: Bool) -> String? {
        guard isPrevious else { return nil }
        guard available else { return "松手回弹" }
        switch model.stage {
        case .chapterStart:
            return "上一话开头"
        case .pageEdge, .resting:
            return "再拖远 · 回到上一话开头"
        }
    }

    private func badge(isPrevious: Bool, available: Bool) -> some View {
        let symbol: String = {
            guard available else { return isPrevious ? "chevron.left" : "chevron.right" }
            if isPrevious, model.stage == .chapterStart { return "chevron.left.2" }
            return isPrevious ? "chevron.left" : "chevron.right"
        }()
        let ringProgress: CGFloat = {
            guard available else { return min(model.progress, 0.28) }
            return model.stage == .chapterStart ? 1 : model.progress
        }()
        let nudge: CGFloat = {
            guard available else { return 0 }
            let base: CGFloat = model.stage == .resting ? 0 : 1.5
            let extra: CGFloat = model.stage == .chapterStart ? 1.5 : 0
            return (base + extra) * (isPrevious ? -1 : 1)
        }()

        return ZStack {
            Circle()
                .fill(theme.accent.opacity(available
                    ? (model.stage == .resting ? 0.08 : 0.15)
                    : 0.05))

            Circle()
                .trim(from: 0, to: min(1, max(0, ringProgress)))
                .stroke(
                    theme.accent.opacity(available ? 0.9 : 0.25),
                    style: StrokeStyle(lineWidth: 1.7, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .padding(1.5)

            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.accent.opacity(available ? 1 : 0.4))
                .offset(x: nudge)
        }
        .frame(width: 38, height: 38)
        .scaleEffect(available && model.stage == .chapterStart ? 1.04 : 1)
        .animation(
            reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.28, dampingFraction: 0.7),
            value: model.stage
        )
    }
}
