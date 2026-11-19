import Foundation

actor NovelRepository {
    private let api: NarouAPIClient
    private let web: SyosetuWebClient
    private let cache: ChapterCache
    private var memory: [String: NovelDetail] = [:]

    init(api: NarouAPIClient, web: SyosetuWebClient, cache: ChapterCache) {
        self.api = api
        self.web = web
        self.cache = cache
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
            // Offline grace: continue with the metadata already on the shelf.
        }

        var toc: [TOCChapter]
        if metadata.isShortStory {
            toc = [TOCChapter(index: 1, title: metadata.title, updatedAt: metadata.updatedAt, group: nil)]
        } else {
            do {
                toc = try await web.tableOfContents(for: metadata)
                await cache.saveTOC(toc, code: metadata.code)
            } catch {
                if let saved = await cache.loadTOC(code: metadata.code), !saved.isEmpty {
                    toc = saved
                } else {
                    throw error
                }
            }
        }

        if toc.isEmpty && !metadata.isShortStory {
            throw NarouError.decoding("作品目录为空")
        }

        let detail = NovelDetail(novel: metadata, toc: toc)
        memory[key] = detail
        return detail
    }

    func chapter(novel: Novel, index: Int, fallbackTitle: String, forceRefresh: Bool = false) async throws -> Chapter {
        if !forceRefresh, let cached = await cache.load(code: novel.code, index: index) {
            return cached
        }
        let chapter = try await web.chapter(novel: novel, index: index, fallbackTitle: fallbackTitle)
        do {
            try await cache.save(chapter)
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
