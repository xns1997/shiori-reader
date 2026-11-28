import Foundation
import Observation

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The two illustrations the app can wear on the Home Screen or in the Dock.
enum AppIconPeriod: String, CaseIterable, Identifiable {
    case day
    case night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: "白天"
        case .night: "夜晚"
        }
    }

    /// Asset catalog image used by the in-app previews and the macOS Dock.
    var artworkName: String {
        switch self {
        case .day: "IconDay"
        case .night: "IconNight"
        }
    }

    /// Name declared in `CFBundleAlternateIcons`. `nil` means the primary icon.
    var alternateIconName: String? {
        switch self {
        case .day: nil
        case .night: "AppIconNight"
        }
    }
}

/// How the app decides which illustration to show.
enum AppIconStyle: String, CaseIterable, Identifiable {
    case automatic
    case day
    case night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "跟随时间"
        case .day: "白天"
        case .night: "夜晚"
        }
    }

    var caption: String {
        switch self {
        case .automatic:
            "清晨自动换成晴日书卷，入夜后换成月下书页。"
        case .day:
            "始终使用晴日书卷，不随天色改变。"
        case .night:
            "始终使用月下书页，不随天色改变。"
        }
    }
}

/// Keeps the launcher icon in step with the local time of day.
///
/// iOS only lets an app change its icon while it is running, so the switch is
/// applied on launch, whenever the app becomes active, and once more at the
/// next boundary while the app stays open. The system shows its own
/// confirmation each time the icon actually changes. iOS 26.1 and later cannot
/// suppress it, so the controller only asks for a change when the installed
/// icon really is out of date; older releases try to hide the alert through
/// `IconChangeSuppressor`.
@MainActor
@Observable
final class AppIconController {
    private enum Keys {
        static let style = "appearance.icon.style"
        static let dayStartHour = "appearance.icon.dayStartHour"
        static let nightStartHour = "appearance.icon.nightStartHour"
    }

    static let defaultDayStartHour = 6
    static let defaultNightStartHour = 18

    private(set) var style: AppIconStyle
    private(set) var dayStartHour: Int
    private(set) var nightStartHour: Int
    /// The artwork currently installed on the Home Screen or in the Dock.
    private(set) var appliedPeriod: AppIconPeriod = .day
    private(set) var lastErrorMessage: String?
    private(set) var isReady = false

    private let defaults: UserDefaults
    private var boundaryTask: Task<Void, Never>?
    /// The period currently being installed, so overlapping refreshes don't
    /// ask the system to change the icon twice.
    private var pendingPeriod: AppIconPeriod?
    /// Debounces repeated requests for the same period while the system icon
    /// cache catches up with the change.
    private var lastRequest: (period: AppIconPeriod, at: Date)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.style = AppIconStyle(rawValue: defaults.string(forKey: Keys.style) ?? "") ?? .automatic
        self.dayStartHour = defaults.object(forKey: Keys.dayStartHour) as? Int ?? Self.defaultDayStartHour
        self.nightStartHour = defaults.object(forKey: Keys.nightStartHour) as? Int ?? Self.defaultNightStartHour
        #if DEBUG
        applyDebugOverrides()
        #endif
    }

    // MARK: Lifecycle

    /// Binds to the installed icon and schedules the next boundary.
    func start() {
        isReady = true
        refresh()
    }

    /// Re-evaluates the target icon. Call when the app becomes active.
    func refresh() {
        syncAppliedPeriod()
        apply(targetPeriod())
        scheduleBoundary()
    }

    /// Stops the boundary timer while the app is off screen. iOS cancels icon
    /// changes requested from the background, so there the switch waits for the
    /// next activation; AppKit keeps running and can update the Dock directly.
    func suspendScheduling() {
        #if os(iOS)
        boundaryTask?.cancel()
        boundaryTask = nil
        #endif
    }

    // MARK: Settings

    func setStyle(_ newStyle: AppIconStyle) {
        guard newStyle != style else { return }
        style = newStyle
        defaults.set(newStyle.rawValue, forKey: Keys.style)
        refresh()
    }

    func setDayStartHour(_ hour: Int) {
        let clamped = min(23, max(0, hour))
        guard clamped != dayStartHour else { return }
        dayStartHour = clamped
        if nightStartHour == dayStartHour {
            nightStartHour = (dayStartHour + 12) % 24
        }
        persistHours()
        refresh()
    }

    func setNightStartHour(_ hour: Int) {
        let clamped = min(23, max(0, hour))
        guard clamped != nightStartHour else { return }
        nightStartHour = clamped
        if dayStartHour == nightStartHour {
            dayStartHour = (nightStartHour + 12) % 24
        }
        persistHours()
        refresh()
    }

    // MARK: Derived state

    var supportsAlternateIcons: Bool {
        #if os(iOS)
        UIApplication.shared.supportsAlternateIcons
        #else
        true
        #endif
    }

    /// The period the current settings ask for, independent of what is installed.
    func targetPeriod(at date: Date = Date()) -> AppIconPeriod {
        switch style {
        case .day: .day
        case .night: .night
        case .automatic: period(at: date)
        }
    }

    func period(at date: Date = Date()) -> AppIconPeriod {
        let hour = Calendar.current.component(.hour, from: date)
        guard dayStartHour != nightStartHour else { return .day }
        if dayStartHour < nightStartHour {
            return hour >= dayStartHour && hour < nightStartHour ? .day : .night
        }
        // A day window that wraps past midnight (e.g. 22:00 – 06:00).
        return hour >= dayStartHour || hour < nightStartHour ? .day : .night
    }

    /// The next moment the automatic rule changes the artwork.
    func nextChangeDate(after date: Date = Date()) -> Date? {
        guard style == .automatic, dayStartHour != nightStartHour else { return nil }
        let calendar = Calendar.current
        var candidates: [Date] = []
        for hour in Set([dayStartHour, nightStartHour]) {
            var components = DateComponents()
            components.hour = hour
            components.minute = 0
            components.second = 0
            if let next = calendar.nextDate(
                after: date,
                matching: components,
                matchingPolicy: .nextTime
            ) {
                candidates.append(next)
            }
        }
        return candidates.min()
    }

    func periodLabel(hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    /// "06:00 – 18:00" (or the wrapped form) for status lines.
    var dayWindowLabel: String {
        "\(periodLabel(hour: dayStartHour)) – \(periodLabel(hour: nightStartHour))"
    }

    // MARK: Application

    private func apply(_ period: AppIconPeriod) {
        #if os(iOS)
        applyHomeScreenIcon(period)
        #elseif os(macOS)
        applyDockIcon(period)
        #else
        appliedPeriod = period
        #endif
    }

    #if os(iOS)
    private func applyHomeScreenIcon(_ period: AppIconPeriod) {
        guard supportsAlternateIcons else {
            lastErrorMessage = "当前构建不支持更换图标。"
            return
        }
        let installed = UIApplication.shared.alternateIconName
        let desired = period.alternateIconName
        guard installed != desired else {
            appliedPeriod = period
            pendingPeriod = nil
            lastErrorMessage = nil
            return
        }
        guard pendingPeriod != period else { return }
        if let lastRequest, lastRequest.period == period,
           Date().timeIntervalSince(lastRequest.at) < 2 {
            return
        }
        lastRequest = (period, Date())
        pendingPeriod = period
        lastErrorMessage = nil
        // The system prompt shows the new artwork immediately; mirror that in
        // the UI instead of waiting for the completion handler.
        appliedPeriod = period
        IconChangeSuppressor.setAlternateIconName(desired) { error in
            let message = error?.localizedDescription
            Task { @MainActor in
                guard self.pendingPeriod == period else { return }
                self.pendingPeriod = nil
                if let message {
                    self.lastErrorMessage = "图标切换失败：\(message)"
                    self.syncAppliedPeriod()
                } else {
                    self.lastErrorMessage = nil
                    self.appliedPeriod = period
                }
            }
        }
    }

    private func syncAppliedPeriod() {
        guard supportsAlternateIcons, pendingPeriod == nil else { return }
        let installed = UIApplication.shared.alternateIconName
        appliedPeriod = installed == AppIconPeriod.night.alternateIconName ? .night : .day
    }
    #elseif os(macOS)
    private func applyDockIcon(_ period: AppIconPeriod) {
        guard let image = NSImage(named: period.artworkName) else {
            lastErrorMessage = "缺少图标资源 \(period.artworkName)。"
            return
        }
        lastErrorMessage = nil
        NSApplication.shared.applicationIconImage = image
        appliedPeriod = period
    }

    private func syncAppliedPeriod() {
        // AppKit gives no read-back API for a runtime Dock icon; the last
        // applied period is authoritative while the process is alive.
    }
    #endif

    private func scheduleBoundary() {
        boundaryTask?.cancel()
        boundaryTask = nil
        guard isReady, style == .automatic, let next = nextChangeDate() else { return }
        let delay = max(1, next.timeIntervalSinceNow + 0.5)
        boundaryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func persistHours() {
        defaults.set(dayStartHour, forKey: Keys.dayStartHour)
        defaults.set(nightStartHour, forKey: Keys.nightStartHour)
    }

    #if DEBUG
    /// Demo/testing hook: `-iconStyle night -dayStart 7 -nightStart 19`.
    private func applyDebugOverrides() {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-iconStyle"), index + 1 < arguments.count,
           let value = AppIconStyle(rawValue: arguments[index + 1]) {
            style = value
        }
        if let index = arguments.firstIndex(of: "-dayStart"), index + 1 < arguments.count,
           let value = Int(arguments[index + 1]) {
            dayStartHour = min(23, max(0, value))
        }
        if let index = arguments.firstIndex(of: "-nightStart"), index + 1 < arguments.count,
           let value = Int(arguments[index + 1]) {
            nightStartHour = min(23, max(0, value))
        }
    }
    #endif
}
