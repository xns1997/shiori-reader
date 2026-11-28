import CoreText
import SwiftUI

#if os(iOS)
import UIKit
typealias ReaderPlatformFont = UIFont
#else
import AppKit
typealias ReaderPlatformFont = NSFont
#endif

/// A reader paragraph / page that is selectable with the native text system.
///
/// The system edit menu is the point of this view: when the reader selects a
/// word, the menu already offering Copy, Look Up and Translate also offers
/// "加入术语表" (or "编辑术语" when the glossary already contains that source).
struct ReaderSelectableText: View {
    let text: String
    let typography: ReaderTypography
    var fontSize: CGFloat? = nil
    var lineSpacing: CGFloat? = nil
    var paragraphSpacing: CGFloat = 0
    var textColor: Color? = nil
    var allowsTermAction = false
    var termMenuTitle: (String) -> String = { _ in "加入术语表" }
    var onTermAction: (String) -> Void = { _ in }
    var onInteraction: () -> Void = {}
    var onTap: ((CGPoint) -> Void)? = nil

    private var resolvedSize: CGFloat { fontSize ?? typography.fontSize }
    private var resolvedLineSpacing: CGFloat { lineSpacing ?? typography.lineSpacing }
    private var resolvedColor: Color { textColor ?? typography.theme.text }

    /// `Color` descriptions for dynamic colors include random identifiers, so
    /// they cannot be used to decide whether the text storage needs updating.
    /// Resolve the color to stable components instead.
    private var colorSignature: String {
        let resolved = resolvedColor.resolve(in: EnvironmentValues())
        return "\(resolved.red),\(resolved.green),\(resolved.blue),\(resolved.opacity)"
    }

    var body: some View {
        #if os(iOS)
        ReaderSelectableTextUIView(
            text: text,
            typography: typography,
            fontSize: resolvedSize,
            lineSpacing: resolvedLineSpacing,
            paragraphSpacing: paragraphSpacing,
            textColor: resolvedColor,
            colorSignature: colorSignature,
            theme: typography.theme.rawValue,
            allowsTermAction: allowsTermAction,
            termMenuTitle: termMenuTitle,
            onTermAction: onTermAction,
            onInteraction: onInteraction,
            onTap: onTap
        )
        #else
        ReaderSelectableTextNSView(
            text: text,
            typography: typography,
            fontSize: resolvedSize,
            lineSpacing: resolvedLineSpacing,
            paragraphSpacing: paragraphSpacing,
            textColor: resolvedColor,
            colorSignature: colorSignature,
            theme: typography.theme.rawValue,
            allowsTermAction: allowsTermAction,
            termMenuTitle: termMenuTitle,
            onTermAction: onTermAction,
            onInteraction: onInteraction,
            onTap: onTap
        )
        #endif
    }
}

enum ReaderTextRenderer {
    static func attributedString(text: String,
                                 typography: ReaderTypography,
                                 fontSize: CGFloat,
                                 lineSpacing: CGFloat,
                                 paragraphSpacing: CGFloat,
                                 color: Color) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: typography.typeface.readerPlatformFont(size: fontSize),
            .foregroundColor: PlatformColor(color),
            .paragraphStyle: paragraph,
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }
}

extension ReaderTypeface {
    func readerPlatformFont(size: CGFloat) -> ReaderPlatformFont {
        let ctFont = font(size: size)
        let name = CTFontCopyPostScriptName(ctFont) as String
        #if os(iOS)
        return UIFont(name: name, size: size) ?? UIFont.systemFont(ofSize: size)
        #else
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size)
        #endif
    }
}

// MARK: - iOS

#if os(iOS)
private struct ReaderSelectableTextUIView: UIViewRepresentable {
    let text: String
    let typography: ReaderTypography
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let textColor: Color
    let colorSignature: String
    let theme: String
    let allowsTermAction: Bool
    let termMenuTitle: (String) -> String
    let onTermAction: (String) -> Void
    let onInteraction: () -> Void
    let onTap: ((CGPoint) -> Void)?

    func makeUIView(context: Context) -> ReaderSelectionUITextView {
        let view = ReaderSelectionUITextView()
        update(view)
        return view
    }

    func updateUIView(_ view: ReaderSelectionUITextView, context: Context) {
        update(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      uiView: ReaderSelectionUITextView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width > 1 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    private func update(_ view: ReaderSelectionUITextView) {
        let key = "\(fontSize)|\(lineSpacing)|\(paragraphSpacing)|\(typography.typeface.rawValue)|\(theme)|\(colorSignature)|\(text)"
        if view.renderedKey != key {
            view.attributedText = ReaderTextRenderer.attributedString(
                text: text,
                typography: typography,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                paragraphSpacing: paragraphSpacing,
                color: textColor
            )
            view.renderedKey = key
        }
        view.typography = typography
        view.allowsTermAction = allowsTermAction
        view.termMenuTitle = termMenuTitle
        view.onTermAction = onTermAction
        view.onInteraction = onInteraction
        view.onTap = onTap
        view.accessibilityHint = allowsTermAction
            ? "长按选择词语，可以在菜单中加入或编辑术语"
            : nil
    }
}

final class ReaderSelectionUITextView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    var typography: ReaderTypography?
    var allowsTermAction = false
    var termMenuTitle: ((String) -> String)?
    var onTermAction: ((String) -> Void)?
    var onInteraction: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var renderedKey: String?
    private var pendingCenterTap: DispatchWorkItem?

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        isOpaque = false
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        textContainerInset = .zero
        contentInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textContainer.maximumNumberOfLines = 0
        textContainer.lineBreakMode = .byWordWrapping
        textDragInteraction?.isEnabled = false
        dataDetectorTypes = []
        delegate = self
        tintColor = .systemBlue

        let touchDown = ReaderTouchDownRecognizer()
        touchDown.cancelsTouchesInView = false
        touchDown.delaysTouchesBegan = false
        touchDown.onTouchDown = { [weak self] in self?.onInteraction?() }
        addGestureRecognizer(touchDown)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = self
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delegate = self
        addGestureRecognizer(singleTap)
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard selectedRange.length == 0, let onTap else { return }
        let point = gesture.location(in: self)
        let ratio = point.x / max(1, bounds.width)
        if ratio < 0.3 || ratio > 0.7 {
            pendingCenterTap?.cancel()
            pendingCenterTap = nil
            onTap(point)
            return
        }
        pendingCenterTap?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.selectedRange.length == 0 else { return }
            self.onTap?(point)
        }
        pendingCenterTap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        pendingCenterTap?.cancel()
        pendingCenterTap = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let typography {
            tintColor = UIColor(typography.theme.accent)
        }
    }

    func textView(_ textView: UITextView,
                  editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.location != NSNotFound, range.length > 0 else {
            return UIMenu(children: suggestedActions)
        }
        let selected = (textView.text as NSString).substring(with: range)
        return termMenu(for: selected, suggestedActions: suggestedActions)
    }

    @available(iOS 26.0, *)
    func textView(_ textView: UITextView,
                  editMenuForTextInRanges ranges: [NSValue],
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        let text = textView.text as NSString
        let selected = ranges.compactMap { value -> String? in
            let range = value.rangeValue
            guard range.location != NSNotFound, range.length > 0,
                  NSMaxRange(range) <= text.length else { return nil }
            return text.substring(with: range)
        }
        .joined(separator: " ")
        return termMenu(for: selected, suggestedActions: suggestedActions)
    }

    private func termMenu(for selected: String,
                          suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard allowsTermAction else { return UIMenu(children: suggestedActions) }
        let source = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return UIMenu(children: suggestedActions) }

        let title = termMenuTitle?(source) ?? "加入术语表"
        let action = UIAction(
            title: title,
            image: UIImage(systemName: "character.book.closed")
        ) { [weak self] _ in
            // Let the edit menu finish dismissing before SwiftUI presents the
            // term sheet.
            DispatchQueue.main.async {
                self?.onTermAction?(source)
            }
        }
        return UIMenu(children: [action] + suggestedActions)
    }
}

final class ReaderTouchDownRecognizer: UIGestureRecognizer {
    var onTouchDown: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouchDown?()
        state = .failed
    }
}
#else
private struct ReaderSelectableTextNSView: NSViewRepresentable {
    let text: String
    let typography: ReaderTypography
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let textColor: Color
    let colorSignature: String
    let theme: String
    let allowsTermAction: Bool
    let termMenuTitle: (String) -> String
    let onTermAction: (String) -> Void
    let onInteraction: () -> Void
    let onTap: ((CGPoint) -> Void)?

    func makeNSView(context: Context) -> ReaderSelectionNSTextView {
        let view = ReaderSelectionNSTextView()
        update(view)
        return view
    }

    func updateNSView(_ view: ReaderSelectionNSTextView, context: Context) {
        update(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      nsView: ReaderSelectionNSTextView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width > 1 else { return nil }
        return nsView.readerSize(fitting: width)
    }

    private func update(_ view: ReaderSelectionNSTextView) {
        let key = "\(fontSize)|\(lineSpacing)|\(paragraphSpacing)|\(typography.typeface.rawValue)|\(theme)|\(colorSignature)|\(text)"
        if view.renderedKey != key {
            let attributed = ReaderTextRenderer.attributedString(
                text: text,
                typography: typography,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                paragraphSpacing: paragraphSpacing,
                color: textColor
            )
            view.textStorage?.setAttributedString(attributed)
            view.renderedKey = key
        }
        view.typography = typography
        view.allowsTermAction = allowsTermAction
        view.termMenuTitle = termMenuTitle
        view.onTermAction = onTermAction
        view.onInteraction = onInteraction
        view.onTap = onTap
        view.setAccessibilityLabel(text)
        if allowsTermAction {
            view.setAccessibilityHelp("选中词语后右键，可以在菜单中加入或编辑术语")
        } else {
            view.setAccessibilityHelp(nil)
        }
    }
}

final class ReaderSelectionNSTextView: NSTextView, NSTextViewDelegate {
    var typography: ReaderTypography?
    var allowsTermAction = false
    var termMenuTitle: ((String) -> String)?
    var onTermAction: ((String) -> Void)?
    var onInteraction: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var renderedKey: String?

    private var ownedTextStorage: NSTextStorage?

    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        ownedTextStorage = storage
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    private func configure() {
        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = true
        importsGraphics = false
        allowsUndo = false
        usesFindBar = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        smartInsertDeleteEnabled = false
        focusRingType = .none
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        textContainer?.lineBreakMode = .byWordWrapping
        isVerticallyResizable = false
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        onInteraction?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onInteraction?()
        super.rightMouseDown(with: event)
    }

    func readerSize(fitting width: CGFloat) -> CGSize {
        guard let container = textContainer, let layoutManager else {
            return CGSize(width: width, height: 0)
        }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        return CGSize(width: width, height: ceil(used.height) + 0.5)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 1 {
            textContainer?.containerSize = NSSize(width: newSize.width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    func textView(_ view: NSTextView,
                  menu: NSMenu,
                  for event: NSEvent,
                  at charIndex: Int) -> NSMenu? {
        guard allowsTermAction else { return menu }
        let range = view.selectedRange()
        guard range.location != NSNotFound, range.length > 0 else { return menu }
        let selected = (view.string as NSString).substring(with: range)
        let source = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return menu }

        let tag = 0x5A07
        if let existing = menu.items.firstIndex(where: { $0.tag == tag }) {
            menu.removeItem(at: existing)
            if existing < menu.items.count, menu.items[existing].isSeparatorItem {
                menu.removeItem(at: existing)
            }
        }
        let item = NSMenuItem(
            title: termMenuTitle?(source) ?? "加入术语表",
            action: #selector(performTermAction(_:)),
            keyEquivalent: ""
        )
        item.tag = tag
        item.target = self
        item.image = NSImage(
            systemSymbolName: "character.book.closed",
            accessibilityDescription: nil
        )
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func performTermAction(_ sender: Any?) {
        let range = selectedRange()
        guard range.location != NSNotFound, range.length > 0 else { return }
        let selected = (string as NSString).substring(with: range)
        let source = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        onTermAction?(source)
    }
}
#endif
