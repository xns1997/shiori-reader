import SwiftUI

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Palette

enum Palette {
    static let vermilion = Color(light: .init(red: 0.69, green: 0.25, blue: 0.17),
                                 dark: .init(red: 0.91, green: 0.48, blue: 0.36))
    static let vermilionFill = Color(light: .init(red: 0.69, green: 0.25, blue: 0.17),
                                     dark: .init(red: 0.61, green: 0.23, blue: 0.16))
    static let vermilionSoft = Color(light: .init(red: 0.96, green: 0.88, blue: 0.84),
                                     dark: .init(red: 0.28, green: 0.17, blue: 0.14))
    static let ink = Color(light: .init(red: 0.105, green: 0.095, blue: 0.080),
                           dark: .init(red: 0.945, green: 0.925, blue: 0.880))
    static let inkSecondary = Color(light: .init(red: 0.38, green: 0.345, blue: 0.295),
                                    dark: .init(red: 0.72, green: 0.68, blue: 0.61))
    static let inkTertiary = Color(light: .init(red: 0.45, green: 0.41, blue: 0.35),
                                   dark: .init(red: 0.58, green: 0.545, blue: 0.48))
    static let paper = Color(light: .init(red: 0.955, green: 0.933, blue: 0.888),
                             dark: .init(red: 0.068, green: 0.064, blue: 0.058))
    static let paperDeep = Color(light: .init(red: 0.917, green: 0.885, blue: 0.820),
                                 dark: .init(red: 0.108, green: 0.100, blue: 0.090))
    static let surface = Color(light: .init(red: 0.988, green: 0.974, blue: 0.944),
                               dark: .init(red: 0.118, green: 0.109, blue: 0.097))
    static let surfaceRaised = Color(light: .white,
                                     dark: .init(red: 0.148, green: 0.137, blue: 0.121))
    static let line = Color(light: .init(red: 0.83, green: 0.79, blue: 0.715),
                            dark: .init(red: 0.225, green: 0.205, blue: 0.180))
    static let lineStrong = Color(light: .init(red: 0.71, green: 0.66, blue: 0.57),
                                  dark: .init(red: 0.33, green: 0.30, blue: 0.26))
    static let moss = Color(light: .init(red: 0.31, green: 0.42, blue: 0.36),
                            dark: .init(red: 0.54, green: 0.68, blue: 0.59))
    static let gold = Color(light: .init(red: 0.60, green: 0.47, blue: 0.25),
                            dark: .init(red: 0.80, green: 0.67, blue: 0.43))
    static let indigo = Color(light: .init(red: 0.18, green: 0.25, blue: 0.32),
                              dark: .init(red: 0.58, green: 0.67, blue: 0.77))
    static let cream = Color(hex: 0xF2E7D2)
}

extension Color {
    init(light: Color, dark: Color) {
        #if os(iOS)
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(dark) : NSColor(light)
        })
        #endif
    }

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - Type

enum Typo {
    static func display(_ size: CGFloat = 34) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }

    static func section(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }

    static func bookTitle(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }

    static func literary(_ size: CGFloat = 17) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    static func meta(_ size: CGFloat = 10.5) -> Font {
        .system(size: size, weight: .medium)
    }

    static var microLabel: Font {
        .system(size: 10, weight: .semibold)
    }
}

// MARK: - Backgrounds

struct PaperBackdrop: View {
    var body: some View {
        ZStack {
            Palette.paper
            RadialGradient(
                colors: [Palette.gold.opacity(0.075), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 620
            )
            RadialGradient(
                colors: [Palette.indigo.opacity(0.035), .clear],
                center: .bottomLeading,
                startRadius: 10,
                endRadius: 520
            )
            PaperGrain(opacity: 0.55)
            LinearGradient(
                colors: [.white.opacity(0.12), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// A deterministic, extremely light paper fibre texture. Native canvas, no
/// remote assets and no per-frame randomness.
struct PaperGrain: View {
    var opacity: Double = 0.5
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat(seed >> 33) / CGFloat(UInt32.max)
            }
            let fibreCount = max(36, min(160, Int(size.width * size.height / 26_000)))
            let ink = colorScheme == .dark ? Color.white : Color.black
            for _ in 0..<fibreCount {
                let x = next() * size.width
                let y = next() * size.height
                let length = 2 + next() * 9
                var path = Path()
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + length, y: y + (next() - 0.5) * 0.7))
                context.stroke(
                    path,
                    with: .color(ink.opacity(0.018 + next() * 0.018)),
                    lineWidth: 0.35
                )
            }
            for _ in 0..<(fibreCount / 4) {
                let rect = CGRect(
                    x: next() * size.width,
                    y: next() * size.height,
                    width: 0.6,
                    height: 0.6
                )
                context.fill(Path(ellipseIn: rect), with: .color(ink.opacity(0.025)))
            }
        }
        .opacity(opacity)
        .blendMode(colorScheme == .dark ? .screen : .multiply)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A quiet ink-wash bamboo for page corners. Pure decoration: fixed layout,
/// native canvas, no assets, ink fades toward the top like a drying brush.
struct BambooInk: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let ink = Palette.ink

            func culm(baseX: CGFloat, height: CGFloat, lean: CGFloat, width: CGFloat, segments: Int, alpha: Double) {
                let segH = height / CGFloat(segments)
                for i in 0..<segments {
                    let t0 = CGFloat(i) / CGFloat(segments)
                    let t1 = CGFloat(i + 1) / CGFloat(segments)
                    let y0 = h - segH * CGFloat(i) - (i == 0 ? 0 : 2.5)
                    let y1 = h - segH * CGFloat(i + 1) + (i == segments - 1 ? 0 : 0)
                    let x0 = baseX + lean * t0
                    let x1 = baseX + lean * t1
                    let w0 = width * (1 - 0.5 * t0)
                    let w1 = width * (1 - 0.5 * t1)
                    var segment = Path()
                    segment.move(to: CGPoint(x: x0 - w0 / 2, y: y0))
                    segment.addLine(to: CGPoint(x: x1 - w1 / 2, y: y1))
                    segment.addLine(to: CGPoint(x: x1 + w1 / 2, y: y1))
                    segment.addLine(to: CGPoint(x: x0 + w0 / 2, y: y0))
                    segment.closeSubpath()
                    context.fill(segment, with: .color(ink.opacity(alpha)))
                }
            }

            func twig(from: CGPoint, to: CGPoint, alpha: Double) {
                var line = Path()
                line.move(to: from)
                line.addLine(to: to)
                context.stroke(line, with: .color(ink.opacity(alpha)), lineWidth: 1.1)
            }

            func leaf(base: CGPoint, length: CGFloat, width: CGFloat, angle: CGFloat, alpha: Double) {
                let tip = CGPoint(x: base.x + cos(angle) * length, y: base.y + sin(angle) * length)
                let nx = -sin(angle)
                let ny = cos(angle)
                let c1 = CGPoint(
                    x: base.x + cos(angle) * length * 0.42 + nx * width,
                    y: base.y + sin(angle) * length * 0.42 + ny * width
                )
                let c2 = CGPoint(
                    x: base.x + cos(angle) * length * 0.58 - nx * width * 0.85,
                    y: base.y + sin(angle) * length * 0.58 - ny * width * 0.85
                )
                var blade = Path()
                blade.move(to: base)
                blade.addQuadCurve(to: tip, control: c1)
                blade.addQuadCurve(to: base, control: c2)
                context.fill(blade, with: .color(ink.opacity(alpha)))
            }

            func cluster(node: CGPoint, reach: CGPoint, angles: [CGFloat], length: CGFloat, width: CGFloat, alpha: Double) {
                twig(from: node, to: reach, alpha: alpha * 1.2)
                for (index, angle) in angles.enumerated() {
                    let fade = 1 - Double(index) * 0.16
                    leaf(
                        base: reach,
                        length: length * (1 - CGFloat(index) * 0.12),
                        width: width,
                        angle: angle,
                        alpha: alpha * fade
                    )
                }
            }

            // Tall culm, leaning gently right; shorter companion on the left.
            culm(baseX: w * 0.60, height: h * 0.96, lean: w * 0.12, width: w * 0.052, segments: 6, alpha: 0.16)
            culm(baseX: w * 0.33, height: h * 0.66, lean: w * 0.06, width: w * 0.042, segments: 5, alpha: 0.12)

            // Leaf clusters: right-facing at the tall culm's upper joints,
            // left-facing at the companion's tip, one drooping low.
            cluster(
                node: CGPoint(x: w * 0.60 + w * 0.12 * 0.62, y: h - h * 0.96 * 0.62),
                reach: CGPoint(x: w * 0.72, y: h * 0.38),
                angles: [-0.42, -0.78, -1.15, 0.30],
                length: w * 0.34, width: w * 0.028, alpha: 0.20
            )
            cluster(
                node: CGPoint(x: w * 0.60 + w * 0.12 * 0.86, y: h - h * 0.96 * 0.86),
                reach: CGPoint(x: w * 0.74, y: h * 0.17),
                angles: [-0.35, -0.72, -1.05],
                length: w * 0.27, width: w * 0.024, alpha: 0.16
            )
            cluster(
                node: CGPoint(x: w * 0.33 + w * 0.06, y: h - h * 0.66),
                reach: CGPoint(x: w * 0.24, y: h * 0.30),
                angles: [.pi - 0.28, .pi - 0.62, .pi + 0.35],
                length: w * 0.24, width: w * 0.022, alpha: 0.13
            )
            leaf(
                base: CGPoint(x: w * 0.52, y: h * 0.72),
                length: w * 0.26, width: w * 0.022,
                angle: 0.62, alpha: 0.10
            )
        }
        .mask(
            LinearGradient(
                colors: [.black, .black.opacity(0.85), .black.opacity(0.28)],
                startPoint: .bottom,
                endPoint: .top
            )
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Pin a faint ink bamboo to the page's bottom-trailing corner.
    func bambooCorner() -> some View {
        overlay(alignment: .bottomTrailing) {
            BambooInk()
                .frame(width: 190, height: 330)
                .padding(.trailing, 8)
                // On iOS the corner should reach the actual screen corner,
                // bleeding under the home indicator / tab bar.
                .ignoresSafeArea(.container, edges: .bottom)
        }
    }
}

/// The paper of a single reading page, used by the paged reader.
struct ReaderPagePaper: View {
    let theme: ReaderTheme

    var body: some View {
        ZStack {
            theme.background
            LinearGradient(
                colors: [
                    theme.isDark ? Color.white.opacity(0.015) : Color.white.opacity(0.16),
                    .clear,
                    theme.isDark ? Color.black.opacity(0.10) : Color(hex: 0xD9CBB4).opacity(0.13),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            PaperGrain(opacity: 0.35)
        }
        .allowsHitTesting(false)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.7))
            .frame(height: 0.6)
    }
}

// MARK: - Interaction

struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.965
    var dim: Double = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PressableStyleBody(configuration: configuration, scale: scale, dim: dim)
    }
}

private struct PressableStyleBody: View {
    let configuration: ButtonStyleConfiguration
    let scale: CGFloat
    let dim: Double
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.ink.opacity(hovering && !configuration.isPressed ? 0.04 : 0))
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? dim : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonStyleBody(configuration: configuration, fullWidth: fullWidth)
    }
}

private struct PrimaryButtonStyleBody: View {
    let configuration: ButtonStyleConfiguration
    let fullWidth: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(Palette.cream)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Palette.vermilionFill)
                    .brightness(hovering && !configuration.isPressed ? 0.035 : 0)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(.white.opacity(hovering ? 0.18 : 0.10), lineWidth: 0.6)
                    )
            )
            .shadow(color: .black.opacity(hovering ? 0.10 : 0), radius: 10, x: 0, y: 4)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.972 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
            .minimumHitTarget()
    }
}

/// Compact action button for the chapter-selection bars. The standard primary /
/// secondary styles are built for sheets and overflow the TOC drawer's footer.
struct SelectionActionStyle: ButtonStyle {
    var isPrimary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(isPrimary ? Palette.paper : Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if isPrimary {
                    Capsule(style: .continuous)
                        .fill(Palette.vermilion.opacity(configuration.isPressed ? 0.85 : 1))
                } else {
                    Capsule(style: .continuous)
                        .fill(Palette.paper.opacity(configuration.isPressed ? 0.95 : 0.8))
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Palette.line.opacity(isPrimary ? 0 : 0.6), lineWidth: 0.6)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .minimumHitTarget()
    }
}

/// Compact capsule used by the range helpers ("后 10", "全部", "清除") in chapter
/// selection bars.
struct SelectionChipStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Palette.ink : Palette.inkTertiary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(Palette.paper.opacity(configuration.isPressed ? 0.95 : 0.75))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Palette.line.opacity(0.6), lineWidth: 0.6)
            )
            .opacity(isEnabled ? 1 : 0.55)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .minimumHitTarget()
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SecondaryButtonStyleBody(configuration: configuration)
    }
}

private struct SecondaryButtonStyleBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.paperDeep.opacity(configuration.isPressed ? 0.9 : (hovering ? 0.78 : 0.62)))
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
            .minimumHitTarget()
    }
}

// MARK: - Labels & chips

struct SectionHeading: View {
    let title: String
    var trailing: AnyView?

    init(_ title: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) {
        self.title = title
        self.trailing = AnyView(trailing())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text(title)
                    .font(Typo.section(23))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 10)
                trailing
            }
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Palette.lineStrong.opacity(0.72), Palette.line.opacity(0.12)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 0.65)
        }
    }
}

// MARK: - Cover

struct BookCover: View {
    let title: String
    let author: String
    let code: String
    var compact = false
    var showSpine = true
    var progress: Double? = nil

    private var palette: (Color, Color, Color) {
        CoverPalette.forCode(code)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let depth: CGFloat = showSpine && width > 74 ? min(7, max(3.5, width * 0.042)) : 0
            let radius: CGFloat = width < 60 ? 5 : (compact ? 7 : 9)

            ZStack(alignment: .topLeading) {
                if depth > 0 {
                    pageBlock(width: width, height: height, depth: depth, radius: radius)
                }

                coverFace(width: max(8, width - depth), height: max(12, height - depth * 0.55), radius: radius)
                    .offset(x: 0, y: 0)
                    .overlay(alignment: .trailing) {
                        if depth > 0 {
                            LinearGradient(
                                colors: [.black.opacity(0.20), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 2)
                        }
                    }

                if let progress, width > 62 {
                    readingProgress(progress: progress, height: height - depth * 0.55 - 16)
                        .offset(x: max(8, width - depth - 4.5), y: 8)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .shadow(
                color: .black.opacity(compact ? 0.13 : 0.18),
                radius: compact ? 5 : 11,
                x: compact ? 1 : 2,
                y: compact ? 2 : 6
            )
        }
        .aspectRatio(2 / 3, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("《\(title)》，\(author)")
    }

    // MARK: Page block

    private func pageBlock(width: CGFloat, height: CGFloat, depth: CGFloat, radius: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0xF0E4CF), Color(hex: 0xD8C8AE)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            // Layered fore-edge suggestion.
            VStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { _ in
                    Rectangle()
                        .fill(Color(hex: 0xB8A68A).opacity(0.28))
                        .frame(height: 0.45)
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, max(5, height * 0.04))
            .padding(.trailing, depth * 0.56)
            .frame(width: width, height: height, alignment: .trailing)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.black.opacity(0.10), lineWidth: 0.5)
        }
        .frame(width: width, height: height)
    }

    // MARK: Face

    private func coverFace(width: CGFloat, height: CGFloat, radius: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Ink-wash base.
            LinearGradient(
                colors: [palette.0, palette.1],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // A restrained printed motif: a large, nearly invisible initial.
            if width > 72 {
                Text(coverInitial(cleanedTitle))
                    .font(.system(size: min(width * 0.92, height * 0.72), weight: .bold, design: .serif))
                    .foregroundStyle(palette.2.opacity(0.055))
                    .rotationEffect(.degrees(-8))
                    .offset(x: width * 0.24, y: height * 0.12)
                    .clipped()
            }

            // Double-ruled frame.
            if width > 52 {
                RoundedRectangle(cornerRadius: max(3, radius - 3), style: .continuous)
                    .stroke(palette.2.opacity(0.28), lineWidth: 0.6)
                    .padding(max(5, width * 0.075))
                RoundedRectangle(cornerRadius: max(2, radius - 5), style: .continuous)
                    .stroke(palette.2.opacity(0.13), lineWidth: 0.45)
                    .padding(max(8, width * 0.105))
            }

            // Spine.
            if showSpine {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [.black.opacity(0.34), .black.opacity(0.08)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: max(3, width * 0.032))
                    Rectangle()
                        .fill(palette.2.opacity(0.18))
                        .frame(width: 0.55)
                }
            }

            VStack(alignment: .leading, spacing: compact ? 3 : 6) {
                HStack(alignment: .firstTextBaseline) {
                    if width > 80 {
                        Text("SHIORI")
                            .font(.system(size: 6.5, weight: .semibold))
                            .tracking(1.2)
                            .foregroundStyle(palette.2.opacity(0.62))
                    }
                    Spacer(minLength: 0)
                    if width > 80 {
                        Text(code)
                            .font(.system(size: 6, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.2.opacity(0.42))
                    }
                }
                .padding(.bottom, width > 80 ? 3 : 0)

                titleType(width: width, height: height)
                    .frame(maxHeight: .infinity, alignment: .topLeading)

                if width > 80 {
                    Rectangle()
                        .fill(palette.2.opacity(0.36))
                        .frame(width: 17, height: 0.55)
                    Text(author)
                        .font(.system(size: max(7.5, width * 0.066), weight: .medium, design: .serif))
                        .foregroundStyle(palette.2.opacity(0.78))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, max(8, width * 0.10))
            .padding(.top, max(7, width * 0.095))
            .padding(.bottom, max(8, width * 0.095))
            .frame(width: width, height: height, alignment: .topLeading)

            // Fore-edge highlight.
            LinearGradient(
                colors: [.white.opacity(0.12), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .allowsHitTesting(false)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.black.opacity(0.16), lineWidth: 0.55)
        }
    }

    @ViewBuilder
    private func titleType(width: CGFloat, height: CGFloat) -> some View {
        let displayTitle = cleanedTitle
        let isJapanese = displayTitle.contains { $0.isCJK }
        let usableWidth = width - max(16, width * 0.20)
        if usableWidth < 42 {
            Text(coverInitial(displayTitle))
                .font(.system(size: max(17, width * 0.34), weight: .semibold, design: .serif))
                .foregroundStyle(palette.2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isJapanese {
            let fontSize = min(max(width * 0.095, 10.5), compact ? 14.5 : 18)
            let lineHeight = fontSize * 1.10
            let available = max(24, height - (width > 80 ? 72 : 24))
            let maximumLines = max(2, Int(available / lineHeight))
            let limit = min(displayTitle.count, maximumLines)
            let truncated = displayTitle.count > limit
            let visibleCount = truncated ? max(1, limit - 1) : limit
            let characters = Array(displayTitle.prefix(visibleCount))
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0.5) {
                    ForEach(Array(characters.enumerated()), id: \.offset) { _, character in
                        Text(String(character))
                            .font(.system(size: fontSize, weight: .semibold, design: .serif))
                            .foregroundStyle(palette.2)
                            .lineLimit(1)
                    }
                    if truncated {
                        Text("…")
                            .font(.system(size: fontSize * 0.72, weight: .regular, design: .serif))
                            .foregroundStyle(palette.2.opacity(0.66))
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: available, alignment: .topLeading)
            .clipped()
        } else {
            Text(displayTitle)
                .font(.system(size: max(11, min(17, width * 0.12)), weight: .semibold, design: .serif))
                .foregroundStyle(palette.2)
                .lineLimit(compact ? 4 : 6)
                .minimumScaleFactor(0.72)
        }
    }

    private func readingProgress(progress: Double, height: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Capsule()
                .fill(palette.2.opacity(0.22))
            Capsule()
                .fill(Palette.vermilion)
                .frame(height: max(4, height * min(1, max(0.02, progress))))
        }
        .frame(width: 1.8, height: height)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .opacity(progress > 0 ? 1 : 0)
    }

    private func coverInitial(_ value: String) -> String {
        let punctuation = CharacterSet(charactersIn: "「」『』【】〈〉《》\"'“”‘’…—・、。,.!?！？ \n\t")
        if let character = value.unicodeScalars.first(where: { !punctuation.contains($0) }) {
            return String(Character(character))
        }
        return "栞"
    }

    private var cleanedTitle: String {
        var value = title
        while let range = value.range(of: #"^\s*[【\[][^】\]]{1,10}[】\]]\s*"#, options: .regularExpression) {
            value.removeSubrange(range)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = value.first, "「『\"'“‘〈《".contains(first) {
            value.removeFirst()
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title : trimmed
    }
}

enum CoverPalette {
    static let palettes: [(Color, Color, Color)] = [
        (Color(hex: 0x1E3440), Color(hex: 0x33525B), Color(hex: 0xEFE3CC)),
        (Color(hex: 0x6D3024), Color(hex: 0x8E4A37), Color(hex: 0xF6E8D3)),
        (Color(hex: 0x2F4236), Color(hex: 0x4A5F4E), Color(hex: 0xEFE5D0)),
        (Color(hex: 0x463448), Color(hex: 0x68506B), Color(hex: 0xF0E3D1)),
        (Color(hex: 0x263749), Color(hex: 0x405775), Color(hex: 0xF2E6D0)),
        (Color(hex: 0x6A4A22), Color(hex: 0x8D6A35), Color(hex: 0x231D15)),
        (Color(hex: 0x4D453C), Color(hex: 0x675C50), Color(hex: 0xF2E7D5)),
        (Color(hex: 0x264A47), Color(hex: 0x3E6761), Color(hex: 0xF0E3CC)),
        (Color(hex: 0x5A2D3B), Color(hex: 0x7C4558), Color(hex: 0xF7E7D4)),
        (Color(hex: 0x303B45), Color(hex: 0x4C5C69), Color(hex: 0xEDE1CD)),
    ]

    static func forCode(_ code: String) -> (Color, Color, Color) {
        let hash = code.unicodeScalars.reduce(UInt(5381)) { ($0 &* 33) &+ UInt($1.value) }
        return palettes[Int(hash % UInt(palettes.count))]
    }
}

private extension Character {
    var isCJK: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return (0x3040...0x30FF).contains(scalar.value)
            || (0x3400...0x9FFF).contains(scalar.value)
            || (0xF900...0xFAFF).contains(scalar.value)
    }
}

// MARK: - Helpers

enum WideLayoutPolicy {
    /// Wide compositions belong to iPad and Mac. iPhone landscape keeps the
    /// single-column reading model, even on the largest handsets.
    static func allowsWide(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) -> Bool {
        #if os(macOS)
        true
        #else
        horizontal == .regular && vertical == .regular
        #endif
    }
}

struct WideLayoutMeasurement: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var isWide: Bool
    let minimumWidth: CGFloat

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { proxy in
            WideLayoutPolicy.allowsWide(horizontal: horizontalSizeClass, vertical: verticalSizeClass)
                && proxy.size.width >= minimumWidth
        } action: { newValue in
            isWide = newValue
        }
    }
}

extension View {
    /// Icon-only menus stay borderless on macOS so they don't read as a
    /// separate toolbar control; text menus keep the native platform affordance.
    @ViewBuilder
    func iconMenuStyle() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton).menuIndicator(.hidden)
        #else
        menuIndicator(.hidden)
        #endif
    }
}

extension View {
    /// Switches a page to its measured wide composition only on tablet/desktop
    /// canvases. The width is read from the actual pane, so iPad Split View and
    /// narrow Mac windows naturally fall back to the portrait composition.
    func measureWideLayout(isWide: Binding<Bool>, minimumWidth: CGFloat = 900) -> some View {
        modifier(WideLayoutMeasurement(isWide: isWide, minimumWidth: minimumWidth))
    }
}

extension View {
    func cardSurface(cornerRadius: CGFloat = 16) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Palette.surface.opacity(0.78))
                .shadow(color: .black.opacity(0.045), radius: 18, x: 0, y: 9)
        )
    }

    func contentColumn(maxWidth: CGFloat = 760) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    /// Subtle pointer hover for clickable cards and rows on macOS.
    func macHoverCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(MacHoverCardModifier(cornerRadius: cornerRadius))
    }

    /// Row-style pointer hover. Active on macOS and on iPad with a trackpad or
    /// mouse; inert on iPhone, which has no hover.
    func macHoverRow(cornerRadius: CGFloat = 10) -> some View {
        modifier(MacHoverRowModifier(cornerRadius: cornerRadius))
    }
}

private struct MacHoverCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var hovering = false
    @Environment(\.pageChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .shadow(color: .black.opacity(hovering ? 0.075 : 0), radius: 16, x: 0, y: 7)
            .brightness(hovering ? 0.008 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
            .onHover { inside in
                hovering = chrome.pointerHover && inside
            }
    }
}

private struct MacHoverRowModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var hovering = false
    @Environment(\.pageChrome) private var chrome

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Palette.ink.opacity(hovering ? 0.045 : 0))
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { inside in
                hovering = chrome.pointerHover && inside
            }
    }
}

struct QuoteMark: View {
    var body: some View {
        Text("〝")
            .font(.system(size: 28, weight: .medium, design: .serif))
            .foregroundStyle(Palette.vermilion.opacity(0.55))
    }
}

struct EmptyStateView<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var compact: Bool { horizontalSizeClass == .compact }

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            ZStack {
                Circle()
                    .fill(Palette.vermilionSoft.opacity(0.55))
                    .frame(width: compact ? 54 : 64, height: compact ? 54 : 64)
                Image(systemName: symbol)
                    .font(.system(size: compact ? 21 : 24, weight: .light))
                    .foregroundStyle(Palette.vermilion)
            }
            Text(title)
                .font(Typo.bookTitle(compact ? 18 : 20))
                .foregroundStyle(Palette.ink)
            Text(message)
                .font(.system(size: compact ? 13 : 14))
                .foregroundStyle(Palette.inkSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(compact ? 2 : 3)
                .frame(maxWidth: 330)
            actions
                .padding(.top, compact ? 2 : 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 22 : 42)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actions = EmptyView()
    }
}

struct ProgressTrack: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.line.opacity(0.55))
                Capsule()
                    .fill(Palette.vermilion)
                    .frame(width: max(height, geo.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
    }
}


extension View {
    /// On iOS, prefer compact navigation titles. macOS does not expose this API.
    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}


extension View {
    /// Keeps the visual size while guaranteeing a touch-sized hit region.
    /// On macOS the pointer is precise, so callers can keep the compact size.
    func minimumHitTarget(_ size: CGFloat = 44) -> some View {
        #if os(iOS)
        frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }
}

// MARK: - Editorial components

struct SealMark: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.15, style: .continuous)
                .fill(Palette.vermilionFill)
            Path { path in
                let width = size * 0.30
                let height = size * 0.49
                let x = (size - width) / 2
                let y = (size * 1.08 - height) / 2
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + width, y: y))
                path.addLine(to: CGPoint(x: x + width, y: y + height))
                path.addLine(to: CGPoint(x: x + width / 2, y: y + height * 0.76))
                path.addLine(to: CGPoint(x: x, y: y + height))
                path.closeSubpath()
            }
            .fill(Palette.cream)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(Palette.cream.opacity(0.38))
                    .frame(width: size * 0.25, height: 0.6)
                    .padding(.bottom, size * 0.17)
            }
        }
        .frame(width: size, height: size * 1.08)
        .accessibilityHidden(true)
    }
}

struct PaperSearchField: View {
    @Binding var text: String
    let prompt: String
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(focused ? Palette.vermilion : Palette.inkTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(Palette.ink)
                .focused($focused)
                .submitLabel(.search)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 28, height: 28)
                        // 44 pt hit area around a 14 pt glyph.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清除搜索")
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.paperDeep.opacity(0.58))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(focused ? Palette.vermilion.opacity(0.35) : Palette.line.opacity(0.7), lineWidth: 0.7)
                )
        )
        .animation(.easeOut(duration: 0.16), value: focused)
    }
}

struct PageRule: View {
    var color: Color = Palette.line

    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [color.opacity(0.8), color.opacity(0.15)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(height: 0.65)
    }
}

/// Segmented control in the paper/vermilion language. The system `.segmented`
/// style keeps the platform accent blue on macOS, which clashes with the
/// palette, so selection slides a raised paper capsule instead.
struct PaperSegmentedControl<Selection: Hashable>: View {
    @Binding var selection: Selection
    let options: [(title: String, value: Selection)]

    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.vermilion : Palette.inkSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Palette.surfaceRaised)
                                    .shadow(color: .black.opacity(0.07), radius: 4, y: 1.5)
                                    .matchedGeometryEffect(id: "selection", in: indicator)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.97, dim: 0.85))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Palette.paperDeep.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Palette.line.opacity(0.6), lineWidth: 0.6)
        )
    }
}



extension View {
    /// Hide the platform navigation chrome for immersive, custom-header screens.
    @ViewBuilder
    func hidesNavigationChrome() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #elseif os(macOS)
        self
        #else
        self
        #endif
    }
}


private struct PageScrollIndicatorsModifier: ViewModifier {
    @Environment(\.pageChrome) private var chrome

    func body(content: Content) -> some View {
        #if os(macOS)
        content.scrollIndicators(.automatic)
        #else
        content.scrollIndicators(chrome.showsScrollIndicators ? .visible : .hidden)
        #endif
    }
}

extension View {
    /// Paper pages hide indicators on phones, but tablet/desktop canvases keep
    /// them so long TOCs and shelves retain a position cue. macOS keeps the
    /// system "Show scroll bars" preference.
    func pageScrollIndicators() -> some View {
        modifier(PageScrollIndicatorsModifier())
    }
}



private struct PageBottomInsetModifier: ViewModifier {
    @Environment(\.pageChrome) private var chrome

    func body(content: Content) -> some View {
        content.padding(.bottom, chrome.bottomInset)
    }
}

extension View {
    /// The shell decides how much room the bottom of a page needs: the tab bar,
    /// a sidebar window, or a sheet.
    func pageBottomInset() -> some View {
        modifier(PageBottomInsetModifier())
    }
}
