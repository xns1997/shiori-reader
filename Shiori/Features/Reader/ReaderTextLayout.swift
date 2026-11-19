import SwiftUI
import CoreText

#if os(iOS)
import UIKit
typealias PlatformColor = UIColor
#else
import AppKit
typealias PlatformColor = NSColor
#endif

enum ReaderTheme: String, CaseIterable, Identifiable {
    case washi
    case white
    case night
    case celadon

    var id: String { rawValue }
    var label: String {
        switch self {
        case .washi: "和纸"
        case .white: "素白"
        case .night: "墨夜"
        case .celadon: "青瓷"
        }
    }
    var isDark: Bool { self == .night }

    var background: Color {
        switch self {
        case .washi: Color(hex: 0xF3ECDE)
        case .white: Color(hex: 0xFCFBF7)
        case .night: Color(hex: 0x121211)
        case .celadon: Color(hex: 0xE9EFE8)
        }
    }
    var text: Color {
        switch self {
        case .washi: Color(hex: 0x29241E)
        case .white: Color(hex: 0x1E1D1A)
        case .night: Color(hex: 0xCBC5BA)
        case .celadon: Color(hex: 0x25312A)
        }
    }
    var secondaryText: Color {
        switch self {
        case .washi: Color(hex: 0x7C7265)
        case .white: Color(hex: 0x817C72)
        case .night: Color(hex: 0x827C72)
        case .celadon: Color(hex: 0x6D7A70)
        }
    }
    var accent: Color {
        switch self {
        case .washi: Color(hex: 0xB64931)
        case .white: Color(hex: 0xB64931)
        case .night: Color(hex: 0xD77B62)
        case .celadon: Color(hex: 0x4C6A57)
        }
    }
    var chromeTint: Color {
        switch self {
        case .night: .white.opacity(0.86)
        default: Color(hex: 0x29241E).opacity(0.82)
        }
    }
    var cgText: CGColor {
        PlatformColor(text).cgColor
    }
}

enum ReaderTypeface: String, CaseIterable, Identifiable {
    case mincho
    case gothic
    case system

    var id: String { rawValue }
    var label: String {
        switch self {
        case .mincho: "明朝"
        case .gothic: "黑体"
        case .system: "系统"
        }
    }

    var postScriptNames: [String] {
        switch self {
        case .mincho: ["HiraMinProN-W3", "HiraginoMinchoProN-W3", "Songti SC", "STSong"]
        case .gothic: ["HiraKakuProN-W3", "HiraginoSans-W3", "PingFangSC-Regular", "HelveticaNeue"]
        case .system: ["PingFangSC-Regular", ".AppleSystemUIFont", "HelveticaNeue"]
        }
    }

    func font(size: CGFloat) -> CTFont {
        for name in postScriptNames {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            let resolved = CTFontCopyPostScriptName(font) as String
            if !resolved.isEmpty, resolved != "Helvetica" {
                return font
            }
        }
        return CTFontCreateUIFontForLanguage(.system, size, "ja" as CFString)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    func swiftUIFont(size: CGFloat) -> Font {
        let ctFont = font(size: size)
        let name = CTFontCopyPostScriptName(ctFont) as String
        return .custom(name, size: size)
    }
}

struct PageSlice: Hashable {
    var start: Int
    var length: Int

    var range: NSRange { NSRange(location: start, length: length) }
}

struct ReaderTypography: Equatable {
    var fontSize: CGFloat
    var lineSpacing: CGFloat
    var paragraphSpacing: CGFloat
    var typeface: ReaderTypeface
    var theme: ReaderTheme

    static func fromDefaults() -> ReaderTypography {
        let defaults = UserDefaults.standard
        let size = defaults.object(forKey: "reader.fontSize") as? Double ?? 18
        let spacing = defaults.object(forKey: "reader.lineSpacing") as? Double ?? 7
        let typeface = ReaderTypeface(rawValue: defaults.string(forKey: "reader.typeface") ?? "") ?? .mincho
        let theme = ReaderTheme(rawValue: defaults.string(forKey: "reader.theme") ?? "") ?? .washi
        return ReaderTypography(
            fontSize: CGFloat(size),
            lineSpacing: CGFloat(spacing),
            paragraphSpacing: 9,
            typeface: typeface,
            theme: theme
        )
    }
}

enum ReaderTextLayout {
    static func attributedText(_ text: String, typography: ReaderTypography) -> NSAttributedString {
        var lineSpacing = typography.lineSpacing
        var paragraphSpacing = typography.paragraphSpacing
        var zero = CGFloat(0)

        let ctParagraph: CTParagraphStyle = withUnsafePointer(to: &lineSpacing) { lineSpacingPointer in
            withUnsafePointer(to: &paragraphSpacing) { paragraphSpacingPointer in
                withUnsafePointer(to: &zero) { zeroPointer in
                    let settings = [
                        CTParagraphStyleSetting(
                            spec: .lineSpacingAdjustment,
                            valueSize: MemoryLayout<CGFloat>.size,
                            value: lineSpacingPointer
                        ),
                        CTParagraphStyleSetting(
                            spec: .paragraphSpacing,
                            valueSize: MemoryLayout<CGFloat>.size,
                            value: paragraphSpacingPointer
                        ),
                        CTParagraphStyleSetting(
                            spec: .firstLineHeadIndent,
                            valueSize: MemoryLayout<CGFloat>.size,
                            value: zeroPointer
                        ),
                    ]
                    return settings.withUnsafeBufferPointer { buffer in
                        CTParagraphStyleCreate(buffer.baseAddress, buffer.count)
                    }
                }
            }
        }

        let font = typography.typeface.font(size: typography.fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTParagraphStyleAttributeName as NSAttributedString.Key: ctParagraph,
            kCTForegroundColorAttributeName as NSAttributedString.Key: typography.theme.cgText,
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }

    static func paginate(text: String,
                         typography: ReaderTypography,
                         size: CGSize,
                         firstPageHeight: CGFloat? = nil) -> [PageSlice] {
        guard !text.isEmpty, size.width > 40, size.height > 40 else { return [] }
        let attributed = attributedText(text, typography: typography)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        var slices: [PageSlice] = []
        var location = 0
        let total = attributed.length
        var safety = 0
        while location < total && safety < 5000 {
            let pageHeight = slices.isEmpty
                ? max(40, min(size.height, firstPageHeight ?? size.height))
                : size.height
            let path = CGPath(
                rect: CGRect(x: 0, y: 0, width: size.width, height: pageHeight),
                transform: nil
            )
            let frame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: location, length: 0),
                path,
                nil
            )
            let visible = CTFrameGetVisibleStringRange(frame)
            if visible.length <= 0 { break }
            slices.append(PageSlice(start: visible.location, length: visible.length))
            location = visible.location + visible.length
            safety += 1
        }
        return slices
    }

    static func pageText(_ text: String, slice: PageSlice) -> String {
        guard slice.start >= 0, slice.start + slice.length <= text.utf16.count else {
            return ""
        }
        return (text as NSString).substring(with: slice.range)
    }
}

// MARK: - CoreText page renderer

#if os(iOS)
final class CoreTextPageUIView: UIView {
    var attributedText: NSAttributedString? {
        didSet { setNeedsDisplay() }
    }
    var range: NSRange = NSRange(location: 0, length: 0) {
        didSet { setNeedsDisplay() }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let attributedText,
              let context = UIGraphicsGetCurrentContext(),
              range.location >= 0,
              range.length > 0,
              range.location + range.length <= attributedText.length else { return }
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(origin: .zero, size: bounds.size), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: range.location, length: range.length),
            path,
            nil
        )
        CTFrameDraw(frame, context)
    }
}

struct CoreTextPageView: UIViewRepresentable {
    let text: String
    let slice: PageSlice
    let typography: ReaderTypography
    func makeUIView(context: Context) -> CoreTextPageUIView {
        let view = CoreTextPageUIView()
        update(view)
        return view
    }

    func updateUIView(_ view: CoreTextPageUIView, context: Context) {
        update(view)
    }

    private func update(_ view: CoreTextPageUIView) {
        let attributed = ReaderTextLayout.attributedText(text, typography: typography)
        view.attributedText = attributed
        view.range = slice.range
        view.accessibilityLabel = ReaderTextLayout.pageText(text, slice: slice)
    }
}
#else
final class CoreTextPageNSView: NSView {
    var attributedText: NSAttributedString? {
        didSet { needsDisplay = true }
    }
    var range: NSRange = NSRange(location: 0, length: 0) {
        didSet { needsDisplay = true }
    }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let attributedText,
              let context = NSGraphicsContext.current?.cgContext,
              range.location >= 0,
              range.length > 0,
              range.location + range.length <= attributedText.length else { return }
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(origin: .zero, size: bounds.size), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: range.location, length: range.length),
            path,
            nil
        )
        CTFrameDraw(frame, context)
    }
}

struct CoreTextPageView: NSViewRepresentable {
    let text: String
    let slice: PageSlice
    let typography: ReaderTypography
    func makeNSView(context: Context) -> CoreTextPageNSView {
        let view = CoreTextPageNSView()
        update(view)
        return view
    }

    func updateNSView(_ view: CoreTextPageNSView, context: Context) {
        update(view)
    }

    private func update(_ view: CoreTextPageNSView) {
        let attributed = ReaderTextLayout.attributedText(text, typography: typography)
        view.attributedText = attributed
        view.range = slice.range
        view.setAccessibilityLabel(ReaderTextLayout.pageText(text, slice: slice))
    }
}
#endif
