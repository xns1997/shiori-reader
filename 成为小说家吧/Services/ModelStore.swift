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
    private(set) var isImporting = false
    private(set) var downloadState: ModelDownloadState = .idle
    var importError: String?
    var loadState: ModelLoadState = .idle

    let preferredName = "Index-Translate-2B.Q4_K_M.gguf"
    private let supportDirectory: URL
    private var fileDownload: ModelFileDownloadTask?
    private var userCancelledDownload = false
    private var storageAbortError: Error?
    private static let downloadStorageReserve: Int64 = 256 * 1024 * 1024

    static let huggingFaceURL = URL(string: "https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF")!
    static let expectedDownloadBytes: Int64 = 1_312_164_352

    init() {
        supportDirectory = AppFiles.models
        refresh()
    }

    var isInstalled: Bool { model != nil }
    var canTranslate: Bool { model != nil }

    func refresh() {
        if let bundled = bundledModel() {
            model = bundled
            return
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
        let models = files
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
            .sorted {
                if $0.name == preferredName { return true }
                if $1.name == preferredName { return false }
                return $0.name < $1.name
            }
        model = models.first
    }

    private func bundledModel() -> InstalledModel? {
        guard let resourceURL = Bundle.main.resourceURL,
              let enumerator = FileManager.default.enumerator(
                at: resourceURL,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else { return nil }

        var found: [URL] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "gguf" {
            found.append(url)
            if found.count >= 8 { break }
        }
        let preferred = found.first { $0.lastPathComponent == preferredName } ?? found.first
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
        loadState = .idle
    }

    @discardableResult
    func removeImportedModel() -> Bool {
        guard let model, !model.isBundled else { return false }
        do {
            try FileManager.default.removeItem(at: model.url)
            self.model = nil
            downloadState = .idle
            loadState = .idle
            refresh()
        } catch {
            importError = error.localizedDescription
            AppErrorReporter.shared.report(error, context: "移除模型失败")
            return false
        }
        cleanupDownloadArtifacts()
        return true
    }

    var isDownloading: Bool { downloadState.isActive }

    /// Tries ModelScope first, then Hugging Face. Each source is fully restarted
    /// if the previous one fails; a user cancellation stops the fallback chain.
    func downloadDefaultModel() async {
        guard model?.name != preferredName, !downloadState.isActive else { return }
        userCancelledDownload = false
        storageAbortError = nil
        importError = nil

        guard hasEnoughFreeSpace() else {
            let available = availableCapacityBytes()
            downloadState = .failed(
                ModelDownloadError.insufficientSpace(
                    required: Self.expectedDownloadBytes,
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
            let staging = stagingURL(for: source)
            let resume = resumeURL(for: source)

            // A background transfer can finish while the app is suspended.
            // If the complete staging file survived, install it instead of
            // starting the 1.3 GB download again.
            if FileManager.default.fileExists(atPath: staging.path) {
                do {
                    try validateModelFile(
                        at: staging,
                        expectedBytes: Self.expectedDownloadBytes,
                        minimumBytes: 100 * 1024 * 1024
                    )
                    downloadState = .verifying(source)
                    try installDownloadedModel(from: staging)
                    cleanupDownloadArtifacts()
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
                backgroundIdentifier: "app.shiori.narou.model.\(source.rawValue)"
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
                try await task.start(url: source.downloadURL)
                fileDownload = nil
                if userCancelledDownload { throw CancellationError() }
                downloadState = .verifying(source)
                try validateModelFile(
                    at: staging,
                    expectedBytes: task.expectedContentLength,
                    minimumBytes: 100 * 1024 * 1024
                )
                if userCancelledDownload { throw CancellationError() }
                try installDownloadedModel(from: staging)
                cleanupDownloadArtifacts()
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
        let expectedBytes = expected > 0 ? expected : Self.expectedDownloadBytes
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

    private func stagingURL(for source: ModelDownloadSource) -> URL {
        AppFiles.modelStaging.appendingPathComponent("\(source.rawValue)-\(preferredName).download")
    }

    private func resumeURL(for source: ModelDownloadSource) -> URL {
        stagingURL(for: source).appendingPathExtension("resume")
    }

    private func cleanupDownloadArtifacts() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: AppFiles.modelStaging,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files where file.lastPathComponent.contains(preferredName) {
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

    private func installDownloadedModel(from staging: URL) throws {
        let destination = supportDirectory.appendingPathComponent(preferredName)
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

    private func hasEnoughFreeSpace() -> Bool {
        let available = availableCapacityBytes()
        guard available > 0 else { return true }
        return available > Self.expectedDownloadBytes + Self.downloadStorageReserve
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
