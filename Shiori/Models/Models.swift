import Foundation

// MARK: - Genre

enum BigGenre: Int, Codable, CaseIterable, Identifiable, Sendable {
    case none = 0
    case romance = 1
    case fantasy = 2
    case literature = 3
    case scienceFiction = 4
    case other = 99
    case noGenre = 98

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .none: "未选择"
        case .romance: "恋爱"
        case .fantasy: "幻想"
        case .literature: "文学"
        case .scienceFiction: "科幻"
        case .other: "其他"
        case .noGenre: "不限类型"
        }
    }

    var japaneseLabel: String {
        switch self {
        case .none: "未選択"
        case .romance: "恋愛"
        case .fantasy: "ファンタジー"
        case .literature: "文芸"
        case .scienceFiction: "SF"
        case .other: "その他"
        case .noGenre: "ノンジャンル"
        }
    }

    var symbol: String {
        switch self {
        case .none: "circle.dashed"
        case .romance: "heart"
        case .fantasy: "sparkles"
        case .literature: "text.book.closed"
        case .scienceFiction: "moon.stars"
        case .other: "shuffle"
        case .noGenre: "circle.grid.2x2"
        }
    }
}

enum GenreCatalog {
    static let names: [Int: String] = [
        101: "异世界〔恋爱〕", 102: "恋爱", 103: "梦幻恋爱", 104: "校园恋爱",
        201: "异世界〔幻想〕", 202: "幻想", 203: "童话", 204: "科幻",
        301: "异世界〔文学〕", 302: "文学", 303: "历史", 304: "推理",
        305: "恐怖", 306: "纯文学", 307: "剧情",
        401: "异世界〔科幻〕", 402: "科幻", 403: "太空歌剧", 404: "赛博朋克",
        9901: "其他〔其他〕", 9902: "其他", 9903: "随笔", 9904: "诗歌",
        9801: "无类型",
    ]

    static func name(for code: Int) -> String {
        names[code] ?? BigGenre(rawValue: code / 100)?.label ?? "小说"
    }
}

// MARK: - Novel

struct Novel: Identifiable, Codable, Hashable, Sendable {
    var code: String
    var title: String
    /// Independent translated title for the app's current target language.
    /// The source title is never overwritten.
    var translatedTitle: String? = nil
    var translatedTitleLanguage: TranslationLanguage? = nil
    var author: String
    var synopsis: String
    var keywords: [String]
    var bigGenre: BigGenre
    var genreCode: Int?
    var chapterCount: Int
    var characterCount: Int
    var favoriteCount: Int
    var reviewCount: Int
    var isShortStory: Bool
    var isCompleted: Bool
    var updatedAt: Date?
    var rankingPoint: Int?
    var rank: Int?
    /// Narou's `general_firstup`: the year the work first appeared. Optional
    /// because older cached payloads predate this field.
    var firstPublishedAt: Date? = nil
    /// Official genre text from the commercialization catalog. Search API
    /// results leave this nil and use `genreCode`.
    var genreName: String? = nil

    var id: String { code }
    var genreLabel: String { genreName ?? GenreCatalog.name(for: genreCode ?? bigGenre.rawValue * 100) }
    var readingMinutes: Int { max(1, characterCount / 450) }

    /// A translated title is only valid for the language it was generated in.
    func translatedTitle(for language: TranslationLanguage) -> String? {
        guard translatedTitleLanguage == language else { return nil }
        let trimmed = translatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var webURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "ncode.syosetu.com"
        components.path = "/\(code.lowercased())/"
        return components.url ?? URL(fileURLWithPath: "/")
    }

    static func placeholder(code: String) -> Novel {
        Novel(
            code: code,
            title: "読み込み中",
            author: "—",
            synopsis: "",
            keywords: [],
            bigGenre: .fantasy,
            genreCode: nil,
            chapterCount: 0,
            characterCount: 0,
            favoriteCount: 0,
            reviewCount: 0,
            isShortStory: false,
            isCompleted: false,
            updatedAt: nil,
            rankingPoint: nil,
            rank: nil
        )
    }
}

// MARK: - Anime catalog

enum AnimeSeason: String, CaseIterable, Codable, Identifiable, Sendable {
    case winter
    case spring
    case summer
    case autumn

    var id: String { rawValue }
    var label: String {
        switch self {
        case .winter: "冬"
        case .spring: "春"
        case .summer: "夏"
        case .autumn: "秋"
        }
    }
}

struct AnimeCatalogEntry: Identifiable, Hashable, Sendable {
    var novel: Novel
    var year: Int
    var season: AnimeSeason
    var imageURL: URL?

    var id: String { "\(year)-\(season.rawValue)-\(novel.code)" }
}

struct AnimeCatalogPage: Sendable {
    var year: Int
    var years: [Int]
    var entries: [AnimeCatalogEntry]
    var seasonOrder: [AnimeSeason]
}

// MARK: - Table of contents

struct ChapterGroup: Identifiable, Codable, Hashable, Sendable {
    var title: String
    var chapters: [TOCChapter]
    /// Title plus the first chapter index: long works repeat section names
    /// (「番外編」 many times), and duplicate ids make SwiftUI render the wrong
    /// rows and expand every namesake group together.
    var id: String { "\(title)#\(chapters.first?.index ?? -1)" }
}

struct TOCChapter: Identifiable, Codable, Hashable, Sendable {
    var index: Int
    var title: String
    var updatedAt: Date?
    var group: String?
    var id: Int { index }
}

struct NovelDetail: Sendable {
    var novel: Novel
    var toc: [TOCChapter]

    var groups: [ChapterGroup] {
        var result: [ChapterGroup] = []
        // nil until the TOC produced a 章 heading; episodes before the first 章
        // fall back to the「正文」group, as they always have.
        var openSection: String?
        var current: [TOCChapter] = []

        func flush() {
            guard !current.isEmpty else { return }
            result.append(ChapterGroup(title: openSection ?? "正文", chapters: current))
            current = []
        }

        for chapter in toc {
            let named = chapter.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            // 小説家になろう paginates the TOC by 100 episodes and prints a 章
            // heading only on the page where that 章 begins. The continuation of
            // a section therefore arrives with an empty group; keep it inside the
            // open section instead of opening a phantom「正文」at every page break.
            if let named, !named.isEmpty {
                if named != openSection {
                    flush()
                    openSection = named
                }
            }
            current.append(chapter)
        }
        flush()
        return result
    }

    func chapter(at index: Int) -> TOCChapter? {
        toc.first(where: { $0.index == index })
    }
}

// MARK: - Chapter

enum ChapterTitleResolver {
    static func isBare(_ title: String, index: Int) -> Bool {
        let compact = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        guard !compact.isEmpty else { return true }
        return [
            "第\(index)話", "第\(index)话", "第\(index)章",
            "第\(index)話目", "第\(index)话目",
        ].contains(compact)
    }

    static func displayTitle(loaded: String, toc: String?, index: Int) -> String? {
        let loaded = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
        let toc = toc?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if loaded.isEmpty {
            return toc.isEmpty ? nil : toc
        }
        if isBare(loaded, index: index), !toc.isEmpty, !isBare(toc, index: index) {
            return toc
        }
        return loaded
    }

    static func preferred(loaded: String, toc: String?, index: Int) -> String {
        displayTitle(loaded: loaded, toc: toc, index: index) ?? "第 \(index) 话"
    }
}

struct Chapter: Codable, Hashable, Sendable {
    var novelCode: String
    var index: Int
    var title: String
    var group: String?
    var preface: [String]
    var paragraphs: [String]
    var afterword: [String]
    var fetchedAt: Date

    var readableParagraphs: [String] {
        preface + paragraphs + afterword
    }

    var plainText: String {
        readableParagraphs.joined(separator: "\n")
    }

    var characterCount: Int {
        plainText.count
    }
}

// MARK: - Library

enum ReadingStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case reading
    case planned
    case completed
    case paused
    case dropped

    var id: String { rawValue }

    var label: String {
        switch self {
        case .reading: "在读"
        case .planned: "想读"
        case .completed: "读完"
        case .paused: "搁置"
        case .dropped: "弃读"
        }
    }

    var symbol: String {
        switch self {
        case .reading: "book"
        case .planned: "bookmark"
        case .completed: "checkmark.circle"
        case .paused: "pause.circle"
        case .dropped: "xmark.circle"
        }
    }

    var tint: String {
        switch self {
        case .reading: "accent"
        case .planned: "gold"
        case .completed: "moss"
        case .paused: "secondary"
        case .dropped: "secondary"
        }
    }
}

struct ShelfBook: Identifiable, Codable, Hashable, Sendable {
    var novel: Novel
    var addedAt: Date
    var lastOpenedAt: Date?
    var status: ReadingStatus
    var lastChapterIndex: Int
    var lastPageIndex: Int
    var lastPageCount: Int
    var chapterProgress: Double
    var isPinned: Bool
    var note: String

    var id: String { novel.code }

    var progress: Double {
        guard novel.chapterCount > 0 else { return 0 }
        // Count the page currently on screen as read. This keeps the shelf
        // percentage intuitive (1 of 5 pages is not 0%).
        let withinChapter = lastPageCount > 0
            ? Double(min(lastPageIndex + 1, lastPageCount)) / Double(lastPageCount)
            : 0
        return min(1, (Double(max(0, lastChapterIndex - 1)) + withinChapter) / Double(novel.chapterCount))
    }

    var currentChapterLabel: String {
        lastChapterIndex > 0 ? "第 \(lastChapterIndex) 话" : "尚未开始"
    }

    static func new(_ novel: Novel, status: ReadingStatus = .planned) -> ShelfBook {
        ShelfBook(
            novel: novel,
            addedAt: .now,
            lastOpenedAt: nil,
            status: status,
            lastChapterIndex: 1,
            lastPageIndex: 0,
            lastPageCount: 0,
            chapterProgress: 0,
            isPinned: false,
            note: ""
        )
    }
}

// MARK: - Translation

enum TranslationLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case simplifiedChinese
    case traditionalChinese
    case english

    var id: String { rawValue }

    var promptName: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .english: "English"
        }
    }

    var shortLabel: String {
        switch self {
        case .simplifiedChinese: "简中"
        case .traditionalChinese: "繁中"
        case .english: "EN"
        }
    }

    var code: String {
        switch self {
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        case .english: "en"
        }
    }

    func chapterLabel(index: Int) -> String {
        switch self {
        case .simplifiedChinese: "第 \(index) 话"
        case .traditionalChinese: "第 \(index) 話"
        case .english: "Chapter \(index)"
        }
    }
}

enum ReadingMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case translation
    case bilingual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "原文"
        case .translation: "译文"
        case .bilingual: "左右对照"
        }
    }

    var symbol: String {
        switch self {
        case .original: "character.book.closed.ja"
        case .translation: "character.bubble"
        case .bilingual: "rectangle.split.2x1"
        }
    }
}

struct TranslatedParagraph: Identifiable, Codable, Hashable, Sendable {
    var source: String
    var target: String
    var id: Int { source.hashValue ^ target.hashValue }
}

struct ChapterTranslation: Codable, Hashable, Sendable {
    var novelCode: String
    var chapterIndex: Int
    var language: TranslationLanguage
    var paragraphs: [TranslatedParagraph]
    /// Title translation generated after the chapter glossary is resolved.
    /// Optional so translations cached before this step stay decodable.
    var translatedTitle: String? = nil
    var glossarySnapshot: [String: String]
    var modelName: String
    var createdAt: Date
    /// Added in cache policy v2. Optional so existing on-disk translations
    /// remain decodable; legacy entries fall back to the glossary snapshot.
    var sourceDigest: String? = nil
    var glossaryDigest: String? = nil
    /// Agent output is cached as a document with page-sized translation units.
    /// Units keep their paragraph map so the reader can render paragraphs while
    /// future versions can reuse or retry individual units.
    var units: [TranslationUnit]? = nil
    var pageCharacterBudget: Int? = nil
    var agentVersion: Int? = nil
    var autoGlossaryAdded: Int? = nil
    /// Paragraphs the model never produced output for. Non-zero means this
    /// document is usable but incomplete: the cache policy treats it as stale so
    /// a retranslation repairs it instead of keeping the gap forever.
    var incompleteParagraphs: Int? = nil

    var targetText: String {
        paragraphs.map(\.target).joined(separator: "\n\n")
    }
}

struct TranslationUnit: Identifiable, Codable, Hashable, Sendable {
    var index: Int
    var paragraphIndexes: [Int]
    var source: String
    var target: String
    /// How many preceding units were supplied to the model as context.
    var contextUnitCount: Int

    var id: Int { index }
}

// MARK: - Glossary

enum GlossaryScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case book
    case global

    var id: String { rawValue }
    var label: String { self == .book ? "本书私有术语" : "公共术语" }
}

enum GlossaryOrigin: String, Codable, Sendable {
    case manual
    case automatic
    case imported

    var label: String {
        switch self {
        case .manual: "手动"
        case .automatic: "自动"
        case .imported: "导入"
        }
    }
}

struct GlossaryTerm: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var novelCode: String?
    var source: String
    var target: String
    var note: String
    var isEnabled: Bool
    var origin: GlossaryOrigin
    var createdAt: Date
    var updatedAt: Date

    var scope: GlossaryScope { novelCode == nil ? .global : .book }

    init(
        id: UUID = UUID(),
        novelCode: String?,
        source: String,
        target: String = "",
        note: String = "",
        isEnabled: Bool = true,
        origin: GlossaryOrigin = .manual,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.novelCode = novelCode
        self.source = source
        self.target = target
        self.note = note
        self.isEnabled = isEnabled
        self.origin = origin
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct GlossarySuggestion: Identifiable, Hashable, Sendable {
    var id = UUID()
    var source: String
    var target: String
    var note: String
    var included: Bool = true
}

// MARK: - API DTOs

struct SearchFilters: Equatable, Sendable {
    var bigGenre: BigGenre?
    var order: SearchOrder = .hyoka
    var completion: CompletionFilter = .any
    var longOnly: Bool = false
}

enum SearchOrder: String, CaseIterable, Identifiable, Sendable {
    case new
    case firstup
    case hyoka
    case favnovelcnt
    case reviewcnt
    case weeklypoint
    case lengthdesc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .new: "最近更新"
        case .firstup: "初次连载"
        case .hyoka: "综合评分"
        case .favnovelcnt: "收藏最多"
        case .reviewcnt: "评论最多"
        case .weeklypoint: "本周热门"
        case .lengthdesc: "字数最多"
        }
    }

    var apiValue: String {
        // The API only accepts `generalfirstup`. Passing `firstup` is ignored
        // silently and falls back to 新着更新順, which made the sort look like it
        // did nothing while the chip claimed it was active.
        switch self {
        case .firstup: "generalfirstup"
        default: rawValue
        }
    }
}

enum CompletionFilter: String, CaseIterable, Identifiable, Sendable {
    case any
    case completed
    case ongoing

    var id: String { rawValue }

    var label: String {
        switch self {
        case .any: "不限状态"
        case .completed: "已完结"
        case .ongoing: "连载中"
        }
    }
}

struct SearchPage: Sendable {
    var novels: [Novel]
    var totalCount: Int
    var page: Int
    var pageSize: Int

    var hasMore: Bool { page * pageSize < totalCount }
}

// MARK: - Navigation

struct ReaderRequest: Identifiable, Hashable {
    var id = UUID()
    var novel: Novel
    var chapterIndex: Int = 1
    var pageIndex: Int = 0
    /// Fractional position the saved page index represented, plus the page count
    /// it was recorded against. A different layout between sessions moves the
    /// same text to a different page index, so the raw index alone is unreliable.
    var pageProgress: Double? = nil
    var savedPageCount: Int? = nil
    var initialMode: ReadingMode = .original
    var targetLanguage: TranslationLanguage = .simplifiedChinese
}

struct SearchIntent: Equatable {
    var query: String
    var bigGenre: BigGenre?
}

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case home
    case recommendations
    case rankings
    case anime
    case search
    case bookshelf
    case library
    case glossary
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .home: "首页"
        case .recommendations: "推荐"
        case .rankings: "排行榜"
        case .anime: "动画化"
        case .search: "搜索"
        case .bookshelf: "书架"
        case .library: "书籍管理"
        case .glossary: "术语表"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .recommendations: "sparkles"
        case .rankings: "chart.bar.xaxis"
        case .anime: "play.tv"
        case .search: "magnifyingglass"
        case .bookshelf: "books.vertical"
        case .library: "square.grid.2x2"
        case .glossary: "character.book.closed"
        case .settings: "gearshape"
        }
    }



    static var phoneTabs: [AppSection] {
        [.home, .recommendations, .search, .bookshelf, .library]
    }
}

// MARK: - Chapter range selection

/// Multi-selection of chapters, shared by the work page's inline TOC, the
/// expanded TOC page and the reader's TOC drawer.
///
/// Selection is deliberately simple: tap rows, or grow a contiguous run forward
/// from the anchor with the 10 / 20 / 50 shortcuts. The anchor is the chapter the
/// user touched last, so "后 20 章" always means "the twenty starting here".
struct ChapterSelection: Equatable {
    private(set) var indexes: Set<Int> = []
    private(set) var anchor: Int?

    var isEmpty: Bool { indexes.isEmpty }
    var count: Int { indexes.count }

    func contains(_ index: Int) -> Bool { indexes.contains(index) }

    mutating func toggle(_ index: Int) {
        if indexes.contains(index) {
            indexes.remove(index)
            if anchor == index { anchor = indexes.max() }
        } else {
            indexes.insert(index)
            anchor = index
        }
    }

    /// Adds `length` chapters starting at the anchor (inclusive), so tapping
    /// "后 10" on chapter 3 selects 3–12. Falls back to the first selected
    /// chapter, then to the start of the book.
    mutating func extendForward(length: Int, order: [Int]) {
        guard !order.isEmpty else { return }
        let startPosition: Int
        if let anchor, let position = order.firstIndex(of: anchor) {
            startPosition = position
        } else if let position = indexes.compactMap({ order.firstIndex(of: $0) }).max() {
            startPosition = position
        } else {
            startPosition = 0
        }
        let end = min(order.count, startPosition + max(1, length))
        indexes.formUnion(order[startPosition..<end])
        anchor = order[startPosition]
    }

    mutating func selectAll(_ order: [Int]) {
        indexes.formUnion(order)
        if anchor == nil { anchor = order.first }
    }

    mutating func clear() {
        indexes.removeAll()
        anchor = nil
    }
}
