import SwiftUI

/// Which title leads a chapter row. The work page and the full TOC always lead
/// with the translation; the reader's drawer leads with the source while the
/// reader is in original mode, because that is the text on screen.
enum ChapterTitleOrder {
    case translatedFirst
    case sourceFirst
}

/// One chapter row, shared by the work page's inline TOC, the full TOC page and
/// the reader's TOC drawer. Keeping a single row means the index column, title
/// typography, cache/translation marks, selection circle and「读到这里」capsule
/// line up in all three places.
struct ChapterListRow: View {
    let chapter: TOCChapter
    var translatedTitle: String? = nil
    var titleOrder: ChapterTitleOrder = .translatedFirst
    var isCurrent = false
    var isCached = false
    var isTranslated = false
    var isSelecting = false
    var isSelected = false
    /// The inline list lives inside the page's own gutter, so it uses a smaller
    /// inset than the full-page lists.
    var horizontalPadding: CGFloat = 16
    /// When set, the row reads the shared status store in its own body instead
    /// of receiving a snapshot. The parent's `ForEach` can be lazily evaluated,
    /// so a value passed from the parent would not update when a translation
    /// finishes while the list is on screen.
    var liveBookCode: String? = nil
    var liveLanguage: TranslationLanguage? = nil

    @Environment(AppEnvironment.self) private var app

    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .caption2) private var secondarySize: CGFloat = 10.5
    @ScaledMetric(relativeTo: .caption2) private var indexSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var capsuleSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var selectionIconSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption2) private var indexWidth: CGFloat = 33
    @ScaledMetric(relativeTo: .caption2) private var selectionWidth: CGFloat = 18

    private var resolvedTranslatedTitle: String? {
        if let liveBookCode, let liveLanguage {
            return app.chapterStatus.translatedTitle(
                chapter.index,
                book: liveBookCode,
                language: liveLanguage
            )
        }
        return translatedTitle
    }

    private var resolvedIsCached: Bool {
        if let liveBookCode {
            return app.chapterStatus.isCached(chapter.index, book: liveBookCode)
        }
        return isCached
    }

    private var resolvedIsTranslated: Bool {
        if let liveBookCode, let liveLanguage {
            return app.chapterStatus.isTranslated(
                chapter.index,
                book: liveBookCode,
                language: liveLanguage
            )
        }
        return isTranslated
    }

    private var trimmedTranslatedTitle: String? {
        let title = resolvedTranslatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty || title == chapter.title ? nil : title
    }

    private var primaryTitle: String {
        guard let translated = trimmedTranslatedTitle else { return chapter.title }
        return titleOrder == .translatedFirst ? translated : chapter.title
    }

    private var secondaryTitle: String? {
        guard let translated = trimmedTranslatedTitle else { return nil }
        return titleOrder == .translatedFirst ? chapter.title : translated
    }

    var body: some View {
        HStack(spacing: 10) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: min(selectionIconSize, 20)))
                    .foregroundStyle(isSelected ? Palette.vermilion : Palette.inkTertiary)
                    .frame(width: min(selectionWidth, 26))
                    .accessibilityHidden(true)
            }

            Text(String(format: "%03d", chapter.index))
                .font(.system(size: min(indexSize, 17), weight: .medium, design: .monospaced))
                .foregroundStyle(isCurrent ? Palette.vermilion : Palette.inkTertiary)
                .frame(width: min(indexWidth, 48), alignment: .trailing)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryTitle)
                    .font(.system(size: min(titleSize, 24)))
                    .foregroundStyle(isCurrent ? Palette.vermilion : Palette.ink)
                    .lineLimit(2)
                if let secondaryTitle {
                    Text(secondaryTitle)
                        .font(.system(size: min(secondarySize, 17)))
                        .foregroundStyle(Palette.inkTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ChapterStatusBadges(isTranslated: resolvedIsTranslated, isCached: resolvedIsCached)

            if isCurrent {
                Text("读到这里")
                    .font(.system(size: min(capsuleSize, 14), weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Palette.vermilionSoft))
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Group header shared by the three chapter lists. `isExpanded` is non-nil only
/// where the group can be collapsed (the inline list on the work page); the
/// pinned headers of the full TOC page and the reader drawer leave it nil.
struct ChapterListGroupHeader: View {
    let title: String
    let count: Int
    var isExpanded: Bool? = nil
    var horizontalPadding: CGFloat = 16
    var verticalPadding: CGFloat = 9

    @ScaledMetric(relativeTo: .caption) private var titleSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption2) private var countSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var chevronSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: min(titleSize, 15), weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
            Text("\(count)")
                .font(.system(size: min(countSize, 14), weight: .medium, design: .rounded))
                .foregroundStyle(Palette.inkTertiary)
            Spacer(minLength: 0)
            if let isExpanded {
                Image(systemName: "chevron.down")
                    .font(.system(size: min(chevronSize, 15), weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .contentShape(Rectangle())
    }
}

/// Selection chips and the two batch actions. Used by the work page's TOC, the
/// full TOC page and the reader's drawer so the same gestures are available
/// wherever the user sees a chapter list.
struct ChapterSelectionBar: View {
    let selection: ChapterSelection
    let order: [Int]
    let isRunning: Bool
    let onExtend: (Int) -> Void
    let onSelectAll: () -> Void
    let onClear: () -> Void
    let onCache: () -> Void
    let onTranslate: () -> Void

    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = 11.5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(selection.isEmpty ? "点章节开始选择" : "已选 \(selection.count) 话")
                    .font(.system(size: min(labelSize, 15), weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("清除", action: onClear)
                    .buttonStyle(SelectionChipStyle())
                    .disabled(selection.isEmpty)
            }

            // Two rows so the chips never squeeze the count on a phone.
            HStack(spacing: 6) {
                ForEach([10, 20, 50], id: \.self) { length in
                    Button("后 \(length)") { onExtend(length) }
                        .buttonStyle(SelectionChipStyle())
                        .help("从当前章节起向后选中 \(length) 章")
                        .accessibilityLabel("向后选中 \(length) 章")
                }
                Button("全部", action: onSelectAll)
                    .buttonStyle(SelectionChipStyle())
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button(action: onCache) {
                    Label("缓存所选", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(SelectionActionStyle())
                .disabled(selection.isEmpty || isRunning)

                Button(action: onTranslate) {
                    Label("翻译所选", systemImage: "character.bubble")
                }
                .buttonStyle(SelectionActionStyle(isPrimary: true))
                .disabled(selection.isEmpty || isRunning)

                Spacer(minLength: 0)
            }
        }
    }
}

/// Progress / result card for a chapter-range run. Shared by the work page's
/// bottom overlay and the full TOC page so a run that starts in either place
/// reports the same thing in the same shape.
struct ChapterBatchOperationCard: View {
    let operations: BatchLibraryOperations

    @ScaledMetric(relativeTo: .caption) private var headlineSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var detailSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var actionSize: CGFloat = 11

    var body: some View {
        if operations.isRunning || operations.notice != nil {
            VStack(spacing: 8) {
                if operations.isRunning {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 9) {
                            ProgressView().controlSize(.small).tint(Palette.vermilion)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(operations.headline)
                                    .font(.system(size: min(headlineSize, 15), weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                if !operations.detail.isEmpty {
                                    Text(operations.detail)
                                        .font(.system(size: min(detailSize, 14)))
                                        .foregroundStyle(Palette.inkSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("取消") { operations.cancel() }
                                .font(.system(size: min(actionSize, 14), weight: .semibold))
                                .foregroundStyle(Palette.vermilion)
                                .buttonStyle(.plain)
                                .disabled(operations.isCancelling)
                                .accessibilityLabel("取消本次翻译")
                        }
                        ProgressView(value: min(max(operations.progress, 0), 1))
                            .tint(Palette.vermilion)
                    }
                    .padding(12)
                } else if let notice = operations.notice {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: notice.symbol)
                            .foregroundStyle(notice.isWarning ? Palette.vermilion : Palette.inkSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title)
                                .font(.system(size: min(headlineSize, 15), weight: .semibold))
                                .foregroundStyle(Palette.ink)
                            Text(notice.detail)
                                .font(.system(size: detailSize))
                                .foregroundStyle(Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("关闭") { operations.dismissNotice() }
                            .font(.system(size: min(actionSize, 14), weight: .semibold))
                            .foregroundStyle(Palette.vermilion)
                            .buttonStyle(.plain)
                    }
                    .padding(12)
                }
            }
            .frame(maxWidth: 560)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Palette.line.opacity(0.6), lineWidth: 0.6)
                    )
            )
            .transition(.opacity.combined(with: .offset(y: 8)))
        }
    }
}
