import SwiftUI

// MARK: - Settings row

/// Compact row shown in the main settings page; opens the icon page.
struct AppIconSettingsRow: View {
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                thumbnail(AppIconPeriod.day)
                thumbnail(AppIconPeriod.night)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("应用图标")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.inkTertiary.opacity(0.45))
        }
        .padding(.vertical, 12)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
        .macHoverRow(cornerRadius: 10)
    }

    private var subtitle: String {
        switch app.icons.style {
        case .automatic:
            "跟随时间 · 白天 \(app.icons.dayWindowLabel)"
        case .day:
            "固定使用晴日书卷"
        case .night:
            "固定使用月下书页"
        }
    }

    private func thumbnail(_ period: AppIconPeriod) -> some View {
        Image(period.artworkName)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: 26, height: 26)
            .shadow(color: .black.opacity(0.10), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Icon page

struct AppIconSettingsView: View {
    @Environment(AppEnvironment.self) private var app

    var body: some View {
        let icons = app.icons
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                previewCard
                styleSection
                if icons.style == .automatic {
                    timeSection
                }
                if let message = icons.lastErrorMessage {
                    errorCard(message)
                }
                noteCard
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .pageBottomInset()
            .contentColumn(maxWidth: 640)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("应用图标")
        .mastheadTitle("应用图标")
        .inlineNavigationTitle()
    }

    // MARK: Preview

    private var previewCard: some View {
        let icons = app.icons
        return VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text("当前图标")
                    .font(Typo.section(18))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(statusLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
            }
            PageRule()
            HStack(alignment: .top, spacing: 22) {
                iconTile(.day)
                iconTile(.night)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            if icons.style == .automatic, let next = icons.nextChangeDate(after: Date()) {
                Text("将于\(relativeText(next)) 换成\(icons.targetPeriod(at: next).label)图标。")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
        }
    }

    private var statusLine: String {
        let icons = app.icons
        switch icons.style {
        case .automatic:
            return "现在是\(icons.period().label) · 自动切换"
        case .day:
            return "已固定为白天"
        case .night:
            return "已固定为夜晚"
        }
    }

    private func iconTile(_ period: AppIconPeriod) -> some View {
        let isActive = app.icons.appliedPeriod == period
        return VStack(spacing: 9) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .fill(Palette.surface.opacity(0.92))
                    .frame(width: 124, height: 124)
                Image(period.artworkName)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
                    .frame(width: 124, height: 124)
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Palette.vermilion)
                        .offset(x: 5, y: -5)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                        .accessibilityLabel("正在使用")
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .stroke(
                        isActive ? Palette.vermilion.opacity(0.55) : Palette.line.opacity(0.55),
                        lineWidth: isActive ? 1.1 : 0.7
                    )
            }
            Text(period.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? Palette.ink : Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(period.label)图标\(isActive ? "，正在使用" : "")")
    }

    // MARK: Style

    private var styleSection: some View {
        let icons = app.icons
        return SettingsSection(title: "切换方式") {
            Picker("切换方式", selection: Binding(
                get: { icons.style },
                set: { icons.setStyle($0) }
            )) {
                ForEach(AppIconStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.vertical, 12)
            Text(icons.style.caption)
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2.5)
                .padding(.bottom, icons.style == .automatic ? 7 : 10)
            if icons.style == .automatic {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("图标由系统更换：iOS 26.1 及以后每次真正切换都会弹出确认框（无法关闭），更早的系统会尝试静默。")
                        .font(.system(size: 10.5))
                        .lineSpacing(2.5)
                }
                .foregroundStyle(Palette.inkTertiary)
                .padding(.bottom, 10)
            }
        }
    }

    // MARK: Time window

    private var timeSection: some View {
        let icons = app.icons
        return SettingsSection(title: "时间") {
            hourRow(
                title: "白天开始",
                value: icons.dayStartHour,
                excluding: icons.nightStartHour,
                set: { icons.setDayStartHour($0) }
            )
            PageRule()
            hourRow(
                title: "夜晚开始",
                value: icons.nightStartHour,
                excluding: icons.dayStartHour,
                set: { icons.setNightStartHour($0) }
            )
            PageRule()
            HStack {
                Text("白天时段")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(icons.dayWindowLabel)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(.vertical, 11)
            Text("以整点切换。应用在前台运行时会在跨过时间点后立即更新；未运行时，会在下次打开应用时补上。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2.5)
                .padding(.bottom, 10)
        }
    }

    private func hourRow(
        title: String,
        value: Int,
        excluding other: Int,
        set: @escaping (Int) -> Void
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink)
            Spacer()
            Picker(title, selection: Binding(get: { value }, set: set)) {
                ForEach(0..<24, id: \.self) { hour in
                    if hour != other {
                        Text(app.icons.periodLabel(hour: hour)).tag(hour)
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(Palette.vermilion)
        }
        .padding(.vertical, 9)
    }

    // MARK: Notes

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.vermilion)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Palette.vermilion)
                .lineSpacing(2.5)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.vermilion.opacity(0.07)))
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("关于更换图标", systemImage: "info.circle")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
            #if os(iOS)
            Text("iOS 只允许应用在前台时更换图标，所以栞会在打开应用和切回前台时检查时间。确认框由系统绘制：iOS 26.1 及以后每次切换都会提示，更早的系统会尝试静默。若不想看到提示，可以固定使用其中一个图标。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(3)
            #elseif os(macOS)
            Text("macOS 会同步更换 Dock 中的图标；访达中显示的应用图标仍是晴日版本。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(3)
            #endif
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.moss.opacity(0.06)))
    }

    private func relativeText(_ date: Date) -> String {
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(date) {
            day = "今天"
        } else if calendar.isDateInTomorrow(date) {
            day = "明天"
        } else {
            let month = calendar.component(.month, from: date)
            let dayOfMonth = calendar.component(.day, from: date)
            day = "\(month) 月 \(dayOfMonth) 日"
        }
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        return "\(day) \(String(format: "%02d:%02d", hour, minute))"
    }
}
