import Foundation

actor NovelRepository {
    private let api: NarouAPIClient
    private let web: SyosetuWebClient
    private let cache: ChapterCache
    /// Fed after every successful chapter save so the shared TOC status (work
    /// page and reader drawer) updates while the chapter is still in hand.
    private let status: ChapterStatusStore
    private var memory: [String: NovelDetail] = [:]
    /// Chapter fetches are shared by key. Without this, a prefetch for the next
    /// chapter and the reader's own "next chapter" tap both missed the cache and
    /// requested the same page twice.
    private var inFlightChapters: [String: Task<Chapter, Error>] = [:]

    init(api: NarouAPIClient, web: SyosetuWebClient, cache: ChapterCache, status: ChapterStatusStore) {
        self.api = api
        self.web = web
        self.cache = cache
        self.status = status
    }

    private nonisolated static func report(_ error: Error, context: String) {
        let message = error.localizedDescription
        Task { @MainActor in
            AppErrorReporter.shared.report(title: context, message: message)
        }
    }

    func detail(for novel: Novel, refresh: Bool = false) async throws -> NovelDetail {
        let key = novel.code.uppercased()
        if !refresh, let cached = memory[key] {
            return cached
        }

        // Read the on-disk TOC before touching the network. A cached book must
        // open immediately even when the network is slow or unreachable.
        let cachedTOC = await cache.loadTOC(code: novel.code)

        var metadata = novel
        var usingCachedTOC = false
        do {
            metadata = try await api.novel(code: novel.code)
            await cache.saveMetadata(metadata)
        } catch {
            // Removed works (404/410) and changed payloads (decoding) must
            // surface. Other failures can use the cached TOC so offline reading
            // still works even if the API is blocked or temporarily down.
            guard Self.canUseCachedTOC(after: error),
                  let cachedTOC,
                  !cachedTOC.isEmpty else {
                throw error
            }
            usingCachedTOC = true
            if let saved = await cache.loadMetadata(code: novel.code) {
                metadata = saved
            } else {
                await cache.saveMetadata(metadata)
            }
        }

        var complete = false
        var toc: [TOCChapter]
        if metadata.isShortStory {
            toc = [TOCChapter(index: 1, title: metadata.title, updatedAt: metadata.updatedAt, group: nil)]
            complete = true
        } else if usingCachedTOC, let cachedTOC {
            // Do not wait for a second network request when the metadata
            // request already failed: the whole point is to open the cache.
            toc = cachedTOC
            complete = isCompleteTOC(cachedTOC, for: metadata)
        } else {
            do {
                let fetched = try await web.tableOfContents(for: metadata)
                toc = fetched
                complete = isCompleteTOC(fetched, for: metadata)
                if complete {
                    await cache.saveTOC(fetched, code: metadata.code)
                } else if let saved = cachedTOC,
                          !saved.isEmpty,
                          isCompleteTOC(saved, for: metadata) {
                    // A cached TOC that covers the whole work beats a fresh partial
                    // one, and it also stops the truncation reaching the reader.
                    toc = saved
                    complete = true
                }
            } catch {
                if let saved = cachedTOC, !saved.isEmpty {
                    toc = saved
                    complete = isCompleteTOC(saved, for: metadata)
                } else {
                    throw error
                }
            }
        }

        if toc.isEmpty && !metadata.isShortStory {
            throw NarouError.decoding("作品目录为空")
        }

        let detail = NovelDetail(novel: metadata, toc: toc)
        // Never memoise a truncated TOC: it would be served for the rest of the
        // session and the user could not recover without relaunching.
        if complete {
            memory[key] = detail
        }
        return detail
    }

    /// A detail assembled from the on-disk TOC without touching the network.
    /// The reader and the detail page use it to open a cached book instantly,
    /// then refresh in the background.
    func cachedDetail(for novel: Novel) async -> NovelDetail? {
        guard let toc = await cache.loadTOC(code: novel.code), !toc.isEmpty else { return nil }
        let metadata = await cache.loadMetadata(code: novel.code) ?? novel
        return NovelDetail(novel: metadata, toc: toc)
    }

    /// Whether a metadata failure may fall back to the cached TOC.
    private nonisolated static func canUseCachedTOC(after error: Error) -> Bool {
        if error is CancellationError { return false }
        if error is DecodingError { return false }
        if let narou = error as? NarouError {
            switch narou {
            case .http(404), .http(410), .decoding:
                return false
            default:
                return true
            }
        }
        return true
    }

    /// A TOC is trustworthy when it lists every chapter the API reports. Some
    /// payloads omit the count, in which case any non-empty list is accepted.
    private func isCompleteTOC(_ toc: [TOCChapter], for novel: Novel) -> Bool {
        guard !toc.isEmpty else { return false }
        if novel.isShortStory { return true }
        guard novel.chapterCount > 0 else { return true }
        return toc.count >= novel.chapterCount
    }

    func chapter(novel: Novel, index: Int, fallbackTitle: String, forceRefresh: Bool = false) async throws -> Chapter {
        if !forceRefresh, let cached = await cache.load(code: novel.code, index: index) {
            return cached
        }
        let requestKey = "\(novel.code.uppercased())#\(index)"
        if let existing = inFlightChapters[requestKey] {
            return try await existing.value
        }
        let task = Task {
            try await web.chapter(novel: novel, index: index, fallbackTitle: fallbackTitle)
        }
        inFlightChapters[requestKey] = task
        defer { inFlightChapters[requestKey] = nil }
        let chapter = try await task.value
        do {
            try await cache.save(chapter)
            await status.noteCached(book: chapter.novelCode, index: chapter.index)
        } catch {
            Self.report(error, context: "章节缓存保存失败（仍可继续阅读）")
        }
        return chapter
    }

    /// Explicit cache/offline downloads retry a transient network or 429
    /// failure up to three times. Normal reader navigation keeps its single
    /// attempt so a dead connection can still fail fast.
    func chapterWithRetry(novel: Novel, index: Int, fallbackTitle: String) async throws -> Chapter {
        var lastError: Error?
        for attempt in 1...3 {
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await chapter(
                    novel: novel,
                    index: index,
                    fallbackTitle: fallbackTitle
                )
            } catch {
                if error.isAppCancellation || Task.isCancelled { throw error }
                lastError = error
                if attempt < 3 {
                    try? await Task.sleep(for: .milliseconds(attempt == 1 ? 600 : 1_200))
                }
            }
        }
        throw lastError ?? NarouError.empty
    }

    nonisolated func prefetchChapter(novel: Novel, index: Int, fallbackTitle: String) {
        Task {
            _ = try? await chapter(novel: novel, index: index, fallbackTitle: fallbackTitle)
        }
    }

    func download(novel: Novel, chapters: [TOCChapter], progress: @escaping @Sendable (Int, Int) -> Void) async {
        await cache.beginBulkCaching()
        let total = chapters.count
        var completed = 0
        var failures = 0
        for chapter in chapters {
            if Task.isCancelled { break }
            if await cache.has(code: novel.code, index: chapter.index) {
                completed += 1
                progress(completed, total)
                continue
            }
            do {
                _ = try await chapterWithRetry(
                    novel: novel,
                    index: chapter.index,
                    fallbackTitle: chapter.title
                )
                completed += 1
                progress(completed, total)
            } catch {
                failures += 1
            }
        }
        if !Task.isCancelled {
            let cached = Set(await cache.cachedIndexes(code: novel.code))
            let requested = Set(chapters.map(\.index))
            await cache.pin(code: novel.code, indexes: cached.intersection(requested))
            await cache.trimAutomaticCache(force: true)
        }
        await cache.endBulkCaching()
        if failures > 0, !Task.isCancelled {
            let message = "\(failures) / \(total) 话缓存失败，可再次点击“缓存全本”重试。"
            await MainActor.run {
                AppErrorReporter.shared.report(title: "部分章节缓存失败", message: message)
            }
        }
    }

    func invalidateMemory(code: String) {
        memory.removeValue(forKey: code.uppercased())
    }
}
