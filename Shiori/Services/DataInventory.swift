import Foundation

struct ManagedTranslation: Identifiable, Sendable {
    let language: TranslationLanguage
    let bytes: Int64

    var id: String { language.rawValue }
}

struct ManagedChapter: Identifiable, Sendable {
    let index: Int
    let title: String
    let isCached: Bool
    let isPinned: Bool
    let translations: [ManagedTranslation]

    var id: Int { index }
    var bytes: Int64 { translations.reduce(0) { $0 + $1.bytes } }
}

struct ManagedBook: Identifiable, Sendable {
    let code: String
    let title: String
    let author: String
    let isInLibrary: Bool
    let cachedChapterCount: Int
    let chapterBytes: Int64
    let hasTOC: Bool
    let tocBytes: Int64
    let translationFileCount: Int
    let translationBytes: Int64
    let glossaryCount: Int
    let glossaryBytes: Int64
    let chapters: [ManagedChapter]

    var id: String { code }

    var translationChapterCount: Int { chapters.count }

    var totalBytes: Int64 {
        chapterBytes + tocBytes + translationBytes + glossaryBytes
    }
}

@MainActor
enum DataInventory {
    static func snapshot(chapterCache: ChapterCache,
                         translationStore: TranslationStore,
                         glossary: GlossaryStore,
                         library: LibraryStore) async -> [ManagedBook] {
        var metadata: [String: ShelfBook] = [:]
        for book in library.books {
            metadata[AppFiles.safeCode(book.novel.code)] = book
        }

        let chapterCodes = await chapterCache.bookCodes()
        let tocCodes = await chapterCache.tocCodes()
        let translationCodes = await translationStore.codes()
        let glossaryCodes = glossary.privateCodes

        let codes = Set(chapterCodes + tocCodes + translationCodes + glossaryCodes + Array(metadata.keys))
        let chapterSizes = await chapterCache.bookSizes()

        var result: [ManagedBook] = []
        for code in codes {
            let toc = await chapterCache.loadTOC(code: code) ?? []
            var tocTitles: [Int: String] = [:]
            for chapter in toc {
                tocTitles[chapter.index] = chapter.title
            }

            let cachedIndexes = Set(await chapterCache.cachedIndexes(code: code))
            let pinned = await chapterCache.pinnedIndexes(code: code)
            let entries = await translationStore.entries(code: code)
            let grouped = Dictionary(grouping: entries, by: \.index)

            let chapters = grouped.keys.sorted().map { index -> ManagedChapter in
                let translations = (grouped[index] ?? []).map {
                    ManagedTranslation(language: $0.language, bytes: $0.bytes)
                }
                return ManagedChapter(
                    index: index,
                    title: tocTitles[index] ?? "第 \(index) 话",
                    isCached: cachedIndexes.contains(index),
                    isPinned: pinned.contains(index),
                    translations: translations
                )
            }

            let shelf = metadata[code]
            let translationBytes = entries.reduce(Int64(0)) { $0 + $1.bytes }
            let chapterBytes = chapterSizes[code] ?? 0
            let tocBytes = await chapterCache.tocSize(code: code)
            let glossaryBytes = glossary.privateGlossarySize(code: code)
            result.append(ManagedBook(
                code: code,
                title: shelf?.novel.title ?? "作品 \(code)",
                author: shelf?.novel.author ?? "",
                isInLibrary: shelf != nil,
                cachedChapterCount: cachedIndexes.count,
                chapterBytes: chapterBytes,
                hasTOC: !toc.isEmpty,
                tocBytes: tocBytes,
                translationFileCount: entries.count,
                translationBytes: translationBytes,
                glossaryCount: glossary.privateTerms(for: code).count,
                glossaryBytes: glossaryBytes,
                chapters: chapters
            ))
        }

        return result.sorted { lhs, rhs in
            if lhs.isInLibrary != rhs.isInLibrary { return lhs.isInLibrary }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}
