import SwiftUI

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var app
    @State private var showReaderSettings = false
    @State private var showClearCacheConfirmation = false
    @State private var showClearTranslationsConfirmation = false
    @State private var chapterCacheSize: Int64 = 0
    @State private var translationCacheSize: Int64 = 0
    @State private var isRefreshingSizes = false
    @State private var isWide = false
    @State private var availableWidth: CGFloat = 1_120

    @AppStorage("reader.fontSize") private var fontSize = 18.0
    @AppStorage("reader.lineSpacing") private var lineSpacing = 7.0
    @AppStorage("reader.typeface") private var typefaceRaw = ReaderTypeface.mincho.rawValue
    @AppStorage("reader.theme") private var themeRaw = ReaderTheme.washi.rawValue
    @AppStorage(CachePolicy.limitMBKey) private var cacheLimitMB = CachePolicy.defaultLimitMB
    @AppStorage("translation.prefetchEnabled") private var prefetchEnabled = true
    @AppStorage("translation.prefetchThresholdPages") private var prefetchThresholdPages = 3

    private var theme: ReaderTheme {
        ReaderTheme(rawValue: themeRaw) ?? .washi
    }

    private var typeface: ReaderTypeface {
        ReaderTypeface(rawValue: typefaceRaw) ?? .mincho
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if isWide {
                    wideSettings
                } else {
                    narrowSettings
                }
                colophon
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .pageBottomInset()
            .contentColumn(maxWidth: 1120)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .bambooCorner()
        .measureWideLayout(isWide: $isWide)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .navigationTitle("设置")
        .mastheadTitle("设置")
        .inlineNavigationTitle()
        .sheet(isPresented: $showReaderSettings) {
            ReaderSettingsSheet()
                .environment(app)
        }
        .confirmationDialog("清除章节缓存？", isPresented: $showClearCacheConfirmation, titleVisibility: .visible) {
            Button("清除全部章节缓存", role: .destructive) {
                Task {
                    do {
                        try await app.chapterCache.removeAll()
                        try await app.chapterCache.clearTOC()
                        try await app.chapterCache.clearMetadata()
                        app.chapterStatus.forgetAll()
                        app.showToast("章节缓存已清除", symbol: "trash")
                    } catch {
                        AppErrorReporter.shared.report(error, context: "章节缓存清理失败")
                    }
                    // A partial delete is the normal failure mode, so the sizes
                    // must be re-read either way instead of keeping stale numbers.
                    await refreshSizes()
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会同时清除自动缓存、离线固定的章节和各作品的目录缓存；不影响书架、阅读进度与译文缓存。")
        }
        .confirmationDialog("清除翻译缓存？", isPresented: $showClearTranslationsConfirmation, titleVisibility: .visible) {
            Button("清除全部译文", role: .destructive) {
                Task {
                    do {
                        try await app.translationStore.removeAll()
                        app.chapterStatus.forgetAll()
                        app.showToast("译文缓存已清除", symbol: "character.bubble")
                    } catch {
                        AppErrorReporter.shared.report(error, context: "翻译缓存清理失败")
                    }
                    await refreshSizes()
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("术语表不会被删除。下次阅读时需要重新翻译。")
        }
        .onAppear {
            Task { await refreshSizes() }
        }
    }

    private var narrowSettings: some View {
        VStack(alignment: .leading, spacing: 30) {
            readingSection
            appearanceSection
            translationSection
            storageSection
            aboutSection
        }
    }

    private var wideSettings: some View {
        let rightWidth = min(390, max(310, availableWidth * 0.36))
        return HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 30) {
                readingSection
                appearanceSection
                aboutSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 30) {
                translationSection
                storageSection
            }
            .frame(width: rightWidth, alignment: .leading)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                SealMark(size: 45)
                VStack(alignment: .leading, spacing: 3) {
                    Text("栞")
                        .font(.system(size: 30, weight: .semibold, design: .serif))
                        .foregroundStyle(Palette.ink)
                    Text("SHIORI · 小説家になろう")
                        .font(.system(size: 11, weight: .medium))
                        .tracking(1.1)
                        .foregroundStyle(Palette.inkTertiary)
                }
                Spacer()
                Text("v\(appVersion)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Text("一枚安静的书签。把阅读、译名与夜色留在同一册里。")
                .font(Typo.literary(13.5))
                .foregroundStyle(Palette.inkSecondary)
                .lineSpacing(3)
            PageRule()
        }
        .padding(.top, 4)
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        SettingsSection(title: "外观") {
            NavigationLink(value: AppRoute.appIcon) {
                AppIconSettingsRow()
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Reading

    private var readingSection: some View {
        SettingsSection(title: "阅读") {
            Button {
                showReaderSettings = true
            } label: {
                readingPreview
            }
            .buttonStyle(PressableStyle(scale: 0.992, dim: 0.92))
        }
    }

    private var readingPreview: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(
                colors: [Color.white.opacity(theme.isDark ? 0.015 : 0.10), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 7) {
                        Text("阅读设置")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.secondaryText)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    }
                    Text("静かな夜に、\n物語を。")
                        .font(typeface.swiftUIFont(size: CGFloat(fontSize) + 2))
                        .foregroundStyle(theme.text)
                        .lineSpacing(CGFloat(lineSpacing))
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Text("\(Int(fontSize)) pt")
                        Text("·")
                        Text("\(Int(lineSpacing)) pt 行距")
                        Text("·")
                        Text(theme.label)
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.secondaryText)
                }
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    Rectangle()
                        .fill(theme.accent.opacity(0.8))
                        .frame(width: 1.5, height: 32)
                    Text("栞")
                        .font(.system(size: 11, weight: .semibold, design: .serif))
                        .foregroundStyle(theme.accent.opacity(0.75))
                }
                .padding(.top, 2)
            }
            .padding(18)
        }
        .frame(height: 155)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.secondaryText.opacity(0.12), lineWidth: 0.7)
        )
    }

    // MARK: Translation

    private var translationSection: some View {
        SettingsSection(title: "翻译") {
            NavigationLink(value: AppRoute.modelSettings) {
                SettingsLine(
                    symbol: "cpu",
                    tint: Palette.moss,
                    title: "本地翻译模型",
                    subtitle: app.modelStore.model.map { "\($0.displayName) · \($0.sizeLabel)" } ?? "选择模型与量化版本",
                    badge: app.modelStore.model == nil ? "未安装" : "已安装",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
            PageRule().padding(.leading, 36)
            NavigationLink(value: AppRoute.glossary) {
                SettingsLine(
                    symbol: "character.book.closed",
                    tint: Palette.gold,
                    title: "术语表",
                    subtitle: "\(app.glossary.publicTerms.count) 条公共术语 · \(app.glossary.privateBookCount) 本私有表",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
            PageRule().padding(.leading, 36)
            NavigationLink(value: AppRoute.prefetchSettings) {
                SettingsLine(
                    symbol: "forward.frame",
                    tint: Palette.vermilion,
                    title: "预译下一话",
                    subtitle: prefetchEnabled ? "还剩 \(prefetchThresholdPages) 页时自动预译" : "已关闭，可在阅读器中手动预译",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Storage

    private var storageSection: some View {
        SettingsSection(title: "存储", trailing: {
            Menu {
                Button {
                    Task { await refreshSizes() }
                } label: {
                    Label("刷新统计", systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshingSizes)
                Button {
                    showClearTranslationsConfirmation = true
                } label: {
                    Label("清除翻译缓存", systemImage: "character.bubble")
                }
                Button(role: .destructive) {
                    showClearCacheConfirmation = true
                } label: {
                    Label("清除章节缓存", systemImage: "trash")
                }
            } label: {
                HStack(spacing: 5) {
                    if isRefreshingSizes {
                        ProgressView().controlSize(.mini)
                    }
                    Text("管理")
                }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
            }
        }) {
            HStack(spacing: 0) {
                storageMetric("章节缓存", value: isRefreshingSizes ? "—" : formattedSize(chapterCacheSize))
                Rectangle().fill(Palette.line.opacity(0.55)).frame(width: 0.6, height: 34).padding(.horizontal, 17)
                storageMetric("译文缓存", value: isRefreshingSizes ? "—" : formattedSize(translationCacheSize))
            }
            .padding(.vertical, 15)
            PageRule()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动缓存上限")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.ink)
                }
                Spacer()
                Picker("自动缓存上限", selection: $cacheLimitMB) {
                    ForEach(CachePolicy.allowedLimits, id: \.self) { value in
                        Text("\(value) MB").tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .onChange(of: cacheLimitMB) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: CachePolicy.limitMBKey)
                    Task {
                        await app.chapterCache.trimAutomaticCache()
                        await app.translationStore.trimAutomaticCache()
                        await refreshSizes()
                    }
                }
            }
            .padding(.vertical, 10)
            PageRule()
            NavigationLink(value: AppRoute.data) {
                SettingsLine(
                    symbol: "externaldrive",
                    tint: Palette.indigo,
                    title: "数据管理",
                    subtitle: "\(app.library.count) 部作品 · \(formattedSize(translationCacheSize)) 译文缓存",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func formattedSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        if bytes < 1_000 { return "\(bytes) B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func storageMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 20, weight: .medium, design: .serif))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: About

    private var aboutSection: some View {
        SettingsSection(title: "关于") {
            NavigationLink(value: AppRoute.about) {
                SettingsLine(
                    symbol: "bookmark",
                    tint: Palette.vermilion,
                    title: "关于栞",
                    subtitle: "非官方阅读器 · 版本 \(appVersion)",
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
            PageRule().padding(.leading, 36)
            Link(destination: URL(string: "https://syosetu.com/")!) {
                SettingsLine(
                    symbol: "safari",
                    tint: Palette.indigo,
                    title: "小説家になろう",
                    subtitle: "在浏览器中打开官方网站",
                    showsChevron: false
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var colophon: some View {
        VStack(spacing: 6) {
            SealMark(size: 18)
                .opacity(0.55)
            Text("作品权利归各作者所有")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func refreshSizes() async {
        isRefreshingSizes = true
        chapterCacheSize = await app.chapterCache.totalSize()
        translationCacheSize = await app.translationStore.totalSize()
        isRefreshingSizes = false
    }
}

struct SettingsSection<Content: View, Trailing: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing

    init(title: String,
         @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                Text(title)
                    .font(Typo.section(18))
                    .foregroundStyle(Palette.ink)
                Spacer()
                trailing
            }
            PageRule()
            content
        }
    }
}

extension SettingsSection where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

struct SettingsLine: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var badge: String? = nil
    var showsChevron = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let badge {
                Text(badge)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(tint.opacity(0.10)))
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary.opacity(0.45))
            }
        }
        .padding(.vertical, 12)
        .padding(.trailing, 10)
        .contentShape(Rectangle())
        .macHoverRow(cornerRadius: 10)
    }
}

// MARK: - Prefetch settings

struct PrefetchSettingsView: View {
    @AppStorage("translation.prefetchEnabled") private var prefetchEnabled = true
    @AppStorage("translation.prefetchThresholdPages") private var thresholdPages = 3
    @AppStorage("translation.prefetchPauseOnLowPower") private var pauseOnLowPower = true
    @AppStorage("translation.showPrefetchButton") private var showPrefetchButton = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                autoSection
                manualSection
                noteCard
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .pageBottomInset()
            .contentColumn(maxWidth: 680)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("预译下一话")
        .mastheadTitle("预译下一话")
        .inlineNavigationTitle()
    }

    private var autoSection: some View {
        SettingsSection(title: "自动预译") {
            Toggle("读到章末前自动预译下一话", isOn: $prefetchEnabled)
                .toggleRowStyle()
            PageRule()
            HStack {
                Text("开始时机")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Picker("开始时机", selection: $thresholdPages) {
                    ForEach([1, 2, 3, 5, 8], id: \.self) { value in
                        Text("还剩 \(value) 页").tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Palette.vermilion)
                .disabled(!prefetchEnabled)
                .opacity(prefetchEnabled ? 1 : 0.45)
            }
            .padding(.vertical, 10)
            PageRule()
            Toggle("低电量时暂停预译", isOn: $pauseOnLowPower)
                .toggleRowStyle()
        }
    }

    private var manualSection: some View {
        SettingsSection(title: "手动预译") {
            Toggle("在阅读器中显示「翻译下一话」按钮", isOn: $showPrefetchButton)
                .toggleRowStyle()
        }
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("预译如何工作", systemImage: "bolt.badge.clock")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
            Text("预译在后台提前翻译下一话并写入缓存，翻到时即可直接阅读。预译失败会静默跳过，不会影响阅读；你随时可以在阅读器中手动翻译。设备过热时预译会自动暂停。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2.5)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.moss.opacity(0.06)))
    }
}

private extension Toggle {
    func toggleRowStyle() -> some View {
        font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.ink)
            .tint(Palette.vermilion)
            .padding(.vertical, 10)
    }
}

// MARK: - Model settings

private enum ModelVariantFilter: String, CaseIterable, Identifiable {
    case all
    case installed
    case compact
    case balanced
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "全部"
        case .installed: "已安装"
        case .compact: "省空间"
        case .balanced: "均衡"
        case .high: "高精度"
        }
    }

    var tier: ModelQuantTier? {
        switch self {
        case .all, .installed: nil
        case .compact: .compact
        case .balanced: .balanced
        case .high: .high
        }
    }

    func matches(_ variant: ModelVariant, installed: Bool) -> Bool {
        switch self {
        case .all:
            true
        case .installed:
            installed
        case .compact, .balanced, .high:
            variant.tier == tier
        }
    }
}

struct ModelSettingsView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var selectedFamilyID = ModelCatalog.defaultFamilyID
    @State private var variantFilter: ModelVariantFilter = .all
    @State private var showImporter = false
    @State private var deleteCandidate: InstalledModel?
    @State private var downloadCandidate: ModelVariant?
    @State private var incompatibleCandidate: ModelVariant?
    @State private var importError: String?
    @State private var detailFamily: ModelFamily?
    @State private var deviceAssessment = DeviceAssessment.current()
    @State private var didChooseInitialFamily = false

    private let largeDownloadThreshold: Int64 = 5 * 1024 * 1024 * 1024

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                currentModelStrip
                if app.modelStore.model != nil {
                    contextControl
                }
                familyPicker
                if showsDownloadCard {
                    downloadStatusCard
                }
                if let family = selectedFamily {
                    if family.isCustom {
                        customSection
                    } else {
                        variantSection
                    }
                }
                footer
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .pageBottomInset()
            .contentColumn(maxWidth: 680)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("翻译模型")
        .mastheadTitle("翻译模型")
        #if os(iOS)
        .inlineNavigationTitle()
        #endif
        .onAppear {
            deviceAssessment = DeviceAssessment.current()
            chooseInitialFamilyIfNeeded()
        }
        .onChange(of: app.modelStore.models.count) { _, _ in
            deviceAssessment = DeviceAssessment.current()
            if variantFilter != .all, count(for: variantFilter) == 0 {
                variantFilter = .all
            }
        }
        .sheet(item: $detailFamily) { family in
            ModelFamilyDetailSheet(
                family: family,
                deviceAssessment: deviceAssessment,
                contextLength: app.translation.contextLength
            )
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.gguf],
            allowsMultipleSelection: false
        ) { result in
            Task {
                do {
                    guard let url = try result.get().first else { return }
                    try await app.modelStore.importModel(from: url)
                    // The imported file may replace the model currently held by
                    // llama.cpp. Drop the runner so the next translation loads
                    // the new bytes instead of matching the old path.
                    app.translation.unload()
                    importError = nil
                    app.modelStore.importError = nil
                    deviceAssessment = DeviceAssessment.current()
                    if let imported = app.modelStore.model, imported.familyID == nil {
                        selectedFamilyID = ModelCatalog.customFamilyID
                    }
                    app.showToast("模型已导入", symbol: "cpu")
                } catch {
                    // Dismissing the file picker is not a failure. It used to
                    // surface as a red "Cocoa 错误 3072" card.
                    if (error as NSError).domain == NSCocoaErrorDomain,
                       (error as NSError).code == NSUserCancelledError {
                        return
                    }
                    importError = error.localizedDescription
                    app.modelStore.importError = error.localizedDescription
                }
            }
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let target = deleteCandidate {
                    if app.modelStore.model?.id == target.id {
                        app.translation.unload()
                    }
                    if app.modelStore.delete(target) {
                        app.showToast("已删除 \(target.displayName)", symbol: "trash")
                    }
                    deviceAssessment = DeviceAssessment.current()
                }
                deleteCandidate = nil
            }
            Button("取消", role: .cancel) { deleteCandidate = nil }
        } message: {
            if let target = deleteCandidate {
                Text(deleteMessage(for: target))
            }
        }
        .confirmationDialog(
            downloadTitle,
            isPresented: Binding(
                get: { downloadCandidate != nil },
                set: { if !$0 { downloadCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let candidate = downloadCandidate {
                Button("下载 · \(candidate.sizeLabel)") {
                    startDownload(candidate)
                }
            }
            Button("取消", role: .cancel) { downloadCandidate = nil }
        } message: {
            if let candidate = downloadCandidate {
                Text("共 \(candidate.files.count) 个分片，约 \(candidate.sizeLabel)。建议连接 Wi-Fi；下载完成后可随时删除。")
            }
        }
        .alert(
            "这个版本不能在本机运行",
            isPresented: Binding(
                get: { incompatibleCandidate != nil },
                set: { if !$0 { incompatibleCandidate = nil } }
            )
        ) {
            Button("知道了") { incompatibleCandidate = nil }
        } message: {
            if let candidate = incompatibleCandidate {
                Text(candidate.compatibility(
                    memoryGB: deviceAssessment.memoryGB,
                    availableStorageBytes: deviceAssessment.availableStorageBytes,
                    requiresStorage: app.modelStore.installedModel(for: candidate) == nil
                ).detailText)
            }
        }
        #if DEBUG
        .task {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-modelFamilyMiniCPM") {
                selectedFamilyID = ModelCatalog.miniCPMFamilyID
            }
            if args.contains("-modelFamilyQwen") {
                selectedFamilyID = ModelCatalog.qwenFamilyID
            }
            if args.contains("-showModelDetail"),
               let family = ModelCatalog.family(id: selectedFamilyID) {
                detailFamily = family
            }
            guard args.contains("-startModelDownload") else { return }
            if args.contains("-cancelModelDownloadAfter") {
                Task {
                    try? await Task.sleep(for: .seconds(6))
                    app.modelStore.cancelDownload()
                }
            }
            await app.modelStore.downloadDefaultModel()
        }
        #endif
    }

    // MARK: Current model

    @ViewBuilder
    private var currentModelStrip: some View {
        if let model = app.modelStore.model {
            VStack(alignment: .leading, spacing: 5) {
                currentModelCard(model)
                if case .failed(let message) = app.modelStore.loadState {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.vermilion)
                        .lineSpacing(2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                } else if app.modelStore.loadState == .loading,
                          let variant = model.catalogVariant,
                          variant.runtime.lazyLoading {
                    Text("Qwen4 首次加载会从磁盘读取大量权重，可能需要数分钟。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Palette.inkTertiary)
                        .padding(.horizontal, 2)
                }
            }
        } else {
            noModelCard
        }
    }

    private func currentModelCard(_ model: InstalledModel) -> some View {
        let compatibility = model.catalogVariant.map {
            deviceAssessment.compatibility(for: $0, requiresStorage: false)
        }
        let ready = canPrewarm(model, compatibility: compatibility)

        return HStack(spacing: 10) {
            modelIcon(for: model, size: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(modelTitle(model))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                HStack(spacing: 4) {
                    Circle()
                        .fill(stateColor(for: model))
                        .frame(width: 5, height: 5)
                    Text(modelSummaryLine(model, compatibility: compatibility))
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
            }

            Spacer(minLength: 8)

            if app.modelStore.loadState == .loading {
                ProgressView().controlSize(.small)
            } else {
                Button(prewarmTitle) { prewarm() }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ready ? Palette.vermilion : Palette.inkTertiary)
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .disabled(!ready)
            }

            Menu {
                currentModelMenu(model)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .minimumHitTarget()
            .accessibilityLabel("模型操作")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface.opacity(0.52))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Palette.line.opacity(0.38), lineWidth: 0.6)
        )
    }

    private var noModelCard: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.vermilion.opacity(0.10))
                    .frame(width: 34, height: 34)
                Image(systemName: "cpu")
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(Palette.vermilion)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("尚未安装翻译模型")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("推荐 Index 2B · 1.31 GB")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 8)
            Button("安装") {
                requestDownload(ModelCatalog.defaultVariant)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)
            .minimumHitTarget()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.surface.opacity(0.52))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Palette.line.opacity(0.38), lineWidth: 0.6)
        )
    }

    private var contextControl: some View {
        HStack(spacing: 6) {
            Text("上下文长度")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkSecondary)
            Spacer(minLength: 8)
            Menu {
                ForEach(contextOptions, id: \.self) { value in
                    Button {
                        app.translation.contextLength = value
                    } label: {
                        Text((app.translation.contextLength == value ? "✓ " : "   ") + contextLabel(value))
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(contextLabel(app.translation.contextLength))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.vermilion)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Capsule().fill(Palette.vermilionSoft))
                .overlay(
                    Capsule().stroke(Palette.vermilion.opacity(0.22), lineWidth: 0.6)
                )
                .contentShape(Capsule())
                .minimumHitTarget()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(app.translation.activity.isBusy || app.modelStore.loadState == .loading)
            .accessibilityLabel("上下文长度")
        }
        .padding(.horizontal, 2)
    }

    private func contextLabel(_ value: Int) -> String {
        switch value {
        case 4096: "4K（短）"
        case 8192: "8K（标准）"
        case 16384: "16K（长文）"
        case 32768: "32K（超长）"
        default: "\(value)"
        }
    }

    @ViewBuilder
    private func currentModelMenu(_ model: InstalledModel) -> some View {
        Button("查看版本") { focusCurrentModel(model) }
    }

    private var contextOptions: [Int] {
        #if os(macOS)
        [4096, 8192, 16384, 32768]
        #else
        [4096, 8192, 16384]
        #endif
    }

    private func modelSummaryLine(_ model: InstalledModel,
                                  compatibility: ModelCompatibility?) -> String {
        if !model.isComplete {
            return "\(model.sizeLabel) · 分片不完整"
        }
        if let compatibility, !compatibility.isSupported {
            return "\(model.sizeLabel) · \(compatibility.badgeText)"
        }
        let state: String
        switch app.modelStore.loadState {
        case .ready: state = "已就绪"
        case .loading: state = "加载中"
        case .failed: state = "加载失败"
        case .idle: state = "未加载"
        }
        return "\(model.sizeLabel) · \(state)"
    }

    private func modelTitle(_ model: InstalledModel) -> String {
        if let family = model.familyID.flatMap(ModelCatalog.family(id:)) {
            return family.name
        }
        return model.displayName
    }

    private func modelIcon(for model: InstalledModel, size: CGFloat) -> some View {
        let family = model.familyID.flatMap(ModelCatalog.family(id:)) ?? ModelCatalog.customFamily
        return ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(familyTint(family).opacity(0.12))
                .frame(width: size, height: size)
            Image(systemName: familySymbol(family))
                .font(.system(size: size * 0.40, weight: .light))
                .foregroundStyle(familyTint(family))
        }
    }

    private func stateColor(for model: InstalledModel) -> Color {
        if !model.isComplete { return Palette.vermilion }
        switch app.modelStore.loadState {
        case .failed: return Palette.vermilion
        case .ready: return Palette.moss
        case .loading: return Palette.gold
        case .idle: return Palette.inkTertiary
        }
    }

    private var prewarmTitle: String {
        app.modelStore.loadState == .ready ? "重新预热" : "预热"
    }

    private func canPrewarm(_ model: InstalledModel, compatibility: ModelCompatibility?) -> Bool {
        guard model.isComplete else { return false }
        guard app.modelStore.loadState != .loading else { return false }
        guard !app.translation.activity.isBusy else { return false }
        guard let compatibility else { return true }
        return compatibility.isSupported
    }

    private func prewarm() {
        Task {
            do {
                try await app.translation.prepareModel()
                app.showToast("模型已加载", symbol: "cpu.fill")
            } catch {
                // The failure is shown through loadState on the page.
            }
        }
    }

    private func focusCurrentModel(_ model: InstalledModel) {
        selectedFamilyID = model.familyID ?? ModelCatalog.customFamilyID
        variantFilter = .installed
    }

    private func chooseInitialFamilyIfNeeded() {
        guard !didChooseInitialFamily else { return }
        if let current = app.modelStore.model {
            selectedFamilyID = current.familyID ?? ModelCatalog.customFamilyID
        } else {
            selectedFamilyID = ModelCatalog.defaultFamilyID
        }
        didChooseInitialFamily = true
    }

    // MARK: Family picker

    private var familyPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(ModelCatalog.selectableFamilies) { family in
                        familyChip(family)
                    }
                }
                .padding(.vertical, 1)
            }
            .pageScrollIndicators()
            .accessibilityLabel("模型")

            if let family = selectedFamily {
                familyHeader(family)
            }
        }
    }

    private func familyChip(_ family: ModelFamily) -> some View {
        let selected = selectedFamilyID == family.id
        let installed = app.modelStore.installedCount(for: family)

        return Button {
            guard selectedFamilyID != family.id else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                selectedFamilyID = family.id
                variantFilter = .all
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: familySymbol(family))
                    .font(.system(size: 10, weight: .regular))
                Text(family.shortName)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                if installed > 0 {
                    Circle()
                        .fill(Palette.moss)
                        .frame(width: 4, height: 4)
                }
            }
            .foregroundStyle(selected ? Palette.vermilion : Palette.inkSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(selected ? Palette.vermilionSoft : Palette.surface.opacity(0.62)))
            .overlay(
                Capsule().stroke(
                    selected ? Palette.vermilion.opacity(0.22) : Palette.line.opacity(0.50),
                    lineWidth: 0.6
                )
            )
            .contentShape(Capsule())
            .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 16)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func familyHeader(_ family: ModelFamily) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(family.name)
                    .font(Typo.bookTitle(17))
                    .foregroundStyle(Palette.ink)
                Text(familySubtitle(family))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(compatibilityShort(for: family))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(compatibilityColor(for: family))
            Button {
                detailFamily = family
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Palette.inkTertiary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .minimumHitTarget()
            .accessibilityLabel("模型详情")
        }
        .padding(.top, 1)
    }

    private func familySubtitle(_ family: ModelFamily) -> String {
        if family.isCustom {
            return "自定义 GGUF · 导入本地文件"
        }
        let recommended = ModelCatalog.recommendedVariant(
            for: family,
            memoryGB: deviceAssessment.memoryGB
        )
        if let recommended {
            return "推荐版本 · \(recommended.sizeLabel)"
        }
        return "暂无适合版本"
    }

    private func compatibilityShort(for family: ModelFamily) -> String {
        if family.isCustom { return "自定义" }
        let compatible = family.variants.filter {
            deviceAssessment.compatibility(for: $0, requiresStorage: false).isSupported
        }
        if compatible.isEmpty { return "不适合这台设备" }
        if compatible.count == family.variants.count { return "适合这台设备" }
        return "部分版本可用"
    }

    private func compatibilityColor(for family: ModelFamily) -> Color {
        if family.isCustom { return Palette.inkTertiary }
        let compatible = family.variants.filter {
            deviceAssessment.compatibility(for: $0, requiresStorage: false).isSupported
        }
        if compatible.isEmpty { return Palette.vermilion }
        if compatible.count == family.variants.count { return Palette.moss }
        return Palette.gold
    }

    // MARK: Variants

    private var variantSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PageRule()

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(availableFilters) { filter in
                        variantFilterChip(filter)
                    }
                }
                .padding(.vertical, 1)
            }
            .pageScrollIndicators()
            .accessibilityLabel("版本")

            variantList
        }
    }

    private var availableFilters: [ModelVariantFilter] {
        ModelVariantFilter.allCases.filter { filter in
            filter == .all || count(for: filter) > 0
        }
    }

    private var filteredVariants: [ModelVariant] {
        guard let family = selectedFamily, !family.isCustom else { return [] }
        let installed = installedVariantIDs
        return family.variants
            .filter { variantFilter.matches($0, installed: installed.contains($0.id)) }
            .sorted { $0.totalBytes < $1.totalBytes }
    }

    private var installedVariantIDs: Set<String> {
        Set(app.modelStore.models.compactMap { $0.isComplete ? $0.variantID : nil })
    }

    private var recommendedVariantID: String? {
        guard let family = selectedFamily, !family.isCustom else { return nil }
        return ModelCatalog.recommendedVariant(
            for: family,
            memoryGB: deviceAssessment.memoryGB
        )?.id
    }

    private func count(for filter: ModelVariantFilter) -> Int {
        guard let family = selectedFamily, !family.isCustom else { return 0 }
        let installed = installedVariantIDs
        return family.variants.filter {
            filter.matches($0, installed: installed.contains($0.id))
        }.count
    }

    private func variantFilterChip(_ filter: ModelVariantFilter) -> some View {
        let selected = variantFilter == filter
        let count = count(for: filter)
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                variantFilter = filter
            }
        } label: {
            HStack(spacing: 5) {
                Text(filter.label)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(selected ? Palette.vermilion.opacity(0.70) : Palette.inkTertiary)
            }
            .foregroundStyle(selected ? Palette.vermilion : Palette.inkSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(selected ? Palette.vermilionSoft : Color.clear))
            .overlay(
                Capsule().stroke(
                    selected ? Palette.vermilion.opacity(0.22) : Palette.line.opacity(0.50),
                    lineWidth: 0.6
                )
            )
            .contentShape(Capsule())
            .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 16)
        .accessibilityLabel("\(filter.label)，\(count) 个版本")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var variantList: some View {
        if filteredVariants.isEmpty {
            VStack(spacing: 6) {
                Text("这个筛选下没有版本")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                Text(variantFilter == .installed
                     ? "这个模型还没有安装任何版本。"
                     : "换一个精度档位，或查看全部版本。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
                Button("查看全部") {
                    withAnimation(.easeOut(duration: 0.16)) { variantFilter = .all }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.vermilion)
                .buttonStyle(.plain)
                .minimumHitTarget()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(filteredVariants.enumerated()), id: \.element.id) { index, variant in
                    if index > 0 { PageRule() }
                    variantRow(variant)
                }
            }
        }
    }

    private func variantRow(_ variant: ModelVariant) -> some View {
        let installed = app.modelStore.installedModel(for: variant)
        let isCurrent = installed != nil && app.modelStore.model?.id == installed?.id
        let isDownloadingThis = app.modelStore.downloadingVariant?.id == variant.id
            && app.modelStore.downloadState.isActive
        let compatibility = deviceAssessment.compatibility(
            for: variant,
            requiresStorage: installed == nil
        )
        let busy = app.translation.activity.isBusy || app.modelStore.loadState == .loading
        let recommended = recommendedVariantID == variant.id

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(variant.name)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.ink)
                    if recommended { modelTag("推荐", tint: Palette.gold) }
                    if isCurrent { modelTag("使用中", tint: Palette.moss) }
                    if installed != nil && !isCurrent { modelTag("已安装", tint: Palette.indigo) }
                    if variant.isMemoryTight(memoryGB: deviceAssessment.memoryGB),
                       compatibility.isSupported {
                        modelTag("内存紧张", tint: Palette.gold)
                    }
                }

                HStack(spacing: 5) {
                    Text(variant.qualityNote)
                    Text("·")
                    Text(installed?.sizeLabel ?? variant.sizeLabel)
                    if let part = variant.fileCountLabel {
                        Text("·")
                        Text(part)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)

                if !compatibility.isSupported {
                    Text(compatibility.badgeText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                } else if let installed, !installed.isComplete {
                    Text("分片不完整")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                }
            }

            Spacer(minLength: 8)

            if isDownloadingThis {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("下载中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.inkTertiary)
                }
            } else if let installed {
                HStack(spacing: 12) {
                    if isCurrent {
                        Text("当前")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Palette.moss)
                    } else if installed.isComplete, compatibility.isSupported {
                        Button("使用") { use(variant, installed) }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(busy ? Palette.inkTertiary : Palette.vermilion)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                            .disabled(busy)
                    } else {
                        Button("不可用") { incompatibleCandidate = variant }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.inkTertiary)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                    }

                    if !installed.isBundled {
                        Button("删除") { deleteCandidate = installed }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                            .disabled(busy && isCurrent)
                    }
                }
            } else if compatibility.isSupported {
                Button("下载") { requestDownload(variant) }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(app.modelStore.downloadState.isActive ? Palette.inkTertiary : Palette.vermilion)
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .disabled(app.modelStore.downloadState.isActive || app.modelStore.isImporting)
            } else {
                Button {
                    incompatibleCandidate = variant
                } label: {
                    HStack(spacing: 3) {
                        Text("不可用")
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 9, weight: .semibold))
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
                .buttonStyle(.plain)
                .minimumHitTarget()
                .help(compatibility.detailText)
            }
        }
        .padding(.vertical, 9)
    }

    private func modelTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tint.opacity(0.10)))
    }

    private func use(_ variant: ModelVariant, _ installed: InstalledModel) {
        app.modelStore.select(installed)
        Task {
            do {
                try await app.translation.prepareModel()
                app.showToast("已切换到 \(variant.name)", symbol: "cpu.fill")
            } catch {
                // The failure is shown through loadState on the page.
            }
        }
    }

    private func requestDownload(_ variant: ModelVariant) {
        guard !app.modelStore.downloadState.isActive, !app.modelStore.isImporting else { return }
        let compatibility = deviceAssessment.compatibility(for: variant, requiresStorage: true)
        guard compatibility.isSupported else {
            incompatibleCandidate = variant
            return
        }
        if variant.totalBytes >= largeDownloadThreshold {
            downloadCandidate = variant
        } else {
            startDownload(variant)
        }
    }

    private func startDownload(_ variant: ModelVariant) {
        downloadCandidate = nil
        Task {
            await app.modelStore.download(variant)
            deviceAssessment = DeviceAssessment.current()
            if app.modelStore.installedModel(for: variant) != nil {
                app.showToast("\(variant.name) 下载完成", symbol: "cpu.fill")
            }
        }
    }

    private var downloadTitle: String {
        guard let candidate = downloadCandidate,
              let family = ModelCatalog.family(id: candidate.familyID) else {
            return "下载模型？"
        }
        return "下载 \(family.name) · \(candidate.name)？"
    }

    // MARK: Download status

    private var showsDownloadCard: Bool {
        guard app.modelStore.downloadingVariant != nil else { return false }
        switch app.modelStore.downloadState {
        case .finished, .idle: return false
        default: return true
        }
    }

    private var downloadStatusCard: some View {
        Group {
            if let variant = app.modelStore.downloadingVariant,
               let family = ModelCatalog.family(id: variant.familyID) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(family.name) · \(variant.name)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 6)
                        if let progress = app.modelStore.downloadProgress {
                            Text("\(Int(progress * 100))%")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Palette.inkTertiary)
                        }
                    }

                    switch app.modelStore.downloadState {
                    case .failed(let message):
                        Text(message)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.vermilion)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("重试下载") { startDownload(variant) }
                                .buttonStyle(SecondaryButtonStyle())
                            Button("关闭") { app.modelStore.clearDownloadState() }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                                .buttonStyle(.plain)
                        }
                    case .cancelled:
                        Text("下载已取消；已经完成的分片会保留。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkSecondary)
                        HStack(spacing: 8) {
                            Button("继续下载") { startDownload(variant) }
                                .buttonStyle(SecondaryButtonStyle())
                            Button("关闭") { app.modelStore.clearDownloadState() }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                                .buttonStyle(.plain)
                        }
                    default:
                        Text(downloadStatusLine)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkSecondary)

                        if let progress = app.modelStore.downloadProgress {
                            ProgressTrack(value: progress, height: 3)
                        } else {
                            ProgressView().controlSize(.small).tint(Palette.vermilion)
                        }

                        HStack(spacing: 8) {
                            Text(downloadByteText)
                            Spacer()
                            if case .verifying = app.modelStore.downloadState {
                                Text("正在校验并安装…")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Palette.inkTertiary)
                            } else {
                                Button("取消") { app.modelStore.cancelDownload() }
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Palette.vermilion)
                                    .buttonStyle(.plain)
                            }
                        }
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Palette.surface.opacity(0.90))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Palette.line.opacity(0.45), lineWidth: 0.6)
                )
            }
        }
    }

    private var downloadStatusLine: String {
        let source = app.modelStore.downloadState.source?.label ?? "下载源"
        var parts: [String] = []
        switch app.modelStore.downloadState {
        case .preparing: parts.append("正在连接 \(source)…")
        case .downloading: parts.append("正在从 \(source) 下载")
        case .verifying: parts.append("正在校验 \(source) 的文件…")
        default: parts.append("正在准备下载…")
        }
        if let file = app.modelStore.downloadFileLabel {
            parts.append(file)
        }
        return parts.joined(separator: " · ")
    }

    private var downloadByteText: String {
        let received = ByteCountFormatter.string(
            fromByteCount: app.modelStore.downloadReceivedBytes,
            countStyle: .file
        )
        let expected = ByteCountFormatter.string(
            fromByteCount: app.modelStore.downloadExpectedBytes,
            countStyle: .file
        )
        return "\(received) / \(expected)"
    }

    // MARK: Custom models

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                Text("本地模型")
                    .font(Typo.section(16))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Button {
                    app.modelStore.refresh()
                    deviceAssessment = DeviceAssessment.current()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                }
                .buttonStyle(.plain)
            }
            PageRule()

            HStack(spacing: 8) {
                Button("从文件导入") { showImporter = true }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(app.translation.activity.isBusy || app.modelStore.downloadState.isActive)
                #if os(macOS)
                Button("打开模型文件夹") { openURL(AppFiles.models) }
                    .buttonStyle(SecondaryButtonStyle())
                #endif
            }

            Text("支持单文件 .gguf；多分片请放进模型文件夹后刷新。")
                .font(.system(size: 10))
                .foregroundStyle(Palette.inkTertiary)

            if let error = importError ?? app.modelStore.importError {
                HStack(alignment: .top, spacing: 8) {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("关闭") {
                        importError = nil
                        app.modelStore.importError = nil
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(.plain)
                }
            }

            let customModels = app.modelStore.models.filter { $0.familyID == nil }
            if customModels.isEmpty {
                Text("还没有自定义模型。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(customModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 { PageRule() }
                        customRow(model)
                    }
                }
            }
        }
    }

    private func customRow(_ model: InstalledModel) -> some View {
        let isCurrent = app.modelStore.model?.id == model.id
        let busy = app.translation.activity.isBusy || app.modelStore.loadState == .loading

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if isCurrent { modelTag("使用中", tint: Palette.moss) }
                    if !model.isComplete { modelTag("分片不完整", tint: Palette.vermilion) }
                }
                Text("\(model.sizeLabel) · \(model.isBundled ? "随应用内置" : "已保存到本机")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 8)

            HStack(spacing: 12) {
                if model.isComplete, !isCurrent {
                    Button("使用") {
                        app.modelStore.select(model)
                        Task {
                            do {
                                try await app.translation.prepareModel()
                                app.showToast("已切换模型", symbol: "cpu.fill")
                            } catch { }
                        }
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(busy ? Palette.inkTertiary : Palette.vermilion)
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .disabled(busy)
                }
                if !model.isBundled {
                    Button("删除") { deleteCandidate = model }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .buttonStyle(.plain)
                        .minimumHitTarget()
                        .disabled(busy && isCurrent)
                }
            }
        }
        .padding(.vertical, 9)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.shield")
                .font(.system(size: 9))
            Text("所有翻译都在本机完成 · 正文不会上传")
                .font(.system(size: 9.5))
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.inkTertiary)
        .padding(.top, 2)
    }

    // MARK: Helpers

    private var selectedFamily: ModelFamily? {
        ModelCatalog.family(id: selectedFamilyID)
    }

    private func familySymbol(_ family: ModelFamily) -> String {
        switch family.id {
        case ModelCatalog.miniCPMFamilyID: "text.bubble"
        case ModelCatalog.qwenFamilyID: "sparkles"
        case ModelCatalog.customFamilyID: "tray.and.arrow.down"
        default: "cpu"
        }
    }

    private func familyTint(_ family: ModelFamily) -> Color {
        switch family.id {
        case ModelCatalog.miniCPMFamilyID: Palette.indigo
        case ModelCatalog.qwenFamilyID: Palette.vermilion
        case ModelCatalog.customFamilyID: Palette.gold
        default: Palette.moss
        }
    }

    private var deleteTitle: String {
        guard let target = deleteCandidate else { return "删除模型版本？" }
        return "删除 \(target.displayName)？"
    }

    private func deleteMessage(for target: InstalledModel) -> String {
        var message = "将从本机删除 \(target.displayName)（\(target.sizeLabel)）"
        if target.isMultiPart {
            message += "，共 \(target.files.count) 个分片"
        }
        message += "；其他版本不受影响。"
        return message
    }
}

private struct ModelFamilyDetailSheet: View {
    let family: ModelFamily
    let deviceAssessment: DeviceAssessment
    let contextLength: Int

    @Environment(\.dismiss) private var dismiss
    @State private var showsTechnicalDetails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                Text(family.summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(family.notes)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)

                if !family.isCustom {
                    if availableVariants.isEmpty {
                        Text("这个模型不适合当前设备。")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.vermilion)
                            .padding(.top, 2)
                    } else {
                        performanceSection
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 24)
            .contentColumn(maxWidth: 520)
        }
        .background(PaperBackdrop())
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Palette.surface.opacity(0.88)))
                    .overlay(Circle().stroke(Palette.line.opacity(0.50), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .minimumHitTarget()
            .padding(12)
            .accessibilityLabel("关闭")
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 380)
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(family.name)
                    .font(Typo.bookTitle(19))
                    .foregroundStyle(Palette.ink)
                Text(family.badge)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 0)
        }
    }

    private var availableVariants: [ModelVariant] {
        family.variants.filter {
            deviceAssessment.compatibility(for: $0, requiresStorage: false).isSupported
        }
    }

    private var performanceSection: some View {
        let variants = availableVariants
        let estimates = variants.map { estimate(for: $0) }
        let representative = estimates.first(where: { $0.generationSampleCount > 0 })
            ?? estimates.first

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("大概要多久")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if let representative {
                    Text(representative.generationSampleCount > 0 ? "本机实测" : "初步估算")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(confidenceColor(representative.confidence))
                }
            }

            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    Text("版本")
                        .frame(width: 66, alignment: .leading)
                    Text("大小")
                        .frame(width: 72, alignment: .trailing)
                    Text("每章")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)

                ForEach(variants) { variant in
                    let estimate = estimate(for: variant)
                    HStack(spacing: 8) {
                        Text(variant.name)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 66, alignment: .leading)
                        Text(variant.sizeLabel)
                            .frame(width: 72, alignment: .trailing)
                        Text(estimate.chapterLabel)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.system(size: 9.8, design: .rounded))
                    .foregroundStyle(Palette.inkSecondary)
                }
            }

            if let representative {
                Text("首次加载 \(representative.loadLabel) · \(representative.basis)。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup(isExpanded: $showsTechnicalDetails) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(variants) { variant in
                            let estimate = estimate(for: variant)
                            HStack(spacing: 8) {
                                Text(variant.name)
                                    .frame(width: 62, alignment: .leading)
                                Text("峰值内存 \(estimate.memoryLabel)")
                                    .frame(width: 106, alignment: .leading)
                                Text("解码 \(estimate.decodeLabel)")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 9.2, design: .rounded))
                            .foregroundStyle(Palette.inkSecondary)
                        }
                        Text("误差：解码 \(representative.decodeRangeLabel)，每章 \(representative.chapterRangeLabel)。内存 = 权重 + KV + 运行时。")
                            .font(.system(size: 9))
                            .foregroundStyle(Palette.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                } label: {
                    Text("技术细节")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.paper.opacity(0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Palette.line.opacity(0.42), lineWidth: 0.5)
        )
    }

    private func estimate(for variant: ModelVariant) -> PerformanceEstimate {
        PerformanceEstimator.estimate(
            variant: variant,
            contextLength: contextLength,
            device: deviceAssessment
        )
    }

    private func confidenceColor(_ confidence: PerformanceConfidence) -> Color {
        switch confidence {
        case .measured: Palette.moss
        case .family: Palette.gold
        case .estimated: Palette.inkTertiary
        }
    }

    private var symbol: String {
        switch family.id {
        case ModelCatalog.miniCPMFamilyID: "text.bubble"
        case ModelCatalog.qwenFamilyID: "sparkles"
        case ModelCatalog.customFamilyID: "tray.and.arrow.down"
        default: "cpu"
        }
    }

    private var tint: Color {
        switch family.id {
        case ModelCatalog.miniCPMFamilyID: Palette.indigo
        case ModelCatalog.qwenFamilyID: Palette.vermilion
        case ModelCatalog.customFamilyID: Palette.gold
        default: Palette.moss
        }
    }
}

// MARK: - About

struct AboutView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                header
                statement
                colophon
                disclaimer
                openSource
                Text("Made for slow reading.")
                    .font(.system(size: 11, design: .serif))
                    .italic()
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.top, 4)
                    .padding(.bottom, 18)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .contentColumn(maxWidth: 560)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("关于")
        .mastheadTitle("关于")
        .inlineNavigationTitle()
    }

    private var header: some View {
        VStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Palette.surface)
                    .frame(width: 96, height: 96)
                    .shadow(color: .black.opacity(0.09), radius: 16, y: 8)
                SealMark(size: 58)
            }
            VStack(spacing: 4) {
                Text("栞")
                    .font(.system(size: 32, weight: .semibold, design: .serif))
                    .foregroundStyle(Palette.ink)
                Text("SHIORI · 版本 \(version)")
                    .font(.system(size: 11, weight: .medium))
                    .tracking(1.2)
                    .foregroundStyle(Palette.inkTertiary)
            }
        }
        .padding(.top, 6)
    }

    private var statement: some View {
        Text("一枚安静的书签。为 iPhone、iPad 与 Mac 设计，把连载小说的阅读、收藏与本地翻译放在同一个地方。")
            .font(Typo.literary(14))
            .foregroundStyle(Palette.inkSecondary)
            .multilineTextAlignment(.center)
            .lineSpacing(5)
            .frame(maxWidth: 440)
    }

    private var colophon: some View {
        VStack(spacing: 0) {
            PageRule()
            aboutRow("设计", value: "和纸、朱红与明朝体")
            PageRule()
            aboutRow("翻译", value: "llama.cpp 本机推理")
            PageRule()
            aboutRow("内容", value: "小説家になろう公开页面")
            PageRule()
            aboutRow("版本", value: version)
            PageRule()
        }
    }

    private func aboutRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
                .frame(width: 46, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.ink)
            Spacer()
        }
        .padding(.vertical, 11)
    }

    private var disclaimer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("声明")
                .font(Typo.section(18))
                .foregroundStyle(Palette.ink)
            PageRule()
            Text("栞与株式会社ヒナプロジェクト及小説家になろう无隶属关系。所有作品、标题、简介与正文的权利归各作者所有。请支持作者与官方平台。翻译结果由本地模型生成，可能存在误差，请以原文为准。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSecondary)
                .lineSpacing(3.5)
            Button("访问小説家になろう") {
                openURL(URL(string: "https://syosetu.com/")!)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private var openSource: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("开源与第三方组件")
                .font(Typo.section(18))
                .foregroundStyle(Palette.ink)
            PageRule()
            Text("栞使用 llama.cpp 在本机推理；可选的翻译模型采用 Apache 2.0。模型权重不随 App 分发，按需下载。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkSecondary)
                .lineSpacing(3.5)
            VStack(spacing: 0) {
                aboutRow("推理", value: "llama.cpp（MIT）")
                PageRule()
                aboutRow("模型", value: "Index / MiniCPM5 / Qwen4（Apache 2.0）")
                PageRule()
            }
            NavigationLink {
                OpenSourceLicensesView()
            } label: {
                HStack(spacing: 4) {
                    Text("查看开源许可与全文")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.vermilion)
                .minimumHitTarget()
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private var version: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

// MARK: - Open source licenses

private struct OpenSourceComponent: Identifiable {
    let name: String
    let role: String
    let license: String
    let url: URL

    var id: String { name }
}

private enum LicenseDocument: String, CaseIterable, Identifiable {
    case llamaMIT = "llama.cpp-MIT"
    case apache = "Apache-2.0"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .llamaMIT: "llama.cpp"
        case .apache: "Apache License 2.0"
        }
    }

    var licenseName: String {
        switch self {
        case .llamaMIT: "MIT"
        case .apache: "Apache 2.0"
        }
    }

    var summary: String {
        switch self {
        case .llamaMIT:
            "llama.cpp 以 MIT 许可证分发。栞通过预编译的 llama.xcframework 在本机运行它。"
        case .apache:
            "Index-Translate、MiniCPM5 与 Qwen4 的模型权重以 Apache License 2.0 分发。模型权重不随 App 安装包提供，而是在应用内按需下载。"
        }
    }

    var sourceURL: URL? {
        switch self {
        case .llamaMIT: URL(string: "https://github.com/ggml-org/llama.cpp")
        case .apache: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")
        }
    }

    var text: String? {
        LicenseResource.text(named: rawValue)
    }
}

private enum LicenseResource {
    static func text(named name: String) -> String? {
        let bundle = Bundle.main
        let candidates = [
            bundle.url(forResource: name, withExtension: "txt", subdirectory: "Licenses"),
            bundle.url(forResource: name, withExtension: "txt", subdirectory: "Resources/Licenses"),
            bundle.url(forResource: name, withExtension: "txt"),
        ]
        for case let url? in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                return text
            }
        }
        return nil
    }
}

private struct OpenSourceLicensesView: View {
    @Environment(\.openURL) private var openURL

    private let components: [OpenSourceComponent] = [
        OpenSourceComponent(
            name: "llama.cpp",
            role: "本地推理引擎",
            license: "MIT",
            url: URL(string: "https://github.com/ggml-org/llama.cpp")!
        ),
        OpenSourceComponent(
            name: "Index-Translate 2B",
            role: "可选翻译模型",
            license: "Apache 2.0",
            url: URL(string: "https://github.com/bilibili/Index-Translate")!
        ),
        OpenSourceComponent(
            name: "MiniCPM5 2B",
            role: "可选翻译模型",
            license: "Apache 2.0",
            url: URL(string: "https://huggingface.co/openbmb/MiniCPM5-2B")!
        ),
        OpenSourceComponent(
            name: "Qwen4-35B-A3B",
            role: "可选翻译模型",
            license: "Apache 2.0",
            url: URL(string: "https://huggingface.co/Qwen/Qwen4-35B-A3B")!
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("栞使用以下开源软件与模型。模型权重不随 App 安装包提供，下载后按对应许可证使用。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    PageRule()
                    ForEach(components) { component in
                        componentRow(component)
                        PageRule()
                    }
                }

                Text("许可证全文")
                    .font(Typo.section(18))
                    .foregroundStyle(Palette.ink)
                PageRule()
                VStack(spacing: 0) {
                    ForEach(LicenseDocument.allCases) { document in
                        NavigationLink {
                            LicenseTextView(document: document)
                        } label: {
                            HStack(spacing: 8) {
                                Text(document.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                Spacer()
                                Text(document.licenseName)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Palette.inkTertiary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Palette.inkTertiary)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        PageRule()
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 24)
            .contentColumn(maxWidth: 560)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle("开源许可")
        .mastheadTitle("开源许可")
        .inlineNavigationTitle()
    }

    private func componentRow(_ component: OpenSourceComponent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(component.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(component.license)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Text(component.role)
                .font(.system(size: 10))
                .foregroundStyle(Palette.inkTertiary)
            Button("查看项目") {
                openURL(component.url)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)
            .minimumHitTarget()
        }
        .padding(.vertical, 10)
    }
}

private struct LicenseTextView: View {
    let document: LicenseDocument

    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(document.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                if let sourceURL = document.sourceURL {
                    Button("查看许可证来源") {
                        openURL(sourceURL)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(.plain)
                }
                PageRule()
                if let text = document.text {
                    Text(text)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Palette.inkSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("许可全文未打包进当前构建，请通过上方来源链接查看。")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 24)
            .contentColumn(maxWidth: 560)
        }
        .pageScrollIndicators()
        .background(PaperBackdrop())
        .navigationTitle(document.title)
        .mastheadTitle(document.title)
        .inlineNavigationTitle()
    }
}
