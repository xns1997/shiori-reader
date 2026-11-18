import Foundation

actor SyosetuWebClient {
    private let session: URLSession
    private let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 25
            configuration.timeoutIntervalForResource = 60
            configuration.waitsForConnectivity = true
            configuration.requestCachePolicy = .reloadRevalidatingCacheData
            configuration.httpAdditionalHeaders = [
                "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                "Accept-Language": "ja,zh-Hans;q=0.9,en;q=0.7",
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            ]
            configuration.urlCache = URLCache(memoryCapacity: 12 * 1024 * 1024,
                                              diskCapacity: 80 * 1024 * 1024)
            self.session = URLSession(configuration: configuration)
        }
    }

    func tableOfContents(for novel: Novel) async throws -> [TOCChapter] {
        if novel.isShortStory { return [] }

        let base = try baseURL(for: novel)
        let firstHTML = try await html(from: base)
        let first = SyosetuParser.parseTOC(firstHTML)
        var chapters = first.chapters
        if first.lastPage > 1 {
            for page in 2...min(first.lastPage, 60) {
                var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
                components?.queryItems = [URLQueryItem(name: "p", value: String(page))]
                guard let url = components?.url else { continue }
                do {
                    let html = try await html(from: url)
                    let result = SyosetuParser.parseTOC(html)
                    chapters.append(contentsOf: result.chapters)
                } catch {
                    // A partial TOC is still useful; stop when the site starts refusing requests.
                    if page == 2 { throw error }
                    break
                }
            }
        }

        var seen = Set<Int>()
        return chapters
            .filter { seen.insert($0.index).inserted }
            .sorted { $0.index < $1.index }
    }

    func chapter(novel: Novel, index: Int, fallbackTitle: String) async throws -> Chapter {
        var candidates: [URL] = []
        let base = try baseURL(for: novel)
        if novel.isShortStory {
            candidates.append(base)
        } else {
            candidates.append(base.appendingPathComponent(String(index)))
            if index == 1 { candidates.append(base) }
        }

        var lastError: Error?
        for url in candidates {
            do {
                let html = try await html(from: url)
                if html.contains("リダイレクト中") {
                    continue
                }
                if let chapter = SyosetuParser.parseChapter(
                    html,
                    novelCode: novel.code,
                    index: index,
                    fallbackTitle: fallbackTitle
                ) {
                    return chapter
                }
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NarouError.empty
    }

    /// A short sample used for automatic glossary extraction.
    func sampleText(for novel: Novel, limit: Int = 6000) async throws -> String {
        if novel.isShortStory {
            return try await chapter(novel: novel, index: 1, fallbackTitle: novel.title).plainText
        }
        if let first = try? await chapter(novel: novel, index: 1, fallbackTitle: "第1话") {
            return String(first.plainText.prefix(limit))
        }
        return String((novel.synopsis + "\n" + novel.keywords.joined(separator: " ")).prefix(limit))
    }

    func animeCatalog(year: Int? = nil) async throws -> AnimeCatalogPage {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "syosetu.com"
        if let year {
            components.path = "/commercialization/anime/year/\(year)/"
        } else {
            components.path = "/commercialization/anime/"
        }
        guard let url = components.url else { throw NarouError.badURL }
        let page = try await html(from: url, referer: "https://syosetu.com/")
        return SyosetuParser.parseAnimeCatalog(page, fallbackYear: year ?? Calendar.current.component(.year, from: .now))
    }

    private func baseURL(for novel: Novel) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "ncode.syosetu.com"
        components.path = "/\(novel.code.lowercased())/"
        guard let url = components.url else { throw NarouError.badURL }
        return url
    }

    private func html(from url: URL, referer: String = "https://ncode.syosetu.com/") async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.timeoutInterval = 25

        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw NarouError.http(-1) }
                guard (200..<300).contains(http.statusCode) else {
                    throw NarouError.http(http.statusCode)
                }
                guard let string = String(data: data, encoding: .utf8) else {
                    throw NarouError.decoding("网页不是 UTF-8 文本")
                }
                return string
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        throw lastError ?? NarouError.empty
    }
}
