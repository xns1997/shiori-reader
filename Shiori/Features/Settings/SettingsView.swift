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
    @State private var deviceAssessment = DeviceAssessment.current()
    @State private var didChooseInitialFamily = false

    private let largeDownloadThreshold: Int64 = 5 * 1024 * 1024 * 1024

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                pageLead
                currentModelSection
                familySelector
                if showsDownloadCard {
                    downloadStatusCard
                }
                familySummary
                if let family = selectedFamily {
                    if family.isCustom {
                        customSection
                    } else {
                        variantFilterBar
                        variantList
                    }
                }
                deviceSummary
                privacyCard
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .pageBottomInset()
            .contentColumn(maxWidth: 700)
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
            if args.contains("-modelFamilyQwen") {
                selectedFamilyID = ModelCatalog.qwenFamilyID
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

    // MARK: Page lead

    private var pageLead: some View {
        Text("先选模型，再选适合本机的版本。模型越大，译文通常越自然，但需要更多内存与存储。")
            .font(Typo.literary(13.5))
            .foregroundStyle(Palette.inkSecondary)
            .lineSpacing(3)
            .padding(.bottom, 2)
    }

    private var selectedFamily: ModelFamily? {
        ModelCatalog.family(id: selectedFamilyID)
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

    private var filteredVariants: [ModelVariant] {
        guard let family = selectedFamily, !family.isCustom else { return [] }
        let installed = installedVariantIDs
        return family.variants
            .filter { variantFilter.matches($0, installed: installed.contains($0.id)) }
            .sorted { $0.totalBytes < $1.totalBytes }
    }

    private func count(for filter: ModelVariantFilter) -> Int {
        guard let family = selectedFamily, !family.isCustom else { return 0 }
        let installed = installedVariantIDs
        return family.variants.filter {
            filter.matches($0, installed: installed.contains($0.id))
        }.count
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

    // MARK: Current model

    private var currentModelSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                Text("当前使用")
                    .font(Typo.section(18))
                    .foregroundStyle(Palette.ink)
                Spacer()
            }
            PageRule()
            if let model = app.modelStore.model {
                currentModelBody(model)
            } else {
                noModelBody
            }
        }
        .padding(.vertical, 2)
        .overlay(alignment: .bottom) { PageRule() }
    }

    @ViewBuilder
    private func currentModelBody(_ model: InstalledModel) -> some View {
        let compatibility = model.catalogVariant.map {
            deviceAssessment.compatibility(for: $0, requiresStorage: false)
        }

        HStack(alignment: .top, spacing: 12) {
            modelIcon(for: model)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                Text(modelSubtitle(model))
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    Image(systemName: stateSymbol(for: model))
                        .font(.system(size: 10, weight: .semibold))
                    Text(modelStateLabel(model))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(stateColor(for: model))
            }
            Spacer(minLength: 8)
            if app.modelStore.loadState == .loading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.top, 6)

        if let failure = loadFailureMessage {
            Text(failure)
                .font(.system(size: 11))
                .foregroundStyle(Palette.vermilion)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }

        if let compatibility, !compatibility.isSupported {
            Label(compatibility.detailText, systemImage: "exclamationmark.triangle")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.vermilion)
                .lineSpacing(2)
        }

        HStack(spacing: 8) {
            Button(prewarmTitle) { prewarm() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canPrewarm(model, compatibility: compatibility))

            Button("查看版本") { focusCurrentModel(model) }
                .buttonStyle(SecondaryButtonStyle())

            Spacer(minLength: 0)
        }

        Picker("上下文长度", selection: Binding(
            get: { app.translation.contextLength },
            set: { app.translation.contextLength = $0 }
        )) {
            Text("4096（省内存）").tag(4096)
            Text("8192（推荐）").tag(8192)
            Text("16384（长文）").tag(16384)
            #if os(macOS)
            Text("32768（桌面实验）").tag(32768)
            #endif
        }
        .font(.system(size: 11))
        .disabled(app.modelStore.loadState == .loading)

        if app.modelStore.loadState == .loading,
           let variant = model.catalogVariant,
           variant.runtime.lazyLoading {
            Text("Qwen4 首次加载会从磁盘读取约 \(variant.sizeLabel)，可能需要数分钟；加载期间不会阻塞页面。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2)
        }

        if let variant = model.catalogVariant, variant.runtime.lazyLoading {
            Text("Qwen4 建议上下文 8192；选 16384 或 32768 会明显增加内存占用。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
        }
    }

    private var noModelBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Palette.vermilion.opacity(0.10))
                        .frame(width: 46, height: 46)
                    Image(systemName: "cpu")
                        .font(.system(size: 19, weight: .light))
                        .foregroundStyle(Palette.vermilion)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("尚未安装翻译模型")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text("先选模型，再选版本。iPhone / iPad 推荐 Index-Translate 2B Q4_K_M。")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button("下载 Index \(ModelCatalog.defaultVariant.name) · \(ModelCatalog.defaultVariant.sizeLabel)") {
                    requestDownload(ModelCatalog.defaultVariant)
                }
                .buttonStyle(PrimaryButtonStyle())

                Button("从文件导入") { showImporter = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(app.modelStore.downloadState.isActive)
            }
        }
        .padding(.top, 4)
    }

    private var loadFailureMessage: String? {
        if case .failed(let message) = app.modelStore.loadState {
            return message
        }
        return nil
    }

    private func modelIcon(for model: InstalledModel) -> some View {
        let family = model.familyID.flatMap(ModelCatalog.family(id:)) ?? ModelCatalog.customFamily
        return ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(familyTint(family).opacity(0.12))
                .frame(width: 46, height: 46)
            Image(systemName: familySymbol(family))
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(familyTint(family))
        }
    }

    private func modelSubtitle(_ model: InstalledModel) -> String {
        var parts = [model.sizeLabel]
        parts.append(model.isBundled ? "随应用内置" : "已保存到本机")
        if let count = model.partCountLabel {
            parts.append(count)
        }
        return parts.joined(separator: " · ")
    }

    private func stateSymbol(for model: InstalledModel) -> String {
        if !model.isComplete { return "exclamationmark.triangle" }
        switch app.modelStore.loadState {
        case .failed: return "exclamationmark.triangle"
        case .loading: return "arrow.triangle.2.circlepath"
        case .ready: return "checkmark.seal.fill"
        case .idle: return "checkmark.circle"
        }
    }

    private func stateColor(for model: InstalledModel) -> Color {
        if !model.isComplete { return Palette.vermilion }
        switch app.modelStore.loadState {
        case .failed: return Palette.vermilion
        case .ready: return Palette.moss
        default: return Palette.inkSecondary
        }
    }

    private func modelStateLabel(_ model: InstalledModel) -> String {
        if !model.isComplete {
            return "分片不完整，无法加载"
        }
        switch app.modelStore.loadState {
        case .idle: return "尚未加载"
        case .loading: return "正在加载模型…"
        case .ready: return "模型已就绪"
        case .failed: return "加载失败"
        }
    }

    private var prewarmTitle: String {
        app.modelStore.loadState == .ready ? "重新预热" : "预热模型"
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

    // MARK: Family selector

    private var familySelector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline) {
                Text("模型")
                    .font(Typo.section(17))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text("\(app.modelStore.models.filter(\.isComplete).count) 个已安装")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
            }
            PageRule()

            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(ModelCatalog.selectableFamilies) { family in
                        familyCard(family)
                    }
                }
                .padding(.vertical, 1)
            }
            .pageScrollIndicators()
        }
    }

    private func familyCard(_ family: ModelFamily) -> some View {
        let selected = selectedFamilyID == family.id
        let installedCount = app.modelStore.installedCount(for: family)
        let isCurrent = app.modelStore.model.map { model in
            if family.isCustom {
                return model.familyID == nil
            }
            return model.familyID == family.id
        } ?? false

        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                selectedFamilyID = family.id
                if family.isCustom {
                    variantFilter = .all
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: familySymbol(family))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(familyTint(family))
                    Text(family.name)
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if installedCount > 0 {
                        Text("\(installedCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Palette.moss)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Palette.moss.opacity(0.11)))
                    }
                }

                Text(familyCardMeta(family))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                HStack(spacing: 5) {
                    if isCurrent {
                        Circle().fill(Palette.moss).frame(width: 5, height: 5)
                        Text("使用中")
                            .foregroundStyle(Palette.moss)
                    } else if installedCount > 0 {
                        Text("已安装 \(installedCount) 个版本")
                            .foregroundStyle(Palette.inkSecondary)
                    } else {
                        Text(family.isCustom ? "导入自己的模型" : "尚未安装")
                            .foregroundStyle(Palette.inkTertiary)
                    }
                }
                .font(.system(size: 10, weight: .medium))
            }
            .padding(12)
            .frame(width: 212, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? Palette.vermilionSoft : Palette.surface.opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(
                        selected ? Palette.vermilion.opacity(0.30) : Palette.line.opacity(0.55),
                        lineWidth: selected ? 0.9 : 0.6
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .macHoverRow(cornerRadius: 13)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Family summary

    @ViewBuilder
    private var familySummary: some View {
        if let family = selectedFamily {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(familyTint(family).opacity(0.11))
                            .frame(width: 46, height: 46)
                        Image(systemName: familySymbol(family))
                            .font(.system(size: 19, weight: .light))
                            .foregroundStyle(familyTint(family))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(family.name)
                            .font(Typo.bookTitle(20))
                            .foregroundStyle(Palette.ink)
                        Text("\(family.publisher) · \(family.parameterLabel)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkTertiary)
                    }
                    Spacer(minLength: 6)
                }

                Text(family.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    metaChip(family.languageLabel)
                    metaChip(family.license)
                    metaChip(family.badge)
                }

                Text(family.notes)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.inkTertiary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)

                if !family.isCustom {
                    compatibilitySummary(for: family)
                }

                HStack(spacing: 14) {
                    if let source = family.sourceURL {
                        Button("模型主页") { openURL(source) }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.vermilion)
                            .buttonStyle(.plain)
                            .macHoverRow(cornerRadius: 10)
                    }
                    if !family.isCustom, let downloadPage = family.downloadPageURL {
                        Button("GGUF 仓库") { openURL(downloadPage) }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .buttonStyle(.plain)
                            .macHoverRow(cornerRadius: 10)
                    }
                    if family.repository != nil {
                        Text("下载源：魔搭 → Hugging Face")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Palette.surface.opacity(0.58))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Palette.line.opacity(0.40), lineWidth: 0.6)
            )
        }
    }

    @ViewBuilder
    private func compatibilitySummary(for family: ModelFamily) -> some View {
        let compatible = family.variants.filter {
            deviceAssessment.compatibility(for: $0, requiresStorage: false).isSupported
        }
        let blocked = family.variants.filter {
            !deviceAssessment.compatibility(for: $0, requiresStorage: false).isSupported
        }
        let recommended = ModelCatalog.recommendedVariant(
            for: family,
            memoryGB: deviceAssessment.memoryGB
        )

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: compatible.isEmpty ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text(compatible.isEmpty
                     ? "本机无法运行这个模型"
                     : (compatible.count == family.variants.count
                        ? "本机可运行全部 \(family.variants.count) 个版本"
                        : "本机可运行 \(compatible.count) / \(family.variants.count) 个版本"))
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(compatible.isEmpty ? Palette.vermilion : Palette.moss)

            if let recommended {
                Text("推荐 \(recommended.name) · \(recommended.sizeLabel)")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Palette.inkSecondary)
            }

            if !blocked.isEmpty {
                if blocked.count == family.variants.count,
                   family.variants.allSatisfy({ $0.requirement.platforms == [.macOS] }) {
                    Text("此模型仅支持 macOS；iPhone / iPad 无法运行。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.inkTertiary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("不可用：\(blocked.map { "\($0.name)（\(deviceAssessment.compatibility(for: $0, requiresStorage: false).badgeText)）" }.joined(separator: "、"))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.inkTertiary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Palette.paper.opacity(0.75)))
            .overlay(Capsule().stroke(Palette.line.opacity(0.45), lineWidth: 0.5))
            .lineLimit(1)
    }

    // MARK: Variant filters

    private var variantFilterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline) {
                Text("版本")
                    .font(Typo.section(17))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text("\(filteredVariants.count) 个")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
            }
            PageRule()

            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(ModelVariantFilter.allCases) { filter in
                        variantFilterChip(filter)
                    }
                }
                .padding(.vertical, 1)
            }
            .pageScrollIndicators()
        }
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
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(selected ? Palette.vermilion.opacity(0.70) : Palette.inkTertiary)
            }
            .foregroundStyle(selected ? Palette.vermilion : Palette.inkSecondary)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(Capsule().fill(selected ? Palette.vermilionSoft : Color.clear))
            .overlay(
                Capsule().stroke(
                    selected ? Palette.vermilion.opacity(0.22) : Palette.line.opacity(0.55),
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

    // MARK: Variant list

    @ViewBuilder
    private var variantList: some View {
        if filteredVariants.isEmpty {
            EmptyStateView(
                symbol: "line.3.horizontal.decrease.circle",
                title: "这个筛选下没有版本",
                message: variantFilter == .installed
                    ? "这个模型还没有安装任何版本。切回“全部”下载一个。"
                    : "换一个精度档位，或查看全部版本。"
            ) {
                Button("查看全部") {
                    withAnimation(.easeOut(duration: 0.16)) { variantFilter = .all }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.top, 2)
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
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(variant.name)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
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
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)

                if !compatibility.isSupported {
                    Text(compatibility.badgeText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                } else if let installed, !installed.isComplete {
                    Text("分片不完整，无法加载；请删除后重新下载。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.vermilion)
                }
            }

            Spacer(minLength: 8)

            if isDownloadingThis {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("下载中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.inkTertiary)
                }
            } else if let installed {
                HStack(spacing: 14) {
                    if isCurrent {
                        Text("当前")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.moss)
                    } else if installed.isComplete, compatibility.isSupported {
                        Button("使用") { use(variant, installed) }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(busy ? Palette.inkTertiary : Palette.vermilion)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                            .disabled(busy)
                    } else {
                        Button("不可用") { incompatibleCandidate = variant }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.inkTertiary)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                    }

                    if !installed.isBundled {
                        Button("删除") { deleteCandidate = installed }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .buttonStyle(.plain)
                            .minimumHitTarget()
                            .disabled(busy && isCurrent)
                    }
                }
            } else if compatibility.isSupported {
                Button("下载") { requestDownload(variant) }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(app.modelStore.downloadState.isActive ? Palette.inkTertiary : Palette.vermilion)
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .disabled(app.modelStore.downloadState.isActive || app.modelStore.isImporting)
            } else {
                Button {
                    incompatibleCandidate = variant
                } label: {
                    HStack(spacing: 4) {
                        Text("不可用")
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 9, weight: .semibold))
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.inkTertiary)
                .buttonStyle(.plain)
                .minimumHitTarget()
                .help(compatibility.detailText)
            }
        }
        .padding(.vertical, 11)
    }

    private func modelTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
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
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(family.name) · \(variant.name)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 6)
                        if let progress = app.modelStore.downloadProgress {
                            Text("\(Int(progress * 100))%")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(Palette.inkTertiary)
                        }
                    }

                    switch app.modelStore.downloadState {
                    case .failed(let message):
                        Text(message)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.vermilion)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("重试下载") { startDownload(variant) }
                                .buttonStyle(SecondaryButtonStyle())
                            Button("关闭") { app.modelStore.clearDownloadState() }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                                .buttonStyle(.plain)
                        }
                    case .cancelled:
                        Text("下载已取消；已经完成的分片会保留，再次下载会接着用。")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkSecondary)
                            .lineSpacing(2)
                        HStack(spacing: 8) {
                            Button("继续下载") { startDownload(variant) }
                                .buttonStyle(SecondaryButtonStyle())
                            Button("关闭") { app.modelStore.clearDownloadState() }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                                .buttonStyle(.plain)
                        }
                    default:
                        Text(downloadStatusLine)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.inkSecondary)

                        if let progress = app.modelStore.downloadProgress {
                            ProgressTrack(value: progress, height: 3)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Palette.vermilion)
                        }

                        HStack(spacing: 8) {
                            Text(downloadByteText)
                            Spacer()
                            if case .verifying = app.modelStore.downloadState {
                                Text("正在校验并安装…")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Palette.inkTertiary)
                            } else {
                                Button("取消") { app.modelStore.cancelDownload() }
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Palette.vermilion)
                                    .buttonStyle(.plain)
                            }
                        }
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Palette.surface.opacity(0.90))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Palette.line.opacity(0.50), lineWidth: 0.6)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                Text("本地模型")
                    .font(Typo.section(17))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Button {
                    app.modelStore.refresh()
                    deviceAssessment = DeviceAssessment.current()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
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

            Text("支持单文件 GGUF。多分片模型请把全部 00001-of-0000N 分片放进模型文件夹，再点刷新。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2)

            if let error = importError ?? app.modelStore.importError {
                HStack(alignment: .top, spacing: 8) {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("关闭") {
                        importError = nil
                        app.modelStore.importError = nil
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.vermilion)
                    .buttonStyle(.plain)
                }
            }

            let customModels = app.modelStore.models.filter { $0.familyID == nil }
            if customModels.isEmpty {
                EmptyStateView(
                    symbol: "tray.and.arrow.down",
                    title: "还没有自定义模型",
                    message: "导入一个 GGUF 文件，或把分片放进模型文件夹后刷新。"
                )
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

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    if isCurrent { modelTag("使用中", tint: Palette.moss) }
                    if !model.isComplete { modelTag("分片不完整", tint: Palette.vermilion) }
                }
                Text("\(model.sizeLabel) · \(model.isBundled ? "随应用内置" : "已保存到本机")")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 8)

            HStack(spacing: 14) {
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(busy ? Palette.inkTertiary : Palette.vermilion)
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
                if !model.isBundled {
                    Button("删除") { deleteCandidate = model }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .buttonStyle(.plain)
                        .disabled(busy && isCurrent)
                }
            }
        }
        .padding(.vertical, 11)
    }

    // MARK: Device

    private var deviceSummary: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: platformSymbol)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: 22, alignment: .center)
                VStack(alignment: .leading, spacing: 3) {
                    Text("本机 · \(deviceAssessment.memoryGB) GB 内存 · \(deviceAssessment.totalCores) 核")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    Text("可用 \(formattedStorage(deviceAssessment.availableStorageBytes)) · 建议上下文 \(recommendedContextLengthLabel)")
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                }
                Spacer(minLength: 8)
                Button {
                    deviceAssessment = DeviceAssessment.current()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkTertiary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("重新评估")
            }

            if let family = selectedFamily, !family.isCustom,
               let recommended = ModelCatalog.recommendedVariant(for: family, memoryGB: deviceAssessment.memoryGB) {
                Text("本机推荐：\(recommended.name) · \(recommended.sizeLabel)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.moss)
                    .padding(.leading, 34)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { PageRule() }
    }

    private var recommendedContextLengthLabel: Int {
        if selectedFamily?.id == ModelCatalog.qwenFamilyID {
            return min(8_192, deviceAssessment.recommendedContextLength)
        }
        return deviceAssessment.recommendedContextLength
    }

    private var platformSymbol: String {
        #if os(macOS)
        "desktopcomputer"
        #else
        "ipad.and.iphone"
        #endif
    }

    private func formattedStorage(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    // MARK: Privacy

    private var privacyCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("正文留在本机", systemImage: "lock.shield")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
            Text("翻译在本地推理。模型权重按各自许可证发布：Index-Translate 2B 与 Qwen4 均为 Apache 2.0。应用只会访问小説家になろう的公开作品信息，不会把阅读内容发送到服务器。Qwen4 是通用模型，译文可能存在误差，请以原文为准。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2.5)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.moss.opacity(0.06)))
    }

    // MARK: Helpers

    private func familyCardMeta(_ family: ModelFamily) -> String {
        if family.isCustom { return "自定义 GGUF" }
        if family.id == ModelCatalog.qwenFamilyID {
            return "35B / 3B 激活 · 仅 macOS"
        }
        return "\(family.parameterLabel) · \(family.badge)"
    }

    private func familySymbol(_ family: ModelFamily) -> String {
        switch family.id {
        case ModelCatalog.qwenFamilyID: "sparkles"
        case ModelCatalog.customFamilyID: "tray.and.arrow.down"
        default: "cpu"
        }
    }

    private func familyTint(_ family: ModelFamily) -> Color {
        switch family.id {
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
            aboutRow("翻译", value: "llama.cpp · Index-Translate 2B")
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
            HStack(spacing: 18) {
                Button("访问小説家になろう") {
                    openURL(URL(string: "https://syosetu.com/")!)
                }
                Button("Index-Translate") {
                    openURL(URL(string: "https://github.com/bilibili/Index-Translate")!)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.vermilion)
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
