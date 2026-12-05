import Foundation

enum ModelDownloadSource: String, CaseIterable, Identifiable, Sendable {
    case modelScope
    case huggingFace

    var id: String { rawValue }

    var label: String {
        switch self {
        case .modelScope: "魔搭"
        case .huggingFace: "Hugging Face"
        }
    }

    func downloadURL(repository: String, fileName: String) -> URL {
        switch self {
        case .modelScope:
            URL(string: "https://modelscope.cn/api/v1/models/\(repository)/repo?Revision=master&FilePath=\(fileName)")!
        case .huggingFace:
            URL(string: "https://huggingface.co/\(repository)/resolve/main/\(fileName)")!
        }
    }

    func pageURL(repository: String) -> URL {
        switch self {
        case .modelScope:
            URL(string: "https://modelscope.cn/models/\(repository)")!
        case .huggingFace:
            URL(string: "https://huggingface.co/\(repository)")!
        }
    }
}

enum ModelDownloadState: Equatable {
    case idle
    case preparing(ModelDownloadSource)
    case downloading(ModelDownloadSource, received: Int64, expected: Int64)
    case verifying(ModelDownloadSource)
    case finished(ModelDownloadSource)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .preparing, .downloading, .verifying: true
        default: false
        }
    }

    var source: ModelDownloadSource? {
        switch self {
        case .preparing(let source), .downloading(let source, _, _), .verifying(let source), .finished(let source):
            source
        default:
            nil
        }
    }

    var label: String {
        switch self {
        case .idle: ""
        case .preparing(let source): "正在连接\(source.label)…"
        case .downloading(let source, _, _): "正在从\(source.label)下载"
        case .verifying(let source): "正在校验\(source.label)的文件…"
        case .finished(let source): "已从\(source.label)下载"
        case .cancelled: "下载已取消"
        case .failed(let message): message
        }
    }

    var progress: Double? {
        guard case .downloading(_, let received, let expected) = self, expected > 0 else { return nil }
        return min(1, max(0, Double(received) / Double(expected)))
    }
}

enum ModelDownloadError: LocalizedError {
    case insufficientSpace(required: Int64, available: Int64)
    case badStatus(Int)
    case invalidFile(String)
    case moveFailed(String)
    case allSourcesFailed(String)

    var errorDescription: String? {
        switch self {
        case .insufficientSpace(let required, let available):
            "可用空间不足：还需要约 \(ByteCountFormatter.string(fromByteCount: required - available, countStyle: .file))。"
        case .badStatus(let code):
            "下载请求失败（HTTP \(code)）。"
        case .invalidFile(let reason):
            "下载的文件不是有效的 GGUF 模型：\(reason)"
        case .moveFailed(let message):
            "无法保存模型文件：\(message)"
        case .allSourcesFailed(let details):
            details.isEmpty ? "下载失败，请检查网络后重试。" : details
        }
    }
}

/// Bridges URLSession's download delegate to async/await while keeping progress
/// visible to the download store. The temporary file is moved into the app's
/// staging directory before the delegate returns.
final class ModelFileDownloadTask: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let resumeDataURL: URL?
    private let backgroundIdentifier: String
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var lastProgressAt = Date.distantPast
    private var remoteLength: Int64 = 0

    init(destination: URL,
         resumeDataURL: URL? = nil,
         backgroundIdentifier: String = "app.shiori.narou.model-download",
         progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.resumeDataURL = resumeDataURL
        self.backgroundIdentifier = backgroundIdentifier
        self.progress = progress
    }

    var expectedContentLength: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return remoteLength
    }

    func start(url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()

            let configuration = URLSessionConfiguration.background(
                withIdentifier: backgroundIdentifier
            )
            configuration.timeoutIntervalForRequest = 60
            // A Qwen4 shard can be 20+ GB; a one-hour resource limit would
            // fail a slow but healthy connection. Request-level timeouts still
            // catch a stalled transfer.
            configuration.timeoutIntervalForResource = 60 * 60 * 6
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.waitsForConnectivity = true
            configuration.allowsCellularAccess = true
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true

            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session

            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            request.setValue("Shiori/1.0 (unofficial Narou reader; model download)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

            let resumeData = resumeDataURL.flatMap { try? Data(contentsOf: $0) }
            let task = resumeData.map { session.downloadTask(withResumeData: $0) }
                ?? session.downloadTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        guard let task else {
            finish(.failure(CancellationError()))
            return
        }
        task.cancel(byProducingResumeData: { [weak self] data in
            self?.storeResumeData(data)
            self?.finish(.failure(CancellationError()))
        })
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        if totalBytesExpectedToWrite > 0 {
            remoteLength = totalBytesExpectedToWrite
        }
        let shouldReport = Date().timeIntervalSince(lastProgressAt) >= 0.20
            || (totalBytesExpectedToWrite > 0 && totalBytesWritten == totalBytesExpectedToWrite)
        if shouldReport { lastProgressAt = .now }
        lock.unlock()
        if shouldReport {
            progress(totalBytesWritten, max(0, totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let response = downloadTask.response as? HTTPURLResponse
        guard let response, (200..<300).contains(response.statusCode) else {
            finish(.failure(ModelDownloadError.badStatus(response?.statusCode ?? -1)))
            return
        }

        do {
            let parent = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            if let resumeDataURL {
                try? FileManager.default.removeItem(at: resumeDataURL)
            }
            lock.lock()
            remoteLength = response.expectedContentLength > 0 ? response.expectedContentLength : remoteLength
            lock.unlock()
            finish(.success(()))
        } catch {
            finish(.failure(ModelDownloadError.moveFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error {
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            storeResumeData(resumeData)
            finish(.failure(error))
        } else {
            finish(.failure(ModelDownloadError.invalidFile("下载未完成。")))
        }
    }

    private func storeResumeData(_ data: Data?) {
        guard let data, !data.isEmpty, let resumeDataURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: resumeDataURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: resumeDataURL, options: .atomic)
        } catch {
            // Resume data is an optimization; never fail the download because
            // the cache directory is unavailable.
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        continuation?.resume(with: result)
        session?.finishTasksAndInvalidate()
    }
}
