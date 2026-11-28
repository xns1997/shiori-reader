import Foundation
import Observation
import UniformTypeIdentifiers

struct InstalledModel: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var byteCount: Int64
    var isBundled: Bool

    var id: String { url.path }
    var displayName: String {
        name.replacingOccurrences(of: ".gguf", with: "", options: .caseInsensitive)
    }
    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

/// The Index-Translate-2B GGUF quantizations published on ModelScope and
/// Hugging Face. The raw value is the tag used in the distributed file name.
enum ModelQuant: String, CaseIterable, Identifiable, Sendable {
    case q2K = "Q2_K"
    case q3KS = "Q3_K_S"
    case q3KM = "Q3_K_M"
    case q3KL = "Q3_K_L"
    case iq4XS = "IQ4_XS"
    case q4KS = "Q4_K_S"
    case q4KM = "Q4_K_M"
    case q5KS = "Q5_K_S"
    case q5KM = "Q5_K_M"
    case q6K = "Q6_K"
    case q8 = "Q8_0"
    case f16 = "f16"

    var id: String { rawValue }

    var fileName: String { "Index-Translate-2B.\(rawValue).gguf" }

    init?(fileName: String) {
        guard fileName.hasPrefix("Index-Translate-2B."), fileName.hasSuffix(".gguf") else {
            return nil
        }
        let tag = String(fileName.dropFirst("Index-Translate-2B.".count).dropLast(".gguf".count))
        self.init(rawValue: tag)
    }

    /// Advertised download sizes; Q4_K_M is the verified exact byte count.
    var expectedBytes: Int64 {
        switch self {
        case .q2K: 990_000_000
        case .q3KS: 1_050_000_000
        case .q3KM: 1_130_000_000
        case .q3KL: 1_200_000_000
        case .iq4XS: 1_230_000_000
        case .q4KS: 1_250_000_000
        case .q4KM: 1_312_164_352
        case .q5KS: 1_420_000_000
        case .q5KM: 1_450_000_000
        case .q6K: 1_610_000_000
        case .q8: 2_080_000_000
        case .f16: 3_900_000_000
        }
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
    }

    var qualityNote: String {
        switch self {
        case .q2K: "2-bit · 质量损失大"
        case .q3KS, .q3KM, .q3KL: "3-bit · 质量损失明显"
        case .iq4XS: "4-bit · 体积小"
        case .q4KS: "4-bit · 略小略快"
        case .q4KM: "4-bit · 均衡之选"
        case .q5KS, .q5KM: "5-bit · 损失很低"
        case .q6K: "6-bit · 损失很低"
        case .q8: "8-bit · 接近无损"
        case .f16: "16-bit · 无损基线"
        }
    }

    var isDefault: Bool { self == .q4KM }
}

enum ModelLoadState: Equatable {
    case idle
    case loading
    case ready
    case failed(String)

    var label: String {
        switch self {
        case .idle: "未加载"
        case .loading: "正在加载模型…"
        case .ready: "模型已就绪"
        case .failed(let message): "加载失败：\(message)"
        }
    }

    var isReady: Bool { self == .ready }
}

@MainActor
@Observable
final class ModelStore {
    private(set) var model: InstalledModel?
    private(set) var models: [InstalledModel] = []
    private(set) var isImporting = false
    private(set) var downloadState: ModelDownloadState = .idle
    private(set) var downloadingQuant: ModelQuant?
    var importError: String?
    var loadState: ModelLoadState = .idle

    private static let selectedFileNameKey = "model.selectedFileName"
    private let supportDirectory: URL
    private var fileDownload: ModelFileDownloadTask?
    private var userCancelledDownload = false
    private var storageAbortError: Error?
    private static let downloadStorageReserve: Int64 = 256 * 1024 * 1024

    static let huggingFaceURL = URL(string: "https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF")!

    init() {
        supportDirectory = AppFiles.models
        refresh()
    }

    var isInstalled: Bool { model != nil }
    var canTranslate: Bool { model != nil }

    func refresh() {
        var installed: [InstalledModel] = []
        if let bundled = bundledModel() {
            installed.append(bundled)
        }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: supportDirectory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            files = []
            AppErrorReporter.shared.report(error, context: "模型目录读取失败")
        }
        installed += files
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .compactMap { url -> InstalledModel? in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey])
                return InstalledModel(
                    url: url,
                    name: url.lastPathComponent,
                    byteCount: Int64(values?.fileSize ?? 0),
                    isBundled: false
                )
            }
            .sorted { $0.name < $1.name }
        models = installed

        let persisted = UserDefaults.standard.string(forKey: Self.selectedFileNameKey)
        if let persisted, let match = installed.first(where: { $0.name == persisted }) {
            model = match
        } else if let match = installed.first(where: { $0.name == ModelQuant.q4KM.fileName }) {
            model = match
        } else {
            model = installed.first
        }
    }

    func installedModel(for quant: ModelQuant) -> InstalledModel? {
        models.first { $0.name == quant.fileName }
    }

    /// Points translation at another already-installed file. The engine picks
    /// it up on the next load because its path no longer matches.
    func select(_ target: InstalledModel) {
        guard models.contains(target) else { return }
        model = target
        UserDefaults.standard.set(target.name, forKey: Self.selectedFileNameKey)
        loadState = .idle
    }

    private func bundledModel() -> InstalledModel? {
        // `urls(forResourcesWithExtension:)` is a direct lookup; the previous
        // recursive enumerator walked the entire resource tree on the main actor
        // on every launch and after every model operation.
        let found = Bundle.main.urls(forResourcesWithExtension: "gguf", subdirectory: nil) ?? []
        let preferred = found.first { $0.lastPathComponent == ModelQuant.q4KM.fileName }
            ?? found.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
        guard let preferred else { return nil }
        let values = try? preferred.resourceValues(forKeys: [.fileSizeKey])
        return InstalledModel(
            url: preferred,
            name: preferred.lastPathComponent,
            byteCount: Int64(values?.fileSize ?? 0),
            isBundled: true
        )
    }

    func importModel(from url: URL) async throws {
        isImporting = true
        defer { isImporting = false }
        importError = nil
        downloadState = .idle

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard url.pathExtension.lowercased() == "gguf" else {
            throw ModelStoreError.notGGUF
        }

        let destination = supportDirectory.appendingPathComponent(url.lastPathComponent)
        let incoming = supportDirectory.appendingPathComponent(
            ".import-\(UUID().uuidString)-\(url.lastPathComponent)"
        )
        defer { try? FileManager.default.removeItem(at: incoming) }

        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: url, to: incoming)
            }.value
        } catch {
            throw ModelStoreError.copyFailed(error.localizedDescription)
        }

        do {
            try validateModelFile(at: incoming, expectedBytes: 0, minimumBytes: 1 * 1024 * 1024)
            try replaceModelFile(at: incoming, destination: destination)
        } catch {
            throw ModelStoreError.invalidModel(error.localizedDescription)
        }

        AppFiles.excludeFromBackup(destination)
        refresh()
        if let imported = models.first(where: { $0.name == url.lastPathComponent }) {
            select(imported)
        }
        loadState = .idle
    }

    @discardableResult
    func delete(_ target: InstalledModel) -> Bool {
        guard !target.isBundled else { return false }
        do {
            try FileManager.default.removeItem(at: target.url)
            if model?.id == target.id {
                UserDefaults.standard.removeObject(forKey: Self.selectedFileNameKey)
                model = nil
                downloadState = .idle
                loadState = .idle
            }
            refresh()
        } catch {
            importError = error.localizedDescription
            AppErrorReporter.shared.report(error, context: "移除模型失败")
            return false
        }
        // A delete for one quant must never clear the staging files of a
        // different download that is currently running: the transfer would then
        // fail validation and lose its resume data.
        if !downloadState.isActive {
            cleanupDownloadArtifacts()
        }
        return true
    }

    @discardableResult
    func removeImportedModel() -> Bool {
        guard let model else { return false }
        return delete(model)
    }

    var isDownloading: Bool { downloadState.isActive }

    /// Tries ModelScope first, then Hugging Face. Each source is fully restarted
    /// if the previous one fails; a user cancellation stops the fallback chain.
    /// Downloading a quant never touches other installed files.
    func downloadDefaultModel() async {
        await downloadQuant(.q4KM)
    }

    func downloadQuant(_ quant: ModelQuant) async {
        guard !downloadState.isActive else { return }
        guard !models.contains(where: { $0.name == quant.fileName }) else { return }
        downloadingQuant = quant
        defer { downloadingQuant = nil }
        userCancelledDownload = false
        storageAbortError = nil
        importError = nil

        guard hasEnoughFreeSpace(quant: quant) else {
            let available = availableCapacityBytes()
            downloadState = .failed(
                ModelDownloadError.insufficientSpace(
                    required: quant.expectedBytes,
                    available: available
                ).localizedDescription
            )
            return
        }

        var failures: [String] = []
        #if DEBUG
        let sources: [ModelDownloadSource] = ProcessInfo.processInfo.arguments.contains("-forceHuggingFaceDownload")
            ? [.huggingFace]
            : ModelDownloadSource.allCases
        #else
        let sources = ModelDownloadSource.allCases
        #endif
        for source in sources {
            if userCancelledDownload { break }
            downloadState = .preparing(source)
            let staging = stagingURL(for: source, quant: quant)
            let resume = resumeURL(for: source, quant: quant)

            // A background transfer can finish while the app is suspended.
            // If the complete staging file survived, install it instead of
            // starting the 1+ GB download again.
            if FileManager.default.fileExists(atPath: staging.path) {
                do {
                    try validateModelFile(
                        at: staging,
                        expectedBytes: quant.expectedBytes,
                        minimumBytes: 100 * 1024 * 1024
                    )
                    downloadState = .verifying(source)
                    try installDownloadedModel(from: staging, quant: quant)
                    cleanupDownloadArtifacts(quant: quant)
                    downloadState = .finished(source)
                    loadState = .idle
                    refresh()
                    return
                } catch {
                    try? FileManager.default.removeItem(at: staging)
                    try? FileManager.default.removeItem(at: resume)
                }
            }

            let task = ModelFileDownloadTask(
                destination: staging,
                resumeDataURL: resume,
                backgroundIdentifier: "app.shiori.narou.model.\(source.rawValue).\(quant.rawValue)"
            ) { [weak self] received, expected in
                Task { @MainActor [weak self] in
                    self?.handleDownloadProgress(
                        source: source,
                        received: received,
                        expected: expected
                    )
                }
            }
            fileDownload = task
            do {
                try await task.start(url: source.downloadURL(fileName: quant.fileName))
                fileDownload = nil
                if userCancelledDownload { throw CancellationError() }
                downloadState = .verifying(source)
                try validateModelFile(
                    at: staging,
                    expectedBytes: task.expectedContentLength,
                    minimumBytes: 100 * 1024 * 1024
                )
                if userCancelledDownload { throw CancellationError() }
                try installDownloadedModel(from: staging, quant: quant)
                cleanupDownloadArtifacts(quant: quant)
                downloadState = .finished(source)
                loadState = .idle
                refresh()
                return
            } catch {
                fileDownload = nil
                if let storageAbortError {
                    downloadState = .failed(storageAbortError.localizedDescription)
                    return
                }
                if userCancelledDownload || isCancellation(error) {
                    downloadState = .cancelled
                    return
                }
                failures.append("\(source.label)：\(error.localizedDescription)")
            }
        }

        if userCancelledDownload {
            downloadState = .cancelled
        } else {
            downloadState = .failed(failures.joined(separator: "\n"))
        }
    }

    private func handleDownloadProgress(source: ModelDownloadSource,
                                        received: Int64,
                                        expected: Int64) {
        guard storageAbortError == nil, !userCancelledDownload else { return }

        // URLSession writes into the app container's temp directory. Keep a
        // reserve for the remaining bytes plus system/app headroom; otherwise
        // a nearly full device can fail halfway through a 1.3 GB transfer.
        let expectedBytes = expected > 0 ? expected : (downloadingQuant?.expectedBytes ?? ModelQuant.q4KM.expectedBytes)
        let remaining = max(0, expectedBytes - received)
        let available = availableCapacityBytes()
        if available > 0, available < remaining + Self.downloadStorageReserve {
            storageAbortError = ModelDownloadError.insufficientSpace(
                required: remaining + Self.downloadStorageReserve,
                available: available
            )
            fileDownload?.cancel()
            downloadState = .failed(storageAbortError!.localizedDescription)
            return
        }

        switch downloadState {
        case .preparing(let current) where current == source:
            downloadState = .downloading(source, received: received, expected: expectedBytes)
        case .downloading(let current, _, _) where current == source:
            downloadState = .downloading(source, received: received, expected: expectedBytes)
        default:
            break
        }
    }

    func cancelDownload() {
        guard downloadState.isActive else { return }
        userCancelledDownload = true
        fileDownload?.cancel()
        fileDownload = nil
    }

    private func stagingURL(for source: ModelDownloadSource, quant: ModelQuant) -> URL {
        AppFiles.modelStaging.appendingPathComponent("\(source.rawValue)-\(quant.fileName).download")
    }

    private func resumeURL(for source: ModelDownloadSource, quant: ModelQuant) -> URL {
        stagingURL(for: source, quant: quant).appendingPathExtension("resume")
    }

    private func cleanupDownloadArtifacts(quant: ModelQuant? = nil) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: AppFiles.modelStaging,
            includingPropertiesForKeys: nil
        ) else { return }
        let names = quant.map { [$0.fileName] } ?? ModelQuant.allCases.map(\.fileName)
        for file in files where names.contains(where: { file.lastPathComponent.contains($0) }) {
            try? fm.removeItem(at: file)
        }
    }

    private func validateModelFile(at url: URL,
                                   expectedBytes: Int64,
                                   minimumBytes: Int64) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ModelDownloadError.invalidFile("文件未写入。")
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if expectedBytes > 0, size != expectedBytes {
            throw ModelDownloadError.invalidFile("文件大小不完整（\(size) / \(expectedBytes) 字节）。")
        }
        guard size >= minimumBytes else {
            throw ModelDownloadError.invalidFile("文件过小。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 4) ?? Data()
        guard magic == Data("GGUF".utf8) else {
            throw ModelDownloadError.invalidFile("缺少 GGUF 文件头。")
        }
    }

    private func installDownloadedModel(from staging: URL, quant: ModelQuant) throws {
        let destination = supportDirectory.appendingPathComponent(quant.fileName)
        do {
            try stageAndInstallModelFile(
                from: staging,
                to: destination,
                minimumBytes: 100 * 1024 * 1024,
                removeSourceAfterInstall: true
            )
            AppFiles.excludeFromBackup(destination)
        } catch {
            throw ModelDownloadError.moveFailed(error.localizedDescription)
        }
    }

    /// Copies the incoming model into a temporary file next to its destination,
    /// validates it, and only then swaps it into place. If the swap fails the
    /// previous model is restored.
    private func stageAndInstallModelFile(from source: URL,
                                          to destination: URL,
                                          minimumBytes: Int64,
                                          removeSourceAfterInstall: Bool) throws {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let incoming = directory.appendingPathComponent(
            ".\(destination.lastPathComponent).incoming-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: incoming) }

        var usedMove = false
        do {
            try FileManager.default.moveItem(at: source, to: incoming)
            usedMove = true
        } catch {
            try FileManager.default.copyItem(at: source, to: incoming)
        }

        try validateModelFile(at: incoming, expectedBytes: 0, minimumBytes: minimumBytes)
        try replaceModelFile(at: incoming, destination: destination)

        if removeSourceAfterInstall, !usedMove {
            try? FileManager.default.removeItem(at: source)
        }
    }

    private func replaceModelFile(at incoming: URL, destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        let backup = directory.appendingPathComponent(
            ".\(destination.lastPathComponent).backup-\(UUID().uuidString)"
        )
        let hadExisting = FileManager.default.fileExists(atPath: destination.path)

        if hadExisting {
            try FileManager.default.moveItem(at: destination, to: backup)
        }

        do {
            try FileManager.default.moveItem(at: incoming, to: destination)
        } catch {
            if hadExisting {
                try? FileManager.default.moveItem(at: backup, to: destination)
            }
            throw error
        }

        if hadExisting {
            try? FileManager.default.removeItem(at: backup)
        }
    }

    private func hasEnoughFreeSpace(quant: ModelQuant) -> Bool {
        let available = availableCapacityBytes()
        guard available > 0 else { return true }
        return available > quant.expectedBytes + Self.downloadStorageReserve
    }

    private func availableCapacityBytes() -> Int64 {
        let values = try? supportDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        )
        return values?.volumeAvailableCapacityForImportantUsage
            ?? values?.volumeAvailableCapacity.map(Int64.init)
            ?? 0
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    func markLoading() { loadState = .loading }
    func markReady() { loadState = .ready }
    func markFailed(_ error: Error) { loadState = .failed(error.localizedDescription) }
}

enum ModelStoreError: LocalizedError {
    case notGGUF
    case invalidModel(String)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .notGGUF: "请选择 .gguf 格式的模型文件。"
        case .invalidModel(let message): "模型文件无效：\(message)"
        case .copyFailed(let message): "导入模型失败：\(message)"
        }
    }
}

extension UTType {
    static var gguf: UTType {
        UTType(filenameExtension: "gguf") ?? .data
    }
}
