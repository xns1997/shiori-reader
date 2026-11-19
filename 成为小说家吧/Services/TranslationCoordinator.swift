import Foundation
import Observation

@MainActor
@Observable
final class TranslationCoordinator {
    enum Activity: Equatable {
        case idle
        case preparingModel
        case readingForTerms
        case resolvingTerms
        case translating
        case extractingTerms
        case finished
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .preparingModel, .readingForTerms, .resolvingTerms, .translating, .extractingTerms: true
            default: false
            }
        }

        var label: String {
            switch self {
            case .idle: ""
            case .preparingModel: "正在加载本地模型…"
            case .readingForTerms: "正在通读原文、整理术语…"
            case .resolvingTerms: "正在补全本书私有术语…"
            case .translating: "正在翻译…"
            case .extractingTerms: "正在提取术语…"
            case .finished: "完成"
            case .failed(let message): message
            }
        }
    }

    private(set) var activity: Activity = .idle
    private(set) var progress: Double = 0
    private(set) var progressText: String = ""
    var lastError: String?

    private let backend = LocalLlamaBackend()
    private let modelStore: ModelStore
    private var cancelled = false
    private var generationSerial = 0

    private static var defaultContextLength: Int {
        #if os(macOS)
        16_384
        #else
        8_192
        #endif
    }

    var contextLength: Int = UserDefaults.standard.object(forKey: "translation.contextLength") as? Int ?? TranslationCoordinator.defaultContextLength {
        didSet {
            UserDefaults.standard.set(contextLength, forKey: "translation.contextLength")
        }
    }

    init(modelStore: ModelStore) {
        self.modelStore = modelStore
    }

    var isModelLoaded: Bool {
        get async { await backend.isLoaded }
    }

    func cancel() {
        cancelled = true
        generationSerial += 1
        Task { await backend.cancelGeneration() }
        activity = .idle
        progressText = "已取消"
    }

    func unload() {
        Task { await backend.unload() }
        modelStore.loadState = .idle
        activity = .idle
    }

    func prepareModel() async throws {
        guard let model = modelStore.model else { throw TranslationError.noModel }
        if await backend.matches(modelURL: model.url, contextLength: contextLength) { return }
        modelStore.markLoading()
        activity = .preparingModel
        progress = 0
        progressText = ""
        do {
            try await backend.load(modelURL: model.url, contextLength: contextLength)
            modelStore.markReady()
            activity = .idle
        } catch {
            modelStore.markFailed(error)
            activity = .failed(error.localizedDescription)
            throw error
        }
    }

    func translate(chapter: Chapter,
                   novel: Novel,
                   language: TranslationLanguage,
                   glossary: [String: String],
                   modelName: String) async throws -> ChapterTranslation {
        guard modelStore.model != nil else { throw TranslationError.noModel }
        let serial = generationSerial
        cancelled = false
        lastError = nil
        try await prepareModel()
        guard serial == generationSerial else { throw TranslationError.cancelled }

        let paragraphs = chapter.readableParagraphs
        let chunks = TranslationPlanner.chunks(for: paragraphs)
        guard !chunks.isEmpty else { throw TranslationError.invalidResponse }

        activity = .translating
        progress = 0
        progressText = "0 / \(chunks.count) 段"
        var translatedByIndex: [Int: String] = [:]

        do {
            for (chunkIndex, chunk) in chunks.enumerated() {
                guard !cancelled, serial == generationSerial else { throw TranslationError.cancelled }
                try Task.checkCancellation()

                var outputs = try await translateChunk(
                    chunk,
                    language: language,
                    glossary: glossary,
                    novel: novel
                )

                if outputs.count != chunk.pieces.count {
                    // Fall back to one request per paragraph when the model
                    // doesn't preserve the segment markers.
                    outputs = []
                    for piece in chunk.pieces {
                        let single = TranslationChunk(pieces: [piece])
                        let output = try await translateChunk(
                            single,
                            language: language,
                            glossary: glossary,
                            novel: novel
                        ).first ?? ""
                        outputs.append(output)
                    }
                }

                for (piece, output) in zip(chunk.pieces, outputs) {
                    let normalized = TranslationPlanner.normalizeTargetText(output)
                    let cleaned = TranslationPlanner.enforceGlossary(normalized, glossary: glossary)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { continue }
                    if let existing = translatedByIndex[piece.paragraphIndex], !existing.isEmpty {
                        translatedByIndex[piece.paragraphIndex] = existing + cleaned
                    } else {
                        translatedByIndex[piece.paragraphIndex] = cleaned
                    }
                }

                progress = Double(chunkIndex + 1) / Double(chunks.count)
                progressText = "\(chunkIndex + 1) / \(chunks.count) 段"
            }

            var translatedParagraphs: [TranslatedParagraph] = []
            for (index, paragraph) in paragraphs.enumerated() {
                let source = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty else { continue }
                let target = translatedByIndex[index] ?? ""
                translatedParagraphs.append(TranslatedParagraph(source: source, target: target))
            }

            guard translatedParagraphs.contains(where: { !$0.target.isEmpty }) else {
                throw TranslationError.invalidResponse
            }

            activity = .finished
            progress = 1
            progressText = "翻译完成"
            return ChapterTranslation(
                novelCode: chapter.novelCode,
                chapterIndex: chapter.index,
                language: language,
                paragraphs: translatedParagraphs,
                glossarySnapshot: glossary,
                modelName: modelName,
                createdAt: .now
            )
        } catch is CancellationError {
            activity = .idle
            throw TranslationError.cancelled
        } catch {
            if cancelled || serial != generationSerial {
                activity = .idle
                throw TranslationError.cancelled
            }
            activity = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            throw error
        }
    }

    /// How many source units can safely be shown as context. This is derived
    /// from the configured llama context window (tokens) and leaves room for
    /// the current unit, instructions, glossary, and the output token budget.
    private var contextUnitLimit: Int {
        max(2, min(10, contextLength / 2_000))
    }

    /// Selects a small context set by term overlap, then recency. Pure
    /// recency can carry an unrelated scene into the current page; pure
    /// retrieval loses discourse flow. The score combines both.
    private func precedingContext(from units: [TranslationUnit],
                                  currentText: String,
                                  glossary: [String: String]) -> String {
        guard !units.isEmpty else { return "" }
        let characterBudget = max(1_400, Int(Double(contextLength) * 0.5))
        let currentKeys = glossary.keys.filter { currentText.contains($0) }

        let scored = units.enumerated().map { offset, unit -> (offset: Int, unit: TranslationUnit, score: Double) in
            let overlap = currentKeys.reduce(0) { count, key in
                count + (unit.source.contains(key) ? 1 : 0)
            }
            let recency = Double(offset + 1) / Double(units.count)
            return (offset, unit, Double(overlap) * 10 + recency)
        }
        .sorted { $0.score > $1.score }

        var selected: [(offset: Int, unit: TranslationUnit)] = []
        var used = 0
        for item in scored {
            let source = item.unit.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { continue }
            let target = item.unit.target.trimmingCharacters(in: .whitespacesAndNewlines)
            let weight = source.count + target.count
            if !selected.isEmpty, used + weight > characterBudget { continue }
            selected.append((item.offset, item.unit))
            used += weight
            if selected.count >= contextUnitLimit { break }
        }
        selected.sort { $0.offset < $1.offset }

        return selected.map { item in
            let source = item.unit.source.trimmingCharacters(in: .whitespacesAndNewlines)
            var block = "【原文】\(source)"
            let target = item.unit.target.trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty {
                block += "\n【译文】\(target)"
            }
            return block
        }.joined(separator: "\n\n")
    }

    private func translateChunk(_ chunk: TranslationChunk,
                                language: TranslationLanguage,
                                glossary: [String: String],
                                novel: Novel,
                                precedingContext: String = "") async throws -> [String] {
        let prompt = TranslationPlanner.translationPrompt(
            pieces: chunk.pieces,
            language: language,
            glossary: glossary,
            novelTitle: novel.title,
            genre: novel.genreLabel,
            precedingContext: precedingContext
        )
        let output = try await backend.generate(prompt: prompt, maxTokens: 1600)
        if chunk.pieces.count == 1 {
            return [TranslationPlanner.parseSegmented(output, expectedCount: 1)?.first ?? output]
        }
        return TranslationPlanner.parseSegmented(output, expectedCount: chunk.pieces.count) ?? []
    }

    private struct AgentTerm {
        var source: String
        var target: String
        var note: String
        var frequency: Int
    }

    /// Glossaries should carry names, places, titles and domain terms, not
    /// every common noun. Generic nouns must recur in the chapter to qualify.
    private func shouldAutoGlossarize(_ term: AgentTerm) -> Bool {
        let importantKinds = ["人名", "地名", "组织", "称号", "身份", "设定", "拟声", "片假名"]
        if importantKinds.contains(where: { term.note.contains($0) }) { return true }
        return term.frequency >= 2
    }

    /// Translation agent:
    /// 1. reads the complete chapter and collects possible terminology;
    /// 2. resolves missing terms and writes them into the book-private glossary;
    /// 3. translates page-sized units with the previous two units as source context;
    /// 4. returns a structured, cacheable document with per-unit records.
    func translateChapterWithAgent(chapter: Chapter,
                                   novel: Novel,
                                   language: TranslationLanguage,
                                   glossaryStore: GlossaryStore,
                                   pageCharacterBudget: Int,
                                   modelName: String) async throws -> ChapterTranslation {
        guard modelStore.model != nil else { throw TranslationError.noModel }
        let serial = generationSerial
        cancelled = false
        lastError = nil
        try await prepareModel()
        try ensureAgentActive(serial)

        let paragraphs = chapter.readableParagraphs
        let fullText = paragraphs.joined(separator: "\n")
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.invalidResponse
        }
        let pageBudget = max(500, min(900, pageCharacterBudget))
        var addedTerms = 0

        do {
            activity = .readingForTerms
            progress = 0.02
            progressText = "通读原文，识别术语…"

            var candidates: [String: AgentTerm] = [:]

            func addCandidate(_ suggestion: GlossarySuggestion) {
                let source = TranslationPlanner.trimTermQuotes(suggestion.source)
                let isName = suggestion.note.contains("人名")
                let isValid = isName
                    ? TranslationPlanner.looksLikeProperName(source)
                    : TranslationPlanner.looksLikeTerm(source)
                guard isValid, fullText.contains(source) else { return }
                let key = source.lowercased()
                let proposedTarget = TranslationPlanner.normalizeTermTarget(suggestion.target)
                let target = TranslationPlanner.isUsableTermTarget(proposedTarget, source: source)
                    ? proposedTarget
                    : ""
                let note = suggestion.note.isEmpty ? "智能体从原文提取" : suggestion.note
                if var existing = candidates[key] {
                    if existing.target.isEmpty, !target.isEmpty { existing.target = target }
                    if existing.note.isEmpty { existing.note = note }
                    candidates[key] = existing
                } else {
                    let frequency = fullText.components(separatedBy: source).count - 1
                    candidates[key] = AgentTerm(
                        source: source,
                        target: target,
                        note: note,
                        frequency: frequency
                    )
                }
            }

            for suggestion in HeuristicTermExtractor.extract(from: fullText, limit: 96) {
                addCandidate(suggestion)
            }

            // Let the model inspect the chapter in bounded chunks as well.
            // The parser only accepts explicit `source|target|note` rows, so
            // an echoing or malformed model response simply falls back to the
            // deterministic candidates.
            activity = .readingForTerms
            progress = 0.12
            // The deterministic scanner is high-recall. Only ask the 2B model
            // to add candidates when the scanner found almost nothing; this
            // avoids four expensive calls that usually echo the source.
            if candidates.count < 8 {
                var extractionStart = fullText.startIndex
                var extractionChunk = 0
                while extractionStart < fullText.endIndex, extractionChunk < 4 {
                    try ensureAgentActive(serial)
                    let extractionEnd = fullText.index(
                        extractionStart,
                        offsetBy: 6_000,
                        limitedBy: fullText.endIndex
                    ) ?? fullText.endIndex
                    let extractionText = String(fullText[extractionStart..<extractionEnd])
                    let prompt = TranslationPlanner.termExtractionPrompt(
                        text: extractionText,
                        novelTitle: novel.title,
                        language: language
                    )
                    do {
                        let output = try await backend.generate(prompt: prompt, maxTokens: 1_200)
                        try ensureAgentActive(serial)
                        for suggestion in TranslationPlanner.parseExtractedTerms(output) {
                            addCandidate(suggestion)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Terminology extraction is best-effort. A malformed
                        // response must not prevent the chapter translation.
                    }
                    extractionStart = extractionEnd
                    extractionChunk += 1
                    progress = 0.12 + 0.16 * Double(extractionChunk) / 4
                    progressText = "全文扫描 · 第 \(extractionChunk) 段"
                }

            }

            progress = 0.32
            progressText = "全文扫描完成，查询术语…"

            let existingMap = glossaryStore.glossaryMap(for: novel.code)
            var missing = candidates.values
                .filter { existingMap[$0.source] == nil && shouldAutoGlossarize($0) }
                .sorted {
                    if $0.frequency != $1.frequency { return $0.frequency > $1.frequency }
                    return $0.source.localizedStandardCompare($1.source) == .orderedAscending
                }
            if missing.count > 48 { missing = Array(missing.prefix(48)) }

            if !missing.isEmpty {
                activity = .resolvingTerms
                progress = 0.36
                progressText = "查询公共与本书私有术语…"

                let unresolved = missing.filter { $0.target.isEmpty }
                var resolvedTargets: [String: String] = [:]

                func acceptable(_ target: String, for candidate: AgentTerm) -> Bool {
                    guard TranslationPlanner.isUsableTermTarget(target, source: candidate.source) else {
                        return false
                    }
                    guard target.count <= max(4, candidate.source.count * 2) else { return false }
                    guard target == candidate.source else { return true }
                    if candidate.note.contains("人名") { return true }
                    // These Chinese-compatible title characters are commonly
                    // identical in Japanese and Chinese; generic, not per-book.
                    let titleCharacters = CharacterSet(charactersIn: "妃王帝官宦侍女公侯伯子男卿殿陛")
                    return candidate.note.contains("称号")
                        && candidate.source.unicodeScalars.contains { titleCharacters.contains($0) }
                }

                func collectPairs(_ output: String,
                                  candidates: [AgentTerm]) {
                    let pairs = TranslationPlanner.parseTermPairs(
                        output,
                        expectedSources: candidates.map(\.source)
                    )
                    let byKey = Dictionary(
                        pairs.map { (TranslationPlanner.normalizeTermKey($0.key), $0.value) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    for candidate in candidates {
                        guard resolvedTargets[candidate.source] == nil,
                              let raw = byKey[TranslationPlanner.normalizeTermKey(candidate.source)] else {
                            continue
                        }
                        let target = TranslationPlanner.normalizeTermTarget(raw)
                        if acceptable(target, for: candidate) {
                            resolvedTargets[candidate.source] = target
                        }
                    }
                }

                // Source echo in `原词|译名` rows makes batch alignment
                // verifiable; row-order-only output is too brittle for a 2B model.
                var batchStart = 0
                while batchStart < unresolved.count {
                    try ensureAgentActive(serial)
                    let end = min(batchStart + 6, unresolved.count)
                    let batch = Array(unresolved[batchStart..<end])
                    let entries = batch.map {
                        (source: $0.source,
                         context: contextSnippet(for: $0.source, in: fullText),
                         note: $0.note)
                    }
                    let prompt = TranslationPlanner.termDecisionPrompt(
                        entries: entries,
                        language: language,
                        novelTitle: novel.title
                    )
                    do {
                        let output = try await backend.generate(prompt: prompt, maxTokens: 600)
                        try ensureAgentActive(serial)
                        collectPairs(output, candidates: batch)
                    } catch {
                        try ensureAgentActive(serial)
                    }
                    batchStart = end
                    progress = 0.36 + 0.08 * (Double(batchStart) / Double(max(1, unresolved.count)))
                    progressText = "补全术语 \(batchStart) / \(unresolved.count)"
                }

                // Structured single-term repair for rows the batch contract
                // dropped. No novel-specific dictionary is used.
                for (index, candidate) in unresolved.enumerated()
                where resolvedTargets[candidate.source] == nil {
                    try ensureAgentActive(serial)
                    let prompt = TranslationPlanner.termTranslationPrompt(
                        entries: [(source: candidate.source, note: candidate.note)],
                        language: language,
                        novelTitle: novel.title
                    )
                    do {
                        let output = try await backend.generate(prompt: prompt, maxTokens: 220)
                        try ensureAgentActive(serial)
                        collectPairs(output, candidates: [candidate])
                    } catch {
                        try ensureAgentActive(serial)
                    }
                    progress = 0.44 + 0.02 * (Double(index + 1) / Double(max(1, unresolved.count)))
                    progressText = "校正术语 \(index + 1) / \(unresolved.count)"
                }

                for candidate in unresolved where resolvedTargets[candidate.source] == nil {
                    if let simplified = TranslationPlanner.simplifiedKanji(candidate.source),
                       acceptable(simplified, for: candidate) {
                        resolvedTargets[candidate.source] = simplified
                    }
                }

                var suggestions: [GlossarySuggestion] = []
                for var candidate in missing {
                    let typeNote = candidate.note
                    if candidate.target.isEmpty {
                        candidate.target = resolvedTargets[candidate.source] ?? ""
                        if typeNote.isEmpty {
                            candidate.note = "智能体确定译名"
                        }
                    }
                    candidate.target = TranslationPlanner.normalizeTermTarget(candidate.target)
                    guard TranslationPlanner.isUsableTermTarget(candidate.target, source: candidate.source) else {
                        continue
                    }
                    // Never let a hallucinated book title become a glossary term.
                    guard candidate.target != TranslationPlanner.normalizeTermTarget(novel.title) else {
                        continue
                    }
                    guard candidate.target.count <= max(4, candidate.source.count * 2) else {
                        continue
                    }
                    if candidate.target == candidate.source {
                        let titleCharacters = CharacterSet(charactersIn: "妃王帝官宦侍女公侯伯子男卿殿陛")
                        let compatibleTitle = candidate.note.contains("称号")
                            && candidate.source.unicodeScalars.contains { titleCharacters.contains($0) }
                        guard candidate.note.contains("人名") || compatibleTitle else { continue }
                    }
                    suggestions.append(GlossarySuggestion(
                        source: candidate.source,
                        target: candidate.target,
                        note: candidate.note
                    ))
                }
                let merged = glossaryStore.mergeAgentTerms(suggestions, novelCode: novel.code)
                addedTerms = merged.added + merged.updated
                if addedTerms > 0 { glossaryStore.saveNow() }
            }

            let glossary = glossaryStore.glossaryMap(for: novel.code)
            // Only inject terms that actually occur in this chapter; the full
            // map is still stored for cache validation.
            let promptGlossary = glossary.filter { fullText.contains($0.key) }
            let unitsPlan = TranslationPlanner.chunks(for: paragraphs, maxCharacters: pageBudget)
            guard !unitsPlan.isEmpty else { throw TranslationError.invalidResponse }

            activity = .translating
            progress = 0.48
            progressText = "0 / \(unitsPlan.count) 页"
            var translatedByParagraph: [Int: String] = [:]
            var units: [TranslationUnit] = []

            for (unitIndex, chunk) in unitsPlan.enumerated() {
                try ensureAgentActive(serial)
                let unitSource = chunk.pieces.map(\.text).joined(separator: "\n")
                let unitGlossary = promptGlossary.filter { unitSource.contains($0.key) }
                let context = precedingContext(
                    from: units,
                    currentText: unitSource,
                    glossary: unitGlossary
                )
                var outputs = try await translateUnitOutputs(
                    chunk,
                    language: language,
                    glossary: unitGlossary,
                    novel: novel,
                    precedingContext: context
                )

                // Some models repeat the context in their answer. If the unit
                // output is implausibly longer than its source, retry without
                // context rather than caching the contamination.
                let sourceChars = chunk.pieces.reduce(0) { $0 + $1.text.count }
                let outputChars = outputs.reduce(0) { $0 + $1.count }
                if !context.isEmpty, outputChars > sourceChars * 4 + 200 {
                    outputs = try await translateUnitOutputs(
                        chunk,
                        language: language,
                        glossary: unitGlossary,
                        novel: novel,
                        precedingContext: ""
                    )
                }

                var unitTargets: [Int: String] = [:]
                var orderedIndexes: [Int] = []
                for (piece, output) in zip(chunk.pieces, outputs) {
                    let normalized = TranslationPlanner.normalizeTargetText(output)
                    let cleaned = TranslationPlanner.enforceGlossary(normalized, glossary: unitGlossary)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { continue }
                    if unitTargets[piece.paragraphIndex] == nil {
                        orderedIndexes.append(piece.paragraphIndex)
                        unitTargets[piece.paragraphIndex] = cleaned
                    } else {
                        unitTargets[piece.paragraphIndex] = (unitTargets[piece.paragraphIndex] ?? "") + cleaned
                    }
                }

                for (paragraphIndex, target) in unitTargets {
                    if let existing = translatedByParagraph[paragraphIndex], !existing.isEmpty {
                        translatedByParagraph[paragraphIndex] = existing + target
                    } else {
                        translatedByParagraph[paragraphIndex] = target
                    }
                }

                units.append(TranslationUnit(
                    index: unitIndex,
                    paragraphIndexes: orderedIndexes,
                    source: chunk.pieces.map(\.text).joined(separator: "\n\n"),
                    target: orderedIndexes.compactMap { unitTargets[$0] }.joined(separator: "\n\n"),
                    contextUnitCount: min(contextUnitLimit, unitIndex)
                ))
                progress = 0.48 + 0.50 * (Double(unitIndex + 1) / Double(unitsPlan.count))
                progressText = "翻译 \(unitIndex + 1) / \(unitsPlan.count) 页"
            }

            var translatedParagraphs: [TranslatedParagraph] = []
            for (index, paragraph) in paragraphs.enumerated() {
                let source = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty else { continue }
                translatedParagraphs.append(TranslatedParagraph(
                    source: source,
                    target: translatedByParagraph[index] ?? ""
                ))
            }
            guard translatedParagraphs.contains(where: { !$0.target.isEmpty }) else {
                throw TranslationError.invalidResponse
            }

            var result = ChapterTranslation(
                novelCode: chapter.novelCode,
                chapterIndex: chapter.index,
                language: language,
                paragraphs: translatedParagraphs,
                glossarySnapshot: glossary,
                modelName: modelName,
                createdAt: .now
            )
            result.sourceDigest = CacheDigest.text(chapter.plainText)
            result.glossaryDigest = CacheDigest.glossary(glossary)
            result.units = units
            result.pageCharacterBudget = pageBudget
            result.agentVersion = 1
            result.autoGlossaryAdded = addedTerms
            activity = .finished
            progress = 1
            progressText = addedTerms > 0
                ? "翻译完成 · 补充 \(addedTerms) 条私有术语"
                : "翻译完成"
            return result
        } catch is CancellationError {
            activity = .idle
            throw TranslationError.cancelled
        } catch {
            if cancelled || serial != generationSerial {
                activity = .idle
                throw TranslationError.cancelled
            }
            activity = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            throw error
        }
    }

    private func isKanjiOnly(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || scalar.value == 0x3005
        }
    }

    private func ensureAgentActive(_ serial: Int) throws {
        guard !cancelled, serial == generationSerial else {
            throw TranslationError.cancelled
        }
        try Task.checkCancellation()
    }

    private func contextSnippet(for source: String, in text: String, radius: Int = 100) -> String {
        guard !source.isEmpty else { return "" }
        var snippets: [String] = []
        var searchStart = text.startIndex
        while snippets.count < 2, searchStart < text.endIndex,
              let range = text.range(of: source, range: searchStart..<text.endIndex) {
            let start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex)
                ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex)
                ?? text.endIndex
            let snippet = String(text[start..<end])
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !snippets.contains(snippet) { snippets.append(snippet) }
            searchStart = range.upperBound
        }
        return snippets.joined(separator: " … ")
    }

    private func translateUnitOutputs(_ chunk: TranslationChunk,
                                      language: TranslationLanguage,
                                      glossary: [String: String],
                                      novel: Novel,
                                      precedingContext: String) async throws -> [String] {
        var outputs = try await translateChunk(
            chunk,
            language: language,
            glossary: glossary,
            novel: novel,
            precedingContext: precedingContext
        )
        if outputs.count != chunk.pieces.count {
            // The model ignored the segment markers. Retry one piece at a
            // time without context so the context cannot be echoed into the
            // cached unit.
            outputs = []
            for piece in chunk.pieces {
                let single = TranslationChunk(pieces: [piece])
                let output = try await translateChunk(
                    single,
                    language: language,
                    glossary: glossary,
                    novel: novel,
                    precedingContext: ""
                ).first ?? ""
                outputs.append(output)
            }
        }
        return outputs
    }

    func extractTerms(sourceText: String,
                      novel: Novel,
                      language: TranslationLanguage) async throws -> [GlossarySuggestion] {
        guard modelStore.model != nil else { throw TranslationError.noModel }
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.invalidResponse
        }
        let serial = generationSerial
        cancelled = false
        try await prepareModel()
        guard serial == generationSerial else { throw TranslationError.cancelled }

        activity = .extractingTerms
        progress = 0.2
        progressText = "正在扫描候选术语…"

        var suggestions = HeuristicTermExtractor.extract(from: sourceText, limit: 40)
        guard !suggestions.isEmpty else {
            activity = .failed("没有扫描到明显的专有名词")
            throw TranslationError.invalidResponse
        }

        progress = 0.45
        progressText = "正在由本地模型建议译名…"
        do {
            let prompt = TranslationPlanner.termTranslationPrompt(
                entries: suggestions.map { (source: $0.source, note: $0.note) },
                language: language,
                novelTitle: novel.title
            )
            let output = try await backend.generate(prompt: prompt, maxTokens: 900)
            let translations = TranslationPlanner.parseTermTranslations(output, expected: suggestions.count)
            if translations.count == suggestions.count {
                for index in suggestions.indices {
                    let target = TranslationPlanner.normalizeTargetText(translations[index])
                    suggestions[index].target = target
                    suggestions[index].note = "本地模型建议译名，请校对"
                }
            } else {
                suggestions = suggestions.map {
                    var item = $0
                    item.note = "候选词，请填写译名"
                    return item
                }
            }
        } catch is CancellationError {
            activity = .idle
            throw TranslationError.cancelled
        } catch {
            // Term candidates are still useful without model targets.
            suggestions = suggestions.map {
                var item = $0
                item.note = "候选词，请填写译名"
                return item
            }
        }

        progress = 1
        progressText = "提取到 \(suggestions.count) 条候选术语"
        activity = .finished
        return suggestions
    }
}

// MARK: - Heuristic fallback

enum HeuristicTermExtractor {
    static let stopWords: Set<String> = [
        "そして", "しかし", "だから", "ところが", "それでも", "なぜなら",
        "ありがとう", "ごめんなさい", "お願い", "ください", "ましょう",
        "スマートフォン", "インターネット", "コンピューター", "テレビ",
        "パーティー", "レベル", "ポイント", "アイテム", "モンスター",
        "ドラゴン", "ゴブリン", "スライム", "ヒューマン", "エルフ",
        "クラス", "スキル", "ステータス", "ゲーム", "プレイヤー",
        "プロローグ", "エピローグ", "シーン", "ページ", "タイトル",
        "みんな", "ちょっと", "やっぱり", "たぶん", "きっと",
        "少年", "少女", "生徒", "先生", "男子", "女子", "三人", "一人", "四人", "二人",
        "自分", "相手", "声", "手", "目", "顔", "床", "教室", "学校", "公園", "校舎",
        "荷物", "笑顔", "時間", "場所", "気持ち", "視線", "表情", "言葉", "身体",
        "頭", "首", "腕", "足", "胸", "心", "夜", "朝", "昼", "今", "前", "後",
        "中", "上", "下", "外", "内", "間", "方", "人", "物", "事", "者", "全員",
        "彼", "彼女", "僕", "俺", "私", "わたし", "ぼく", "おれ", "あなた", "君",
    ]

    private static let roleTokens: [String] = [
        "皇帝", "皇后", "妃", "妃嬪", "下妃", "中妃", "上妃", "下級妃",
        "女官", "宦官", "下女", "侍女", "王", "王子", "王女", "殿下", "陛下",
        "公爵", "侯爵", "伯爵", "子爵", "男爵", "卿", "姫", "姫君",
        "医者", "医師", "騎士", "冒険者", "勇者", "魔王", "聖女", "貴族", "平民", "奴隷",
    ]

    static func extract(from text: String, limit: Int = 20) -> [GlossarySuggestion] {
        let katakana = extractKatakana(from: text)
        let kanjiNouns = extractKanjiNouns(from: text)
        let onomatopoeia = extractOnomatopoeia(from: text)
        let quoted = extractQuoted(from: text)
        let known = extractKnownFantasyTerms(from: text)
        let names = extractKanjiNames(from: text)
        let latinNames = extractLatinNames(from: text)
        let places = extractPlaceNames(from: text)
        let foreignNames = katakana.filter {
            $0.contains("・") && $0.split(separator: "・").count >= 2
        }
        let nameSet = Set(names + latinNames + foreignNames)
        let knownSet = Set(known)

        var kind: [String: String] = [:]
        func classify(_ words: [String], as note: String) {
            for word in words where kind[word] == nil {
                kind[word] = note
            }
        }
        classify(roleTokens.filter { text.contains($0) }, as: "称号/身份")
        classify(names + latinNames + foreignNames, as: "人名")
        classify(places, as: "地名/组织")
        classify(onomatopoeia, as: "拟声词/拟态词")
        classify(known, as: "设定术语")
        classify(katakana, as: "片假名术语")
        classify(kanjiNouns, as: "名词")
        classify(quoted, as: "引用词")

        var counts: [String: Int] = [:]
        var order: [String] = []
        for word in names + latinNames + places + onomatopoeia + known + katakana + kanjiNouns + quoted {
            if stopWords.contains(word), !knownSet.contains(word), !nameSet.contains(word) {
                continue
            }
            guard !latinStopWords.contains(word.lowercased()) else { continue }
            guard word.count >= 1, word.count <= 48 else { continue }
            if word.count < 2, !nameSet.contains(word), !singleKanjiContentNouns.contains(word) {
                continue
            }
            if counts[word] == nil { order.append(word) }
            counts[word, default: 0] += 1
        }

        let ranked = order
            .sorted {
                let lhs = counts[$0, default: 0]
                let rhs = counts[$1, default: 0]
                if lhs != rhs { return lhs > rhs }
                return $0.count > $1.count
            }
            .prefix(limit)

        return ranked.map { source in
            GlossarySuggestion(
                source: source,
                target: "",
                note: kind[source] ?? "名词/术语"
            )
        }
    }

    /// Narou chapters often introduce kanji names that a katakana-only scan
    /// misses. Honorifics and speech verbs are strong, cheap name signals.
    private static func extractKanjiNames(from text: String) -> [String] {
        let patterns = [
            #"([一-龥]{1,4})(?:さん|様|さま|君|ちゃん|殿|先輩|後輩|先生|師匠)"#,
            #"([ァ-ヶー・]{2,16})(?:さん|様|さま|君|ちゃん|殿|先輩|後輩|先生|師匠)"#,
            #"([一-龥]{2,3}妃)"#,
            #"(([一-龥々])\2)"#,
            #"(小[一-龥]{1,3})(?=[はがをにもの、。！？「」『』\s]|$)"#,
            #"([一-龥ァ-ヶー]{1,8}(?:・[一-龥ァ-ヶー]{1,8})+)"#,
        ]
        var result: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard match.numberOfRanges > 1 else { continue }
                let candidate = ns.substring(with: match.range(at: 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, candidate.count <= 12 else { continue }
                guard !stopWords.contains(candidate) else { continue }
                if candidate.hasSuffix("妃"),
                   candidate.count > 2,
                   ["母", "上", "中", "下", "正", "側"].contains(where: { candidate.hasPrefix($0) }) {
                    continue
                }
                if candidate.hasPrefix("小"), ["小走", "小説", "小物"].contains(candidate) {
                    continue
                }
                result.append(candidate)
            }
        }
        return result
    }

    private static let latinStopWords: Set<String> = [
        "the", "and", "of", "to", "in", "a", "an", "is", "are", "was", "were",
        "he", "she", "they", "his", "her", "their", "this", "that", "these",
        "those", "chapter", "novel", "story",
    ]

    /// Western names in Japanese web novels are often written in Latin
    /// characters (John Stone, Alice). Capture capitalized one-to-three-word
    /// sequences; the validator below rejects sentence-like strings.
    private static func extractLatinNames(from text: String) -> [String] {
        // ICU's \b treats Japanese letters as word characters, so a name
        // followed immediately by は/が would otherwise be cut to its first
        // token. Use Latin-only boundaries instead.
        let pattern = #"(?<![A-Za-z])([A-Z][a-zA-Z'’-]+(?:\s+[A-Z][a-zA-Z'’-]+){0,2})(?![A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            guard $0.numberOfRanges > 1 else { return nil }
            let candidate = ns.substring(with: $0.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.count >= 2, candidate.count <= 48 else { return nil }
            guard !latinStopWords.contains(candidate.lowercased()) else { return nil }
            return candidate
        }
    }

    private static func extractPlaceNames(from text: String) -> [String] {
        let suffixes = "王国|帝国|共和国|国|市|町|村|島|山|川|湖|海|城|塔|森|街|都|領|宮|神殿|教会|大陸|学院|学園|騎士団|商会"
        let patterns = [
            #"[一-龥々]{2,12}(?:\#(suffixes))"#,
            #"[ァ-ヶー・]{2,20}(?:\#(suffixes))"#,
        ]
        var result: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let candidate = ns.substring(with: match.range)
                if !stopWords.contains(candidate) { result.append(candidate) }
            }
        }
        return result
    }

    private static let singleKanjiContentNouns: Set<String> = [
        "剣", "刀", "槍", "盾", "弓", "矢", "鎧", "城", "街", "森",
        "海", "山", "川", "島", "門", "塔", "壁", "道", "村", "町",
        "国", "王", "神", "魔", "竜", "狼", "猫", "犬", "馬", "鳥",
        "魚", "花", "木", "石", "水", "火", "風", "土", "光", "闇",
        "空", "星", "月", "日", "夜", "朝", "昼", "声", "手", "目",
        "顔", "心", "血", "涙", "夢", "死", "生", "愛", "罪", "罰",
    ]

    private static func extractKanjiNouns(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"[一-龥々]{2,10}"#) else { return [] }
        let ns = text as NSString
        var result: [String] = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            let word = ns.substring(with: $0.range)
            guard !stopWords.contains(word) else { return nil }
            return word
        }
        // Include a curated set of standalone single-kanji content nouns
        // (剣, 城, 森...), while avoiding characters inside compounds.
        if let single = try? NSRegularExpression(
            pattern: #"(?<![一-龥々])([一-龥々])(?![一-龥々])"#
        ) {
            for match in single.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let word = ns.substring(with: match.range(at: 1))
                if singleKanjiContentNouns.contains(word) {
                    result.append(word)
                }
            }
        }
        return result
    }

    private static func extractOnomatopoeia(from text: String) -> [String] {
        let patterns = [
            #"([ァ-ヶ]{2,4})\1"#,
            #"([ぁ-ん]{2,4})\1"#,
        ]
        var result: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                result.append(ns.substring(with: match.range))
            }
        }
        return result
    }

    private static func extractKatakana(from text: String) -> [String] {
        // Include the middle dot so names such as ジョン・ストーン stay whole.
        guard let regex = try? NSRegularExpression(pattern: #"[ァ-ヶー・]{2,30}"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            var word = ns.substring(with: $0.range)
            word = word.trimmingCharacters(in: CharacterSet(charactersIn: "・"))
            guard !word.isEmpty else { return nil }
            // Skip sound effects and sentence fragments made only of prolonged marks.
            if word.allSatisfy({ "ァィゥェォャュョー".contains($0) }) { return nil }
            return word
        }
    }

    private static func extractQuoted(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"[「『]([^」』]{2,14})[」』]"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            guard $0.numberOfRanges > 1 else { return nil }
            let candidate = ns.substring(with: $0.range(at: 1))
            let isNameLike = candidate.range(of: #"^[ァ-ヶー・]{2,14}$"#, options: .regularExpression) != nil
                || candidate.range(of: #"^[一-龥]{2,8}(さん|様|君|ちゃん|殿)$"#, options: .regularExpression) != nil
                || candidate.range(of: #"^[ァ-ヶー・]{2,14}(さん|様|君|ちゃん|殿|殿下|陛下)$"#, options: .regularExpression) != nil
            return isNameLike ? candidate : nil
        }
    }

    private static let knownTerms = [
        "魔王", "勇者", "聖女", "聖騎士", "冒険者", "ギルド", "迷宮", "ダンジョン",
        "魔法", "魔術", "魔力", "精霊", "竜", "ドラゴン", "帝国", "王国", "教会",
        "王太子", "令嬢", "貴族", "平民", "奴隷", "転生", "転移", "召喚",
        "スキル", "ステータス", "レベル", "経験値", "アイテムボックス", "固有スキル",
    ]

    private static func extractKnownFantasyTerms(from text: String) -> [String] {
        knownTerms.filter { text.contains($0) }
    }
}
