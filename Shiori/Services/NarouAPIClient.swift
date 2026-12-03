import Foundation

enum NarouError: LocalizedError {
    case badURL
    case http(Int)
    case server(String)
    case decoding(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .badURL: "无法构建请求。"
        case .http(let code):
            switch code {
            case 404, 410:
                "这部作品或这一话已不存在（HTTP \(code)）。它可能已被作者删除或设为非公开。"
            case 403:
                "小説家になろう拒绝了访问（HTTP 403）。可能需要在浏览器中完成验证后再试。"
            case 429:
                "访问过于频繁（HTTP 429）。请稍等几分钟再试。"
            default:
                "小説家になろう返回了 HTTP \(code)。请稍后重试。"
            }
        case .server(let message): "服务暂时不可用：\(message)"
        case .decoding(let message): "数据格式无法识别：\(message)"
        case .empty: "没有找到作品。"
        }
    }
}

actor NarouAPIClient {
    private let session: URLSession
    private let pageSize = 20
    private let dateFormatter: DateFormatter
    private let japaneseTimeZone = TimeZone(identifier: "Asia/Tokyo")
        ?? TimeZone(secondsFromGMT: 9 * 60 * 60)
        ?? .current

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            // Fail fast so a cached book can fall back to its on-disk TOC
            // instead of waiting a minute for connectivity that never arrives.
            configuration.waitsForConnectivity = false
            configuration.requestCachePolicy = .reloadRevalidatingCacheData
            configuration.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024,
                                              diskCapacity: 160 * 1024 * 1024)
            configuration.httpAdditionalHeaders = [
                "User-Agent": "Shiori/1.0 (unofficial Narou reader; iOS/macOS)",
                "Accept-Language": "ja,zh-Hans;q=0.9,en;q=0.7",
                "Accept": "application/json",
            ]
            self.session = URLSession(configuration: configuration)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = japaneseTimeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        dateFormatter = formatter
    }

    // MARK: Search

    func search(query: String,
                page: Int,
                filters: SearchFilters,
                limit: Int? = nil) async throws -> SearchPage {
        var items = [
            URLQueryItem(name: "out", value: "json"),
            URLQueryItem(name: "lim", value: String(limit ?? pageSize)),
            URLQueryItem(name: "st", value: String(max(1, (page - 1) * (limit ?? pageSize) + 1))),
            URLQueryItem(name: "order", value: filters.order.apiValue),
            URLQueryItem(name: "of", value: Self.outputFields),
        ]

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            items.append(URLQueryItem(name: "word", value: trimmed))
        }
        if let genre = filters.bigGenre, genre != .none, genre != .noGenre {
            items.append(URLQueryItem(name: "biggenre", value: String(genre.rawValue)))
        }
        switch filters.completion {
        case .completed:
            items.append(URLQueryItem(name: "type", value: "ter"))
        case .ongoing:
            items.append(URLQueryItem(name: "type", value: "r"))
        case .any:
            break
        }
        if filters.longOnly {
            items.append(URLQueryItem(name: "length", value: "50000-"))
        }

        let payload = try await get(path: "/novelapi/api/", queryItems: items)
        return try parseSearch(payload, page: page, limit: limit ?? pageSize)
    }

    func trending(limit: Int = 12) async throws -> [Novel] {
        var items = [
            URLQueryItem(name: "out", value: "json"),
            URLQueryItem(name: "lim", value: String(limit)),
            URLQueryItem(name: "order", value: "weeklypoint"),
            URLQueryItem(name: "of", value: Self.outputFields),
        ]
        items.append(URLQueryItem(name: "type", value: "re"))
        let payload = try await get(path: "/novelapi/api/", queryItems: items)
        return try parseSearch(payload, page: 1, limit: limit).novels
    }

    func novelsByGenre(_ genre: BigGenre?, order: SearchOrder = .hyoka, limit: Int = 12) async throws -> [Novel] {
        try await search(query: "",
                         page: 1,
                         filters: SearchFilters(bigGenre: genre, order: order),
                         limit: limit).novels
    }

    // MARK: Metadata

    func novel(code: String) async throws -> Novel {
        let items = [
            URLQueryItem(name: "out", value: "json"),
            URLQueryItem(name: "ncode", value: code.uppercased()),
            URLQueryItem(name: "of", value: Self.outputFields),
        ]
        let payload = try await get(path: "/novelapi/api/", queryItems: items)
        let page = try parseSearch(payload, page: 1, limit: 1)
        guard let novel = page.novels.first else { throw NarouError.empty }
        return novel
    }

    func novels(codes: [String]) async throws -> [Novel] {
        let unique = Array(Set(codes.map { $0.uppercased() })).sorted()
        guard !unique.isEmpty else { return [] }
        var result: [Novel] = []
        for chunk in unique.chunked(into: 50) {
            let items = [
                URLQueryItem(name: "out", value: "json"),
                URLQueryItem(name: "ncode", value: chunk.joined(separator: "-")),
                URLQueryItem(name: "lim", value: "50"),
                URLQueryItem(name: "of", value: Self.outputFields),
            ]
            let payload = try await get(path: "/novelapi/api/", queryItems: items)
            let page = try parseSearch(payload, page: 1, limit: 50)
            result.append(contentsOf: page.novels)
        }
        var order: [String: Int] = [:]
        for (index, code) in codes.enumerated() {
            order[code.uppercased()] = index
        }
        return result.sorted {
            (order[$0.code.uppercased()] ?? Int.max) < (order[$1.code.uppercased()] ?? Int.max)
        }
    }

    // MARK: Rankings

    func dailyRanking(date: Date = .now) async throws -> [(novel: Novel, rank: Int, point: Int)] {
        try await ranking(kind: "d", around: date)
    }

    func weeklyRanking(date: Date = .now) async throws -> [(novel: Novel, rank: Int, point: Int)] {
        try await ranking(kind: "w", around: date)
    }

    func monthlyRanking(date: Date = .now) async throws -> [(novel: Novel, rank: Int, point: Int)] {
        try await ranking(kind: "m", around: date)
    }

    func ranking(kind: String,
                 around date: Date = .now,
                 limit: Int = 100) async throws -> [(novel: Novel, rank: Int, point: Int)] {
        let entries = Array(try await rankingEntries(kind: kind, around: date).prefix(limit))
        let novels = try await novels(codes: entries.map(\.ncode))
        let byCode = Dictionary(
            novels.map { ($0.code.uppercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return entries.compactMap { entry in
            guard let novel = byCode[entry.ncode.uppercased()] else { return nil }
            return (novel, entry.rank, entry.pt)
        }
    }

    func rankingEntries(kind: String, around date: Date) async throws -> [(ncode: String, rank: Int, pt: Int)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = japaneseTimeZone

        var candidates: [Date] = []
        switch kind {
        case "d":
            // The API archives the morning edition of the previous day.
            for offset in 1...5 {
                if let day = calendar.date(byAdding: .day, value: -offset, to: date) {
                    candidates.append(day)
                }
            }
        case "w":
            // Weekly rankings are archived on Tuesdays only.
            var cursor = date
            for _ in 0..<4 {
                while calendar.component(.weekday, from: cursor) != 3 {
                    guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
                    cursor = previous
                }
                candidates.append(cursor)
                guard let previousWeek = calendar.date(byAdding: .day, value: -7, to: cursor) else { break }
                cursor = previousWeek
            }
        case "m":
            // Monthly rankings are archived on the first day of each month.
            var cursor = date
            for _ in 0..<6 {
                guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: cursor)) else { break }
                candidates.append(start)
                guard let previousMonth = calendar.date(byAdding: .month, value: -1, to: start) else { break }
                cursor = previousMonth
            }
        default:
            candidates = [date]
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = japaneseTimeZone
        formatter.dateFormat = "yyyyMMdd"

        var lastError: Error?
        for candidate in candidates {
            let rtype = "\(formatter.string(from: candidate))-\(kind)"
            do {
                let payload = try await get(path: "/rank/rankget/",
                                            queryItems: [
                                                URLQueryItem(name: "out", value: "json"),
                                                URLQueryItem(name: "rtype", value: rtype),
                                            ])
                let entries = try parseRanking(payload)
                if !entries.isEmpty { return entries }
            } catch {
                lastError = error
                // Each candidate costs a full request timeout (twice, because
                // `get` retries). Walking all five while offline meant several
                // minutes of spinner for a guaranteed failure.
                if !isRecoverableCandidateError(error) { throw error }
            }
        }
        throw lastError ?? NarouError.empty
    }

    // MARK: Transport

    private static let outputFields = "t-n-w-s-bg-g-k-gf-gl-nt-e-ga-l-f-r-gp"

    private func get(path: String, queryItems: [URLQueryItem]) async throws -> Any {
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                return try await performGet(path: path, queryItems: queryItems)
            } catch {
                lastError = error
                guard attempt == 0, isRetryable(error) else { throw error }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
        throw lastError ?? NarouError.empty
    }

    private func performGet(path: String, queryItems: [URLQueryItem]) async throws -> Any {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.syosetu.com"
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else { throw NarouError.badURL }

        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("Shiori/1.0 (unofficial Narou reader; iOS/macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NarouError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw NarouError.http(http.statusCode) }
        if let text = String(data: data, encoding: .utf8),
           text.hasPrefix("Error:") || text.hasPrefix("Error") {
            throw NarouError.server(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw NarouError.decoding(error.localizedDescription)
        }
    }

    /// Whether trying an earlier date for a ranking could plausibly succeed.
    /// Connectivity and hard HTTP failures repeat for every candidate.
    private func isRecoverableCandidateError(_ error: Error) -> Bool {
        if let narouError = error as? NarouError {
            switch narouError {
            case .empty, .decoding: return true
            case .http(let code): return code == 404 || code == 429 || (500...599).contains(code)
            case .badURL, .server: return false
            }
        }
        return false
    }

    private func isRetryable(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost:
                return true
            default:
                return false
            }
        }
        if let narouError = error as? NarouError {
            switch narouError {
            case .http(let code):
                return code == 429 || (500...599).contains(code)
            default:
                return false
            }
        }
        return false
    }

    private func parseSearch(_ payload: Any, page: Int, limit: Int) throws -> SearchPage {
        guard let array = payload as? [[String: Any]], !array.isEmpty else {
            return SearchPage(novels: [], totalCount: 0, page: page, pageSize: limit)
        }
        let total = intValue(array.first?["allcount"]) ?? 0
        var novels: [Novel] = []
        for object in array {
            if object["ncode"] == nil { continue }
            guard let novel = novel(from: object) else { continue }
            novels.append(novel)
        }
        var seen = Set<String>()
        novels = novels.filter { seen.insert($0.code).inserted }
        if total > 0, novels.isEmpty {
            throw NarouError.decoding("作品列表数据不完整。")
        }
        return SearchPage(novels: novels, totalCount: total, page: page, pageSize: limit)
    }

    private func parseRanking(_ payload: Any) throws -> [(ncode: String, rank: Int, pt: Int)] {
        guard let array = payload as? [[String: Any]] else {
            if let dictionary = payload as? [String: Any], dictionary["ncode"] != nil {
                return rankingEntry(dictionary).map { [$0] } ?? []
            }
            return []
        }
        return array.compactMap(rankingEntry)
    }

    private func rankingEntry(_ object: [String: Any]) -> (ncode: String, rank: Int, pt: Int)? {
        guard let ncode = object["ncode"] as? String else { return nil }
        return (ncode, intValue(object["rank"]) ?? 0, intValue(object["pt"]) ?? 0)
    }

    private func novel(from object: [String: Any]) -> Novel? {
        guard let code = object["ncode"] as? String, let title = object["title"] as? String else {
            return nil
        }
        let bigGenre = BigGenre(rawValue: intValue(object["biggenre"]) ?? 0) ?? .other
        let keywords = stringValue(object["keyword"])
            .split(whereSeparator: { $0 == " " || $0 == "　" })
            .map(String.init)
            .filter { !$0.isEmpty }

        let updated = stringValue(object["general_lastup"]).isEmpty
            ? stringValue(object["novelupdated_at"])
            : stringValue(object["general_lastup"])

        return Novel(
            code: code.uppercased(),
            title: normalizedText(title),
            author: normalizedText(stringValue(object["writer"])),
            synopsis: normalizedText(stringValue(object["story"])),
            keywords: keywords,
            bigGenre: bigGenre,
            genreCode: intValue(object["genre"]),
            chapterCount: max(1, intValue(object["general_all_no"]) ?? 1),
            characterCount: intValue(object["length"]) ?? 0,
            favoriteCount: intValue(object["fav_novel_cnt"]) ?? 0,
            reviewCount: intValue(object["review_cnt"]) ?? 0,
            isShortStory: (intValue(object["noveltype"]) ?? 1) == 2,
            isCompleted: intValue(object["end"]) == 0,
            updatedAt: dateFormatter.date(from: updated),
            rankingPoint: intValue(object["global_point"]),
            rank: nil,
            firstPublishedAt: dateFormatter.date(from: stringValue(object["general_firstup"]))
        )
    }

    private func normalizedText(_ text: String) -> String {
        // The API returns HTML-escaped text (`&amp;`, `&quot;`), while the HTML
        // parser decodes entities. Without this the same work showed `&amp;` in
        // search/rankings and the real character on its chapter page.
        SyosetuParser.decodeEntities(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "｜", with: "|")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func stringValue(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
