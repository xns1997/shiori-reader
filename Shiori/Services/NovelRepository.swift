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

        var metadata = novel
        do {
            metadata = try await api.novel(code: novel.code)
        } catch {
            // Offline grace only covers connectivity failures. A 404/410 means the
            // work is gone, and a decoding failure means the payload shape changed;
            // both must surface instead of presenting stale data as fresh.
            if !Self.isOfflineError(error) { throw error }
        }

        var complete = false
        var toc: [TOCChapter]
        if metadata.isShortStory {
            toc = [TOCChapter(index: 1, title: metadata.title, updatedAt: metadata.updatedAt, group: nil)]
            complete = true
        } else {
            do {
                let fetched = try await web.tableOfContents(for: metadata)
                toc = fetched
                complete = isCompleteTOC(fetched, for: metadata)
                if complete {
                    await cache.saveTOC(fetched, code: metadata.code)
                } else if let saved = await cache.loadTOC(code: metadata.code),
                          !saved.isEmpty,
                          isCompleteTOC(saved, for: metadata) {
                    // A cached TOC that covers the whole work beats a fresh partial
                    // one, and it also stops the truncation reaching the reader.
                    toc = saved
                    complete = true
                }
            } catch {
                if let saved = await cache.loadTOC(code: metadata.code), !saved.isEmpty {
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

    /// A TOC is trustworthy when it lists every chapter the API reports. Some
    /// payloads omit the count, in which case any non-empty list is accepted.
    private func isCompleteTOC(_ toc: [TOCChapter], for novel: Novel) -> Bool {
        guard !toc.isEmpty else { return false }
        if novel.isShortStory { return true }
        guard novel.chapterCount > 0 else { return true }
        return toc.count >= novel.chapterCount
    }

    private nonisolated static func isOfflineError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .timedOut, .dataNotAllowed,
             .internationalRoamingOff:
            return true
        default:
            return false
        }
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
                _ = try await self.chapter(novel: novel, index: chapter.index, fallbackTitle: chapter.title)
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
            await cache.trimAutomaticCache()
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
