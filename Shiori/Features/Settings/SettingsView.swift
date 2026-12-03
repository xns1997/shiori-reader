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
                    subtitle: app.modelStore.model.map { "\($0.displayName) · \($0.sizeLabel)" } ?? "安装 Index-Translate 2B",
                    badge: app.modelStore.model == nil ? "未安装" : "就绪",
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

struct ModelSettingsView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var showImporter = false
    @State private var showRemoveConfirmation = false
    @State private var deleteCandidate: InstalledModel?
    @State private var importError: String?
    @State private var deviceAssessment = DeviceAssessment.current()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                modelCard
                deviceAssessmentCard
                if let model = app.modelStore.model {
                    installedCard(model)
                } else {
                    installCard
                }
                quantSection
                privacyCard
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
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
                    importError = nil
                    app.modelStore.importError = nil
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
        .confirmationDialog("移除翻译模型？", isPresented: $showRemoveConfirmation, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                app.translation.unload()
                if app.modelStore.removeImportedModel() {
                    app.showToast("模型已移除", symbol: "cpu")
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("只会删除应用内的模型文件，不会影响外部原始文件；下载的模型可以重新获取。")
        }
        .confirmationDialog(
            "删除这个量化版本？",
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
                }
                deleteCandidate = nil
            }
            Button("取消", role: .cancel) { deleteCandidate = nil }
        } message: {
            if let target = deleteCandidate {
                Text("将从本机删除 \(target.name)（\(target.sizeLabel)）；其他量化版本不受影响。")
            }
        }
        #if DEBUG
        .task {
            let args = ProcessInfo.processInfo.arguments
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

    private var deviceAssessmentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("设备评估")
                    .font(Typo.section(17))
                    .foregroundStyle(Palette.ink)
                Spacer()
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
            PageRule()
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(deviceAssessment.performanceTier.label)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text("\(deviceAssessment.memoryGB) GB 内存 · \(deviceAssessment.totalCores) 核")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.inkSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(deviceAssessment.canDownloadModel ? "可安装 Q4_K_M" : "存储不足")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(deviceAssessment.canDownloadModel ? Palette.moss : Palette.vermilion)
                    Text("可用 \(formattedStorage(deviceAssessment.availableStorageBytes))")
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 2)
            Text("建议上下文 \(deviceAssessment.recommendedContextLength) · 自动缓存 \(deviceAssessment.recommendedCacheLimitMB) MB")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
            if !deviceAssessment.canDownloadModel {
                Text("当前可用空间不足；下载需要约 \(formattedStorage(DeviceAssessment.modelDownloadBytes + DeviceAssessment.downloadHeadroomBytes))，请先清理存储。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.vermilion)
                    .lineSpacing(2)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { PageRule() }
    }

    private func formattedStorage(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Palette.vermilion.opacity(0.2), Palette.gold.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 54, height: 54)
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Palette.vermilion)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Index-Translate 2B")
                        .font(Typo.bookTitle(21))
                        .foregroundStyle(Palette.ink)
                    Text(modelCardSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                }
                Spacer()
            }

            Text("由 Bilibili Index 团队发布的多语言翻译模型。栞使用 llama.cpp 在本机运行 GGUF 权重，正文与译文不会离开设备。")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.inkSecondary)
                .lineSpacing(3)

            HStack(spacing: 8) {
                Label(modelStateLabel, systemImage: stateSymbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(stateColor)
                Spacer()
                if app.modelStore.isImporting || app.modelStore.isDownloading {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { PageRule() }
        .padding(.bottom, 2)
    }

    private var stateSymbol: String {
        if app.modelStore.model == nil { return "circle.dashed" }
        switch app.modelStore.loadState {
        case .failed: return "exclamationmark.triangle"
        case .loading: return "arrow.triangle.2.circlepath"
        case .ready: return "checkmark.seal.fill"
        case .idle: return "checkmark.circle"
        }
    }

    private var stateColor: Color {
        if app.modelStore.model == nil { return Palette.inkTertiary }
        switch app.modelStore.loadState {
        case .failed: return Palette.vermilion
        case .ready: return Palette.moss
        default: return Palette.inkSecondary
        }
    }

    private var modelStateLabel: String {
        if app.modelStore.model == nil {
            switch app.modelStore.downloadState {
            case .preparing(let source): return "正在连接\(source.label)…"
            case .downloading(let source, _, _): return "正在从\(source.label)下载…"
            case .verifying(let source): return "正在校验\(source.label)的文件…"
            case .cancelled: return "下载已取消"
            case .failed: return "下载失败"
            default: return "尚未安装模型"
            }
        }
        if app.modelStore.isImporting { return "正在导入模型…" }
        if let name = app.modelStore.model?.name, ModelQuant(fileName: name) == nil {
            return "已安装自定义模型文件"
        }
        return app.modelStore.loadState.label
    }

    private func installedCard(_ model: InstalledModel) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已安装")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.moss)
                    Text(model.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text("\(model.sizeLabel) · \(model.isBundled ? "随应用内置" : "已保存到本机")")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.inkTertiary)
                }
                Spacer()
                Circle()
                    .fill(Palette.moss)
                    .frame(width: 7, height: 7)
            }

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
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        do {
                            try await app.translation.prepareModel()
                            app.showToast("模型已加载", symbol: "cpu.fill")
                        } catch {
                            importError = error.localizedDescription
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if app.modelStore.loadState == .loading {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "bolt")
                        }
                        Text(app.modelStore.loadState == .ready ? "重新预热" : "预热模型")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(app.modelStore.loadState == .loading)

                if !model.isBundled {
                    Button("重新导入") { showImporter = true }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("移除") { showRemoveConfirmation = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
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
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { PageRule() }
        .padding(.bottom, 2)
    }

    private var modelCardSubtitle: String {
        if let model = app.modelStore.model {
            if let quant = ModelQuant(fileName: model.name) {
                return "\(quant.rawValue) · \(model.sizeLabel) · 150 种语言"
            }
            return "自定义 GGUF · \(model.sizeLabel)"
        }
        let fallback = ModelQuant.q4KM
        return "\(fallback.rawValue) · 约 \(fallback.sizeLabel) · 150 种语言"
    }

    // MARK: Quant versions

    private var quantSection: some View {
        SettingsSection(title: "量化版本") {
            VStack(spacing: 0) {
                ForEach(Array(ModelQuant.allCases.enumerated()), id: \.element) { index, quant in
                    if index > 0 { PageRule() }
                    quantRow(quant)
                }
            }
            Text("可以同时保留多个版本；「使用」决定当前翻译加载哪一份，其余随时可删。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)
                .padding(.top, 8)
        }
    }

    private func quantRow(_ quant: ModelQuant) -> some View {
        let installed = app.modelStore.installedModel(for: quant)
        let isCurrent = installed != nil && app.modelStore.model?.id == installed?.id
        let isDownloadingThis = app.modelStore.downloadState.isActive
            && app.modelStore.downloadingQuant == quant
        let busy = app.translation.activity.isBusy || app.modelStore.loadState == .loading

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(quant.rawValue)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.ink)
                    if quant.isDefault { quantTag("推荐", tint: Palette.gold) }
                    if isCurrent { quantTag("使用中", tint: Palette.moss) }
                }
                Text("\(quant.qualityNote) · \(installed?.sizeLabel ?? quant.sizeLabel)")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.inkTertiary)
            }
            Spacer(minLength: 8)

            if isDownloadingThis {
                HStack(spacing: 10) {
                    if let progress = app.modelStore.downloadState.progress {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(Palette.inkTertiary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Button("取消") { app.modelStore.cancelDownload() }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.vermilion)
                        .buttonStyle(.plain)
                }
            } else if let installed {
                HStack(spacing: 14) {
                    if !isCurrent {
                        Button("使用") { useQuant(quant, installed) }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(busy ? Palette.inkTertiary : Palette.vermilion)
                            .buttonStyle(.plain)
                            .disabled(busy)
                    }
                    if !installed.isBundled {
                        Button("删除") { deleteCandidate = installed }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .buttonStyle(.plain)
                            .disabled(busy && isCurrent)
                    }
                }
            } else {
                Button("下载") { downloadQuant(quant) }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(app.modelStore.downloadState.isActive ? Palette.inkTertiary : Palette.vermilion)
                    .buttonStyle(.plain)
                    .disabled(app.modelStore.downloadState.isActive)
            }
        }
        .padding(.vertical, 10)
    }

    private func quantTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.10)))
    }

    private func useQuant(_ quant: ModelQuant, _ installed: InstalledModel) {
        app.modelStore.select(installed)
        Task {
            do {
                try await app.translation.prepareModel()
                app.showToast("已切换到 \(quant.rawValue)", symbol: "cpu.fill")
            } catch {
                // 失败原因已通过 loadState 展示在页面上
            }
        }
    }

    private func downloadQuant(_ quant: ModelQuant) {
        Task {
            await app.modelStore.downloadQuant(quant)
            if app.modelStore.installedModel(for: quant) != nil {
                app.showToast("\(quant.rawValue) 下载完成", symbol: "cpu.fill")
            }
        }
    }

    private var installCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("安装模型")
                .font(Typo.bookTitle(18))
                .foregroundStyle(Palette.ink)
            if let error = importError ?? app.modelStore.importError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if app.modelStore.downloadState.isActive {
                downloadProgress
            } else {
                if case .failed(let message) = app.modelStore.downloadState {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.vermilion)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(downloadButtonTitle) {
                        Task {
                            await app.modelStore.downloadDefaultModel()
                            if app.modelStore.isInstalled {
                                app.showToast("模型下载完成", symbol: "cpu.fill")
                            }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())

                    Button("从文件导入") { showImporter = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }

            Text("支持后台下载；中断后再次下载会尝试从断点续传。")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.inkTertiary)

            HStack(spacing: 9) {
                Text("下载顺序")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
                Button("魔搭") { openURL(ModelDownloadSource.modelScope.pageURL) }
                Text("→")
                    .foregroundStyle(Palette.inkTertiary)
                Button("Hugging Face") { openURL(ModelDownloadSource.huggingFace.pageURL) }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.vermilion)
            .buttonStyle(.plain)

        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { PageRule() }
        .padding(.bottom, 2)
    }

    private var downloadProgress: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(app.modelStore.downloadState.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if let progress = app.modelStore.downloadState.progress {
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }

            if let progress = app.modelStore.downloadState.progress {
                ProgressTrack(value: progress, height: 3)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.vermilion)
            }

            HStack(spacing: 8) {
                if case .downloading(_, let received, let expected) = app.modelStore.downloadState {
                    Text(downloadByteText(received: received, expected: expected))
                } else {
                    Text("正在准备大文件下载…")
                }
                Spacer()
                Button("取消") {
                    app.modelStore.cancelDownload()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.vermilion)
                .buttonStyle(.plain)
            }
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(Palette.inkTertiary)
        }
        .padding(.vertical, 2)
    }

    private var downloadButtonTitle: String {
        switch app.modelStore.downloadState {
        case .failed, .cancelled: return "重新下载模型"
        default: return "下载模型 · 约 1.31 GB"
        }
    }

    private func downloadByteText(received: Int64, expected: Int64) -> String {
        let receivedText = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        guard expected > 0 else { return "已下载 \(receivedText)" }
        let expectedText = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
        return "\(receivedText) / \(expectedText)"
    }

    private var privacyCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("正文留在本机", systemImage: "lock.shield")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
            Text("翻译在本地推理。应用只会访问小説家になろう的公开作品信息，不会把阅读内容发送到服务器。模型权重由 Index 团队以 Apache 2.0 许可发布。")
                .font(.system(size: 11))
                .foregroundStyle(Palette.inkTertiary)
                .lineSpacing(2.5)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.moss.opacity(0.06)))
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
