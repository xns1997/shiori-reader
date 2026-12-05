import Foundation
import Observation
import UniformTypeIdentifiers

struct InstalledModel: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var byteCount: Int64
    var isBundled: Bool
    var files: [URL]
    var familyID: String?
    var variantID: String?
    var expectedPartCount: Int?
    var isComplete: Bool

    var id: String { variantID ?? url.path }

    var displayName: String {
        if let variant = catalogVariant,
           let family = ModelCatalog.family(id: variant.familyID) {
            return "\(family.name) · \(variant.name)"
        }
        return Self.cleanDisplayName(name)
    }

    var catalogVariant: ModelVariant? {
        ModelCatalog.variant(id: variantID)
    }

    /// Catalog entries carry their own prompt/sampling profile. A manually
    /// imported Qwen4 file has no catalog entry, so recognize it by name and
    /// still use the correct template and lazy-loading options.
    var runtime: ModelRuntime {
        if let variant = catalogVariant {
            return variant.runtime
        }
        if name.localizedCaseInsensitiveContains("qwen4") {
            return .qwen4
        }
        if name.localizedCaseInsensitiveContains("minicpm5") {
            return .miniCPM5
        }
        return .chatMLGreedy
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    var isMultiPart: Bool { files.count > 1 }

    var partCountLabel: String? {
        guard isMultiPart else { return nil }
        if let expectedPartCount, expectedPartCount != files.count {
            return "\(files.count) / \(expectedPartCount) 个分片"
        }
        return "\(files.count) 个分片"
    }

    static func cleanDisplayName(_ fileName: String) -> String {
        var value = fileName
        if value.lowercased().hasSuffix(".gguf") {
            value.removeLast(5)
        }
        if let range = value.range(of: #"-\d{5}-of-\d{5}$"#, options: .regularExpression) {
            value.removeSubrange(range)
        }
        return value.isEmpty ? fileName : value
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
    private(set) var models: [InstalledModel] = []
    private(set) var isImporting = false
    private(set) var downloadState: ModelDownloadState = .idle
    private(set) var downloadingVariant: ModelVariant?
    private(set) var downloadingFileIndex = 0
    private(set) var downloadingFileCount = 0
    var importError: String?
    var loadState: ModelLoadState = .idle

    private static let selectedModelIDKey = "model.selectedModelID"
    private static let legacySelectedFileNameKey = "model.selectedFileName"
    private static let downloadStorageReserve: Int64 = 512 * 1024 * 1024
    private static let splitPattern = #"^(.*)-(\d{5})-of-(\d{5})\.gguf$"#

    private let supportDirectory: URL
    private var fileDownload: ModelFileDownloadTask?
    private var userCancelledDownload = false
    private var storageAbortError: Error?

    init() {
        supportDirectory = AppFiles.models
        cleanupLegacyStaging()
        refresh()
    }

    var isInstalled: Bool { model != nil }

    var downloadProgress: Double? {
        guard let variant = downloadingVariant, variant.totalBytes > 0 else {
            return downloadState.progress
        }
        switch downloadState {
        case .downloading(_, let received, _):
            let completed = completedBytes(before: downloadingFileIndex, in: variant)
            return min(1, max(0, Double(completed + received) / Double(variant.totalBytes)))
        case .verifying:
            return 1
        default:
            return nil
        }
    }

    var downloadReceivedBytes: Int64 {
        guard let variant = downloadingVariant else { return 0 }
        let completed = completedBytes(before: downloadingFileIndex, in: variant)
        if case .downloading(_, let received, _) = downloadState {
            return min(variant.totalBytes, completed + received)
        }
        if case .verifying = downloadState {
            return variant.totalBytes
        }
        return min(variant.totalBytes, completed)
    }

    var downloadExpectedBytes: Int64 {
        downloadingVariant?.totalBytes ?? 0
    }

    var downloadFileLabel: String? {
        guard downloadingFileCount > 1 else { return nil }
        return "第 \(min(downloadingFileIndex + 1, downloadingFileCount)) / \(downloadingFileCount) 个分片"
    }

    // MARK: Installed models

    func refresh() {
        cleanupInterruptedInstalls()
        var installed: [InstalledModel] = []
        var consumed = Set<String>()

        if let bundled = bundledModel() {
            installed.append(bundled)
            consumed.formUnion(bundled.files.map(\.lastPathComponent))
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

        let ggufFiles = files.filter { $0.pathExtension.lowercased() == "gguf" }
        let byName = Dictionary(uniqueKeysWithValues: ggufFiles.map { ($0.lastPathComponent, $0) })

        for family in ModelCatalog.families {
            for variant in family.variants {
                let expectedNames = variant.files.map(\.name)
                guard expectedNames.allSatisfy({ byName[$0] != nil }) else { continue }
                if installed.contains(where: { $0.variantID == variant.id }) {
                    // A bundled copy wins; ignore a duplicate download so the
                    // list does not show the same version twice.
                    consumed.formUnion(expectedNames)
                    continue
                }
                let urls = expectedNames.compactMap { byName[$0] }
                installed.append(InstalledModel(
                    url: urls[0],
                    name: urls[0].lastPathComponent,
                    byteCount: urls.reduce(0) { $0 + fileSize($1) },
                    isBundled: false,
                    files: urls,
                    familyID: family.id,
                    variantID: variant.id,
                    expectedPartCount: expectedNames.count,
                    isComplete: true
                ))
                consumed.formUnion(expectedNames)
            }
        }

        let remaining = ggufFiles.filter { !consumed.contains($0.lastPathComponent) }
        let grouped = groupSplitFiles(remaining)
        var handled = Set<String>()

        for group in grouped {
            let complete = group.files.count == group.total
            let sorted = group.files.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let primary = sorted.first else { continue }
            installed.append(InstalledModel(
                url: primary,
                name: primary.lastPathComponent,
                byteCount: sorted.reduce(0) { $0 + fileSize($1) },
                isBundled: false,
                files: sorted,
                familyID: nil,
                variantID: nil,
                expectedPartCount: group.total,
                isComplete: complete
            ))
            handled.formUnion(sorted.map(\.lastPathComponent))
        }

        for file in remaining where !handled.contains(file.lastPathComponent) {
            installed.append(InstalledModel(
                url: file,
                name: file.lastPathComponent,
                byteCount: fileSize(file),
                isBundled: false,
                files: [file],
                familyID: nil,
                variantID: nil,
                expectedPartCount: nil,
                isComplete: true
            ))
        }

        models = installed.sorted {
            if $0.isBundled != $1.isBundled { return $0.isBundled }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }

        restoreSelection()
    }

    func installedModel(for variant: ModelVariant) -> InstalledModel? {
        models.first { $0.variantID == variant.id && $0.isComplete }
    }

    func installedCount(for family: ModelFamily) -> Int {
        if family.isCustom {
            return models.filter { $0.familyID == nil && $0.isComplete }.count
        }
        return models.filter { $0.familyID == family.id && $0.isComplete }.count
    }

    /// Points translation at another already-installed file. The engine picks
    /// it up on the next load because its path no longer matches.
    func select(_ target: InstalledModel) {
        guard models.contains(target), target.isComplete else { return }
        model = target
        UserDefaults.standard.set(target.id, forKey: Self.selectedModelIDKey)
        UserDefaults.standard.set(target.name, forKey: Self.legacySelectedFileNameKey)
        loadState = .idle
    }

    private func restoreSelection() {
        let persistedID = UserDefaults.standard.string(forKey: Self.selectedModelIDKey)
        let legacyName = UserDefaults.standard.string(forKey: Self.legacySelectedFileNameKey)

        let selected = models.first { $0.id == persistedID }
            ?? models.first { model in
                guard let legacyName else { return false }
                return model.name == legacyName
                    || model.files.contains { $0.lastPathComponent == legacyName }
            }
            ?? models.first { $0.variantID == ModelCatalog.defaultVariant.id && $0.isComplete }
            ?? models.first { $0.isComplete }

        model = selected
        if let selected {
            UserDefaults.standard.set(selected.id, forKey: Self.selectedModelIDKey)
            UserDefaults.standard.set(selected.name, forKey: Self.legacySelectedFileNameKey)
        }
    }

    /// A crash during the final move can leave hidden transaction directories
    /// in the model folder. `install` is synchronous on the main actor, so any
    /// transaction seen here is stale. Restore backups rather than deleting
    /// them: a 27+ GB model should not disappear because a move was interrupted.
    private func cleanupInterruptedInstalls() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: supportDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(".incoming-") {
                try? fm.removeItem(at: entry)
                continue
            }
            let isBackup = name.hasPrefix(".backup-")
                || (name.hasPrefix(".") && name.contains(".backup-"))
            guard isBackup else { continue }

            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                if let parts = try? fm.contentsOfDirectory(
                    at: entry,
                    includingPropertiesForKeys: nil
                ) {
                    let ggufParts = parts.filter { $0.pathExtension.lowercased() == "gguf" }
                    let destinationExists = ggufParts.allSatisfy {
                        fm.fileExists(atPath: supportDirectory
                            .appendingPathComponent($0.lastPathComponent).path)
                    }
                    if destinationExists {
                        // The new variant finished installing; the backup is
                        // only waiting for cleanup.
                        try? fm.removeItem(at: entry)
                    } else {
                        // A partial new set is inconsistent; restore the old
                        // complete set instead.
                        for part in ggufParts {
                            let destination = supportDirectory.appendingPathComponent(part.lastPathComponent)
                            try? fm.removeItem(at: destination)
                            try? fm.moveItem(at: part, to: destination)
                        }
                        try? fm.removeItem(at: entry)
                    }
                }
            } else if let marker = name.range(of: ".backup-") {
                // Import backup: .<original>.backup-<uuid>
                let original = String(name[name.index(after: name.startIndex)..<marker.lowerBound])
                guard !original.isEmpty else { continue }
                let destination = supportDirectory.appendingPathComponent(original)
                if fm.fileExists(atPath: destination.path) {
                    try? fm.removeItem(at: entry)
                } else {
                    try? fm.moveItem(at: entry, to: destination)
                }
            }
        }
    }

    private func bundledModel() -> InstalledModel? {
        // `urls(forResourcesWithExtension:)` is a direct lookup; the previous
        // recursive enumerator walked the entire resource tree on the main actor
        // on every launch and after every model operation.
        let found = Bundle.main.urls(forResourcesWithExtension: "gguf", subdirectory: nil) ?? []
        let preferred = found.first { $0.lastPathComponent == ModelQuant.q4KM.fileName }
            ?? found.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
        guard let preferred else { return nil }

        let variant = ModelCatalog.variant(primaryFileName: preferred.lastPathComponent)
        return InstalledModel(
            url: preferred,
            name: preferred.lastPathComponent,
            byteCount: fileSize(preferred),
            isBundled: true,
            files: [preferred],
            familyID: variant?.familyID,
            variantID: variant?.id,
            expectedPartCount: variant?.files.count ?? 1,
            isComplete: true
        )
    }

    // MARK: Import

    func importModel(from url: URL) async throws {
        guard !downloadState.isActive else {
            throw ModelStoreError.busy
        }
        isImporting = true
        defer { isImporting = false }
        importError = nil
        clearDownloadState()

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
        if let imported = models.first(where: { installed in
            installed.files.contains { $0.lastPathComponent == url.lastPathComponent }
        }), imported.isComplete {
            select(imported)
        }
        loadState = .idle
    }

    // MARK: Delete

    @discardableResult
    func delete(_ target: InstalledModel) -> Bool {
        guard !target.isBundled else { return false }
        let fm = FileManager.default
        var failure: Error?
        for file in target.files {
            do {
                try fm.removeItem(at: file)
            } catch {
                failure = error
            }
        }
        if let failure {
            importError = failure.localizedDescription
            AppErrorReporter.shared.report(failure, context: "移除模型失败")
            refresh()
            return false
        }

        if model?.id == target.id {
            UserDefaults.standard.removeObject(forKey: Self.selectedModelIDKey)
            UserDefaults.standard.removeObject(forKey: Self.legacySelectedFileNameKey)
            model = nil
            clearDownloadState()
            loadState = .idle
        }
        if let variantID = target.variantID,
           downloadingVariant?.id == variantID,
           !downloadState.isActive {
            clearDownloadState()
        }
        refresh()
        if !downloadState.isActive {
            cleanupDownloadArtifacts(variantID: target.variantID)
        }
        return true
    }

    @discardableResult
    func removeImportedModel() -> Bool {
        guard let model else { return false }
        return delete(model)
    }

    // MARK: Download

    /// Tries ModelScope first, then Hugging Face. Each source can reuse parts
    /// that already finished, so a fallback does not restart a 25+ GB download.
    func downloadDefaultModel() async {
        await download(ModelCatalog.defaultVariant)
    }

    func download(_ variant: ModelVariant) async {
        guard !downloadState.isActive, !isImporting else { return }
        guard installedModel(for: variant) == nil else { return }

        downloadingVariant = variant
        downloadingFileIndex = 0
        downloadingFileCount = variant.files.count
        userCancelledDownload = false
        storageAbortError = nil
        importError = nil

        let assessment = DeviceAssessment.current(storageURL: supportDirectory)
        let compatibility = variant.compatibility(
            memoryGB: assessment.memoryGB,
            availableStorageBytes: assessment.availableStorageBytes,
            requiresStorage: true
        )
        guard compatibility.isSupported else {
            downloadState = .failed(compatibility.detailText)
            return
        }

        guard hasEnoughFreeSpace(for: variant) else {
            let available = availableCapacityBytes()
            downloadState = .failed(
                ModelDownloadError.insufficientSpace(
                    required: requiredDownloadBytes(for: variant),
                    available: available
                ).localizedDescription
            )
            return
        }

        guard let repository = ModelCatalog.family(id: variant.familyID)?.repository else {
            downloadState = .failed("这个模型没有配置下载源。")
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
            do {
                try await downloadFiles(
                    for: variant,
                    repository: repository,
                    source: source
                )
                if userCancelledDownload { throw CancellationError() }
                downloadState = .verifying(source)
                try install(variant: variant, from: stagingDirectory(for: variant))
                cleanupDownloadArtifacts(variantID: variant.id)
                downloadState = .finished(source)
                loadState = .idle
                refresh()
                if model == nil, let installed = installedModel(for: variant) {
                    select(installed)
                }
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

    private func downloadFiles(for variant: ModelVariant,
                               repository: String,
                               source: ModelDownloadSource) async throws {
        let staging = stagingDirectory(for: variant)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        for (index, file) in variant.files.enumerated() {
            if userCancelledDownload { throw CancellationError() }
            downloadingFileIndex = index
            downloadingFileCount = variant.files.count
            downloadState = .preparing(source)

            let destination = staging.appendingPathComponent(file.name)
            if isCompleteFile(at: destination, expectedBytes: file.byteCount) {
                continue
            }
            // A partial file is not useful to URLSession's download task; the
            // resume blob carries the offset. Remove the stub so the finished
            // temp file can be moved into place.
            try? FileManager.default.removeItem(at: destination)

            let resume = staging.appendingPathComponent("\(file.name).\(source.rawValue).resume")
            let task = ModelFileDownloadTask(
                destination: destination,
                resumeDataURL: resume,
                backgroundIdentifier: "app.shiori.narou.model.\(variant.id).\(index)"
            ) { [weak self] received, expected in
                Task { @MainActor [weak self] in
                    self?.handleDownloadProgress(
                        source: source,
                        received: received,
                        expected: expected,
                        fallbackExpected: file.byteCount
                    )
                }
            }
            fileDownload = task
            do {
                try await task.start(
                    url: source.downloadURL(repository: repository, fileName: file.name)
                )
            } catch {
                fileDownload = nil
                if userCancelledDownload { throw CancellationError() }
                throw error
            }
            fileDownload = nil
            if userCancelledDownload { throw CancellationError() }

            downloadState = .verifying(source)
            let expected = file.byteCount > 0 ? file.byteCount : task.expectedContentLength
            try validateModelFile(
                at: destination,
                expectedBytes: expected,
                minimumBytes: min(file.byteCount, 1 * 1024 * 1024)
            )
        }
    }

    private func handleDownloadProgress(source: ModelDownloadSource,
                                        received: Int64,
                                        expected: Int64,
                                        fallbackExpected: Int64) {
        guard storageAbortError == nil, !userCancelledDownload else { return }

        // URLSession writes into the app container's cache. Keep a reserve for
        // the current file plus system/app headroom; otherwise a nearly full
        // device can fail halfway through a multi-gigabyte transfer.
        let expectedBytes = expected > 0 ? expected : fallbackExpected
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

    func clearDownloadState() {
        guard !downloadState.isActive else { return }
        downloadState = .idle
        downloadingVariant = nil
        downloadingFileIndex = 0
        downloadingFileCount = 0
        userCancelledDownload = false
        storageAbortError = nil
    }

    /// Older builds staged flat `<source>-<file>.download` files. The current
    /// layout is per-variant directories, so these are stale after an update.
    private func cleanupLegacyStaging() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: AppFiles.modelStaging,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("modelScope-") || name.hasPrefix("huggingFace-") else { continue }
            try? fm.removeItem(at: file)
        }
    }

    private func stagingDirectory(for variant: ModelVariant) -> URL {
        AppFiles.modelStaging.appendingPathComponent(variant.id, isDirectory: true)
    }

    private func cleanupDownloadArtifacts(variantID: String?) {
        guard let variantID else { return }
        let directory = AppFiles.modelStaging.appendingPathComponent(variantID, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Install

    private func install(variant: ModelVariant, from staging: URL) throws {
        let fm = FileManager.default
        let incoming = supportDirectory.appendingPathComponent(
            ".incoming-\(variant.id)-\(UUID().uuidString)",
            isDirectory: true
        )
        let backup = supportDirectory.appendingPathComponent(
            ".backup-\(variant.id)-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: incoming) }

        var movedFromStaging: [(source: URL, incoming: URL)] = []
        var hadExisting = false
        var installedFiles: [URL] = []

        do {
            for file in variant.files {
                let source = staging.appendingPathComponent(file.name)
                try validateModelFile(
                    at: source,
                    expectedBytes: file.byteCount,
                    minimumBytes: 1 * 1024 * 1024
                )
                let target = incoming.appendingPathComponent(file.name)
                try fm.moveItem(at: source, to: target)
                movedFromStaging.append((source, target))
            }

            for file in variant.files {
                let destination = supportDirectory.appendingPathComponent(file.name)
                guard fm.fileExists(atPath: destination.path) else { continue }
                if !hadExisting {
                    try fm.createDirectory(at: backup, withIntermediateDirectories: true)
                    hadExisting = true
                }
                try fm.moveItem(
                    at: destination,
                    to: backup.appendingPathComponent(file.name)
                )
            }

            for file in variant.files {
                let source = incoming.appendingPathComponent(file.name)
                let destination = supportDirectory.appendingPathComponent(file.name)
                try fm.moveItem(at: source, to: destination)
                installedFiles.append(destination)
            }

            if hadExisting {
                try? fm.removeItem(at: backup)
            }
            for destination in installedFiles {
                AppFiles.excludeFromBackup(destination)
            }
        } catch {
            for destination in installedFiles {
                try? fm.removeItem(at: destination)
            }
            if hadExisting {
                for file in variant.files {
                    let source = backup.appendingPathComponent(file.name)
                    guard fm.fileExists(atPath: source.path) else { continue }
                    let destination = supportDirectory.appendingPathComponent(file.name)
                    try? fm.moveItem(at: source, to: destination)
                }
            }
            // Put downloaded parts back so a retry can reuse them.
            for pair in movedFromStaging where fm.fileExists(atPath: pair.incoming.path) {
                try? fm.moveItem(at: pair.incoming, to: pair.source)
            }
            throw ModelDownloadError.moveFailed(error.localizedDescription)
        }
    }

    /// Copies the incoming model into a temporary file next to its destination,
    /// validates it, and only then swaps it into place. If the swap fails the
    /// previous model is restored.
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

    // MARK: Disk and validation

    private func hasEnoughFreeSpace(for variant: ModelVariant) -> Bool {
        let available = availableCapacityBytes()
        guard available > 0 else { return true }
        return available > requiredDownloadBytes(for: variant)
    }

    private func requiredDownloadBytes(for variant: ModelVariant) -> Int64 {
        let staging = stagingDirectory(for: variant)
        let alreadyStaged = variant.files.reduce(Int64(0)) { total, file in
            let url = staging.appendingPathComponent(file.name)
            return total + (isCompleteFile(at: url, expectedBytes: file.byteCount) ? file.byteCount : 0)
        }
        return max(0, variant.totalBytes - alreadyStaged) + Self.downloadStorageReserve
    }

    private func availableCapacityBytes() -> Int64 {
        let capacities = [AppFiles.modelStaging, supportDirectory]
            .compactMap { url -> Int64? in
                let values = try? url.resourceValues(
                    forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
                )
                if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
                    return important
                }
                if let plain = values?.volumeAvailableCapacity, plain > 0 {
                    return Int64(plain)
                }
                return nil
            }
        return capacities.min() ?? 0
    }

    private func completedBytes(before index: Int, in variant: ModelVariant) -> Int64 {
        guard index > 0 else { return 0 }
        return variant.files.prefix(min(index, variant.files.count)).reduce(0) { $0 + $1.byteCount }
    }

    private func isCompleteFile(at url: URL, expectedBytes: Int64) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let size = fileSize(url)
        if expectedBytes > 0, size != expectedBytes { return false }
        return hasGGUFMagic(at: url)
    }

    private func hasGGUFMagic(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let magic = try? handle.read(upToCount: 4) ?? Data()
        return magic == Data("GGUF".utf8)
    }

    private func validateModelFile(at url: URL,
                                   expectedBytes: Int64,
                                   minimumBytes: Int64) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ModelDownloadError.invalidFile("文件未写入。")
        }
        let size = fileSize(url)
        if expectedBytes > 0, size != expectedBytes {
            throw ModelDownloadError.invalidFile("文件大小不完整（\(size) / \(expectedBytes) 字节）。")
        }
        guard size >= minimumBytes else {
            throw ModelDownloadError.invalidFile("文件过小。")
        }
        guard hasGGUFMagic(at: url) else {
            throw ModelDownloadError.invalidFile("缺少 GGUF 文件头。")
        }
    }

    private func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    // MARK: Split-file grouping

    private struct SplitGroup {
        var total: Int
        var files: [URL]
    }

    private func groupSplitFiles(_ files: [URL]) -> [SplitGroup] {
        guard let regex = try? NSRegularExpression(pattern: Self.splitPattern, options: [.caseInsensitive]) else {
            return []
        }
        var groups: [String: SplitGroup] = [:]
        for file in files {
            let name = file.lastPathComponent
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            guard let match = regex.firstMatch(in: name, options: [], range: range),
                  let baseRange = Range(match.range(at: 1), in: name),
                  let totalRange = Range(match.range(at: 3), in: name),
                  let total = Int(name[totalRange]) else {
                continue
            }
            let base = String(name[baseRange]).lowercased()
            groups["\(base)|\(total)", default: SplitGroup(total: total, files: [])]
                .files.append(file)
        }
        return Array(groups.values)
    }

    // MARK: Loading state

    func markLoading() { loadState = .loading }
    func markReady() { loadState = .ready }
    func markFailed(_ error: Error) { loadState = .failed(error.localizedDescription) }
}

enum ModelStoreError: LocalizedError {
    case notGGUF
    case invalidModel(String)
    case copyFailed(String)
    case busy

    var errorDescription: String? {
        switch self {
        case .notGGUF: "请选择 .gguf 格式的模型文件。"
        case .invalidModel(let message): "模型文件无效：\(message)"
        case .copyFailed(let message): "导入模型失败：\(message)"
        case .busy: "请先等待当前模型下载完成。"
        }
    }
}

extension UTType {
    static var gguf: UTType {
        UTType(filenameExtension: "gguf") ?? .data
    }
}
