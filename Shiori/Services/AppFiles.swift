import Foundation
import os
#if os(macOS)
import Darwin
#endif

/// App files are deliberately split into four lifetimes:
/// - user data (Application Support, backed up): library and glossaries;
/// - offline content (Application Support, excluded from backup): chapters and pins;
/// - large local assets (macOS: Documents/Models; iOS: Application Support/Shiori/Models,
///   excluded from backup): models;
/// - disposable cache (Library/Caches): translations, TOCs and model staging.
enum AppFiles {
    private static let logger = Logger(subsystem: "app.shiori.narou", category: "storage")

    static var supportRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("Shiori", isDirectory: true)
        createDirectory(url, context: "用户数据目录创建失败")
        return url
    }

    static var cacheRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("Shiori", isDirectory: true)
        createDirectory(url, context: "缓存目录创建失败")
        return url
    }

    /// Kept as an alias for user data.
    static var root: URL { supportRoot }

    static var library: URL { supportRoot.appendingPathComponent("library.json") }
    static var performanceSamples: URL { supportRoot.appendingPathComponent("performance-samples.json") }
    static var legacyGlossary: URL { supportRoot.appendingPathComponent("glossary.json") }
    static var glossaries: URL { ensure(supportRoot.appendingPathComponent("Glossaries", isDirectory: true)) }
    static var publicGlossary: URL { glossaries.appendingPathComponent("public.json") }
    static var privateGlossaries: URL { ensure(glossaries.appendingPathComponent("private", isDirectory: true)) }
    static func privateGlossary(code: String) -> URL {
        privateGlossaries.appendingPathComponent("\(safeCode(code)).json")
    }

    static var offlineRoot: URL {
        let url = ensure(supportRoot.appendingPathComponent("Offline", isDirectory: true))
        excludeFromBackup(url)
        return url
    }

    #if os(macOS)
    /// Resolve the real home directory once. `getpwuid` returns a pointer to
    /// a shared static buffer, so repeatedly reading it from different threads
    /// is not safe. Copy it immediately, then cache the resulting URL.
    private static let macHomeDirectory: URL = {
        if let home = getpwuid(getuid())?.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }()
    #endif

    static var documentsRoot: URL {
        #if os(macOS)
        // Use the real home directory, not the sandbox container's Documents.
        // The macOS target carries a narrow temporary sandbox exception for
        // ~/Documents/Models so this folder is genuinely user-visible.
        return macHomeDirectory.appendingPathComponent("Documents", isDirectory: true)
        #else
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? supportRoot
        #endif
    }

    /// macOS downloads models into the user's Documents so the same GGUF can
    /// be used by other tools. iOS/iPadOS keep models in Application Support,
    /// Apple's recommended place for app-managed data rather than user files.
    static var models: URL {
        #if os(macOS)
        let base = documentsRoot
        #else
        let base = supportRoot
        #endif
        let url = ensure(base.appendingPathComponent("Models", isDirectory: true))
        excludeFromBackup(url)
        return url
    }

    /// Staging remains in the disposable cache area; only validated models
    /// enter Documents.
    static var modelStaging: URL {
        ensure(cacheRoot.appendingPathComponent("ModelStaging", isDirectory: true))
    }

    /// Chapters share one directory for automatic and pinned content. They
    /// live outside Library/Caches because an explicit offline download must
    /// survive system cache purges; the directory is excluded from backup.
    static var chapters: URL { ensure(offlineRoot.appendingPathComponent("Chapters", isDirectory: true)) }
    static var chapterPins: URL { offlineRoot.appendingPathComponent("chapter-pins.json") }
    static var translations: URL { ensure(cacheRoot.appendingPathComponent("Translations", isDirectory: true)) }
    /// The TOC is part of offline content, not a disposable cache: without it
    /// the cached chapters cannot be opened. Metadata is cached next to it so
    /// a work page can be shown offline even when the API is unreachable.
    static var toc: URL { ensure(offlineRoot.appendingPathComponent("TOC", isDirectory: true)) }
    static var metadata: URL { ensure(offlineRoot.appendingPathComponent("Metadata", isDirectory: true)) }

    /// Call before creating any store. It is idempotent and migrates the old
    /// all-in-one Application Support layout to the split storage layout.
    static func prepareStorage() {
        _ = supportRoot
        _ = cacheRoot
        excludeFromBackup(cacheRoot)
        _ = offlineRoot
        excludeFromBackup(offlineRoot)
        _ = models
        excludeFromBackup(models)

        let fm = FileManager.default

        let legacyModels = supportRoot.appendingPathComponent("Models", isDirectory: true)
        try? fm.removeItem(at: legacyModels.appendingPathComponent(".staging", isDirectory: true))
        #if os(macOS)
        // Old macOS builds stored models in Application Support. Move them into
        // ~/Documents/Models now that the model directory lives there.
        migrateDirectory(legacyModels, to: models, fileManager: fm)
        #endif
        excludeFromBackup(models)

        // Disposable caches that came from the old all-in-one support folder.
        migrateDirectory(
            supportRoot.appendingPathComponent("Translations", isDirectory: true),
            to: cacheRoot.appendingPathComponent("Translations", isDirectory: true),
            fileManager: fm
        )

        // TOCs used to live in Library/Caches, which the system may purge; a
        // full offline download was useless once its TOC disappeared. Move
        // both older layouts into the durable offline directory.
        let tocTarget = offlineRoot.appendingPathComponent("TOC", isDirectory: true)
        migrateDirectory(
            supportRoot.appendingPathComponent("TOC", isDirectory: true),
            to: tocTarget,
            fileManager: fm
        )
        migrateDirectory(
            cacheRoot.appendingPathComponent("TOC", isDirectory: true),
            to: tocTarget,
            fileManager: fm
        )
        _ = ensure(offlineRoot.appendingPathComponent("Metadata", isDirectory: true))

        // Offline chapters from both the original support layout and the
        // interim cache layout converge in the offline directory.
        let chapterTarget = offlineRoot.appendingPathComponent("Chapters", isDirectory: true)
        migrateDirectory(supportRoot.appendingPathComponent("Chapters", isDirectory: true),
                         to: chapterTarget, fileManager: fm)
        migrateDirectory(cacheRoot.appendingPathComponent("Chapters", isDirectory: true),
                         to: chapterTarget, fileManager: fm)

        migratePinFile(
            supportRoot.appendingPathComponent("chapter-pins.json"),
            to: offlineRoot.appendingPathComponent("chapter-pins.json"),
            fileManager: fm
        )
        migratePinFile(
            cacheRoot.appendingPathComponent("chapter-pins.json"),
            to: offlineRoot.appendingPathComponent("chapter-pins.json"),
            fileManager: fm
        )

        excludeFromBackup(models)
    }

    /// Merges a legacy pin file into its destination. Both layouts can coexist
    /// after a rollback or a restored container, and the two calls in
    /// `prepareStorage()` target the same file — deleting the source whenever
    /// the destination existed used to throw away the newer set of pins, after
    /// which the LRU trimmer quietly evicted explicitly downloaded chapters.
    private static func migratePinFile(_ source: URL, to destination: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: source.path) else { return }
        guard fileManager.fileExists(atPath: destination.path) else {
            do {
                try fileManager.moveItem(at: source, to: destination)
            } catch {
                logger.error("固定章节迁移失败: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        do {
            let merged = try mergedPinPayload(primary: destination, secondary: source)
            try merged.write(to: destination, options: .atomic)
            try fileManager.removeItem(at: source)
        } catch {
            // Leave the source in place rather than risk losing pins.
            logger.error("固定章节合并失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func mergedPinPayload(primary: URL, secondary: URL) throws -> Data {
        func books(at url: URL) -> [String: [Int]] {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["books"] as? [String: [Any]] else { return [:] }
            var result: [String: [Int]] = [:]
            for (code, values) in raw {
                let indexes = values.compactMap { ($0 as? NSNumber)?.intValue }
                if !indexes.isEmpty { result[code] = indexes }
            }
            return result
        }

        var union = books(at: primary)
        for (code, indexes) in books(at: secondary) {
            union[code] = Array(Set(union[code] ?? []).union(indexes)).sorted()
        }
        let payload: [String: Any] = ["version": 1, "books": union]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func ensure(_ url: URL) -> URL {
        createDirectory(url, context: "存储目录创建失败")
        return url
    }

    private static func createDirectory(_ url: URL, context: String) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            logger.error("\(context, privacy: .public): \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in
                AppErrorReporter.shared.report(error, context: context)
            }
        }
    }

    static func safeCode(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
        } catch {
            logger.error("排除备份失败 \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func migrateDirectory(_ source: URL, to destination: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: source.path) else { return }
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            logger.error("迁移目标目录创建失败: \(error.localizedDescription, privacy: .public)")
            return
        }
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])
        } catch {
            logger.error("迁移源目录读取失败: \(error.localizedDescription, privacy: .public)")
            return
        }

        for item in items {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            let isDirectory = values?.isDirectory == true
            if fileManager.fileExists(atPath: target.path) {
                if isDirectory {
                    // Merge the directory recursively. The recursive call only
                    // removes its source directory when it is empty.
                    migrateDirectory(item, to: target, fileManager: fileManager)
                } else {
                    // Never delete a migration source just because the target
                    // name already exists. Keep it as an explicit conflict file
                    // so the user can recover either copy.
                    let conflict = destination.appendingPathComponent(
                        "\(item.lastPathComponent).conflict-\(UUID().uuidString)"
                    )
                    do {
                        try fileManager.moveItem(at: item, to: conflict)
                        logger.error("迁移文件冲突，已保留为: \(conflict.lastPathComponent, privacy: .public)")
                    } catch {
                        logger.error("迁移冲突文件保留失败: \(error.localizedDescription, privacy: .public)")
                    }
                }
            } else {
                do {
                    try fileManager.moveItem(at: item, to: target)
                } catch {
                    logger.error("迁移文件失败: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        // Only remove the source directory when every item was moved. If a
        // move failed, leave it in place; deleting it would lose data.
        if let remaining = try? fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: nil
        ) {
            if remaining.isEmpty {
                try? fileManager.removeItem(at: source)
            } else {
                logger.error("迁移后源目录仍有 \(remaining.count) 项，已保留: \(source.path, privacy: .public)")
            }
        }
    }
}

enum JSONFileError: LocalizedError {
    case readFailed(URL, Error)
    case decodeFailed(URL, Error)
    case encodeFailed(URL, Error)
    case writeFailed(URL, Error)

    var errorDescription: String? {
        switch self {
        case .readFailed(let url, let error):
            "无法读取 \(url.lastPathComponent)：\(error.localizedDescription)"
        case .decodeFailed(let url, _):
            "文件内容损坏或版本不兼容，无法解析 \(url.lastPathComponent)。"
        case .encodeFailed(let url, let error):
            "无法编码 \(url.lastPathComponent)：\(error.localizedDescription)"
        case .writeFailed(let url, let error):
            "无法写入 \(url.lastPathComponent)：\(error.localizedDescription)"
        }
    }
}

enum JSONFile {
    private static let logger = Logger(subsystem: "app.shiori.narou", category: "storage")

    /// Returns nil only when the file does not exist. Use this in stores that
    /// need to distinguish a first launch from a corrupt/unreadable file.
    static func loadChecked<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw JSONFileError.readFailed(url, error)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw JSONFileError.decodeFailed(url, error)
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        try? loadChecked(type, from: url)
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            throw JSONFileError.encodeFailed(url, error)
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            throw JSONFileError.writeFailed(url, error)
        }
    }

    /// Move a corrupt file aside instead of leaving it in place to fail every
    /// launch. The backup goes into a `Quarantine` subdirectory and drops the
    /// original extension: every store enumerates `*.json` in the live
    /// directory, so a quarantined file left there reappeared as a phantom
    /// entry, failed to decode again, and was renamed again on every launch.
    @discardableResult
    static func quarantine(_ url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let directory = AppFiles.ensure(url.deletingLastPathComponent()
            .appendingPathComponent("Quarantine", isDirectory: true))
        let stamp = Int(Date().timeIntervalSince1970)
        let base = url.deletingPathExtension().lastPathComponent
        let backup = directory.appendingPathComponent("\(base)-\(stamp).\(url.pathExtension).corrupt")
        do {
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.removeItem(at: backup)
            }
            try FileManager.default.moveItem(at: url, to: backup)
            return backup
        } catch {
            logger.error("隔离损坏文件失败 \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func size(of url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return 0 }
        return Int64(size)
    }

    static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
