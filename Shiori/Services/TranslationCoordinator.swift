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
        case translatingTitle
        case translating
        case extractingTerms
        case finished
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .preparingModel, .readingForTerms, .resolvingTerms, .translatingTitle, .translating, .extractingTerms: true
            default: false
            }
        }

        var label: String {
            switch self {
            case .idle: ""
            case .preparingModel: "正在加载本地模型…"
            case .readingForTerms: "正在通读原文、整理术语…"
            case .resolvingTerms: "正在补全本书私有术语…"
            case .translatingTitle: "正在翻译标题…"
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
    /// Page (chunk) currently being translated and the total for this chapter.
    /// The reader capsule reports progress per page, not per chapter.
    private(set) var translationPage = 0
    private(set) var translationPageCount = 0
    private(set) var activityIsPrefetch = false
    /// One-line phase readout for progress surfaces: the page being translated
    /// with how many are left, or the glossary stage. Nil when there is nothing
    /// useful to say (idle, finished, failed).
    var phaseDetail: String? {
        switch activity {
        case .readingForTerms, .resolvingTerms, .extractingTerms:
            return "正在构建术语表"
        case .translating:
            guard translationPageCount > 0 else { return nil }
            let page = max(1, translationPage)
            let remaining = max(0, translationPageCount - translationPage)
            return "第 \(page) / \(translationPageCount) 页 · 还剩 \(remaining) 页"
        case .preparingModel:
            return "准备本地模型"
        case .translatingTitle:
            return "翻译标题"
        default:
            return nil
        }
    }

    /// True when the most recent failure came from speculative background work
    /// (a prefetch or a title), so the reader does not raise a red banner for it.
    private(set) var lastFailureWasBackground = false
    var lastError: String?

    /// A speculative prefetch always yields to a user-initiated translation;
    /// callers check this before interrupting a busy pipeline.
    var isBusyWithPrefetch: Bool { activity.isBusy && activityIsPrefetch }

    private let backend = LocalLlamaBackend()
    private let modelStore: ModelStore
    private var cancelled = false
    private var generationSerial = 0
    /// True while an agent run is unwinding. `activity` alone is not enough:
    /// `cancel()` keeps the UI honest about cancellation, but a second submission
    /// must still be rejected until the first run has actually returned.
    private var agentRunInProgress = false

    private static var defaultContextLength: Int {
        DeviceAssessment.current().recommendedContextLength
    }

    var contextLength: Int = UserDefaults.standard.object(forKey: "translation.contextLength") as? Int ?? TranslationCoordinator.defaultContextLength {
        didSet {
            UserDefaults.standard.set(contextLength, forKey: "translation.contextLength")
            if contextLength != oldValue {
                // A loaded runner keeps its old context; mark it stale so the
                // next translation reloads at the newly selected length.
                modelStore.loadState = .idle
            }
        }
    }

    private let translationStore: TranslationStore?

    init(modelStore: ModelStore, translationStore: TranslationStore? = nil) {
        self.modelStore = modelStore
        self.translationStore = translationStore
    }

    var isModelLoaded: Bool {
        get async { await backend.isLoaded }
    }

    func cancel() {
        cancelled = true
        generationSerial += 1
        Task { await backend.cancelGeneration() }
        // Never report `idle` while the engine is still unwinding. The progress
        // pill and its cancel control are the only feedback that work is
        // happening; clearing the state early made the next action queue behind
        // the cancelled run with nothing on screen.
        if activity.isBusy {
            progressText = "正在取消…"
        }
        // Safety net for a cancellation that lands before the job installs its
        // own cleanup: never leave the UI permanently busy.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            if self.activity.isBusy, !self.agentRunInProgress {
                self.activity = .idle
            }
        }
    }

    func unload() {
        Task { await backend.unload() }
        modelStore.loadState = .idle
        activity = .idle
    }

    func prepareModel() async throws {
        guard let model = modelStore.model else { throw TranslationError.noModel }
        let runtime = model.runtime
        if await backend.matches(
            modelURL: model.url,
            contextLength: contextLength,
            runtime: runtime
        ) { return }
        modelStore.markLoading()
        activity = .preparingModel
        progress = 0
        progressText = ""
        do {
            try await backend.load(
                modelURL: model.url,
                contextLength: contextLength,
                runtime: runtime,
                variantID: model.variantID
            )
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
        let performanceStart = Date()
        let performanceVariantID = modelStore.model?.variantID
        let performanceFamilyID = performanceVariantID.flatMap { ModelCatalog.variant(id: $0)?.familyID }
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
        translationPage = 0
        translationPageCount = chunks.count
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
                translationPage = chunkIndex + 1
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
            if let performanceVariantID, let performanceFamilyID {
                PerformanceStore.shared.recordChapter(ChapterPerformanceSample(
                    variantID: performanceVariantID,
                    familyID: performanceFamilyID,
                    sourceCharacters: chapter.characterCount,
                    seconds: Date().timeIntervalSince(performanceStart),
                    contextLength: contextLength,
                    chipName: DevicePerformanceProfile.current.chipName,
                    createdAt: .now
                ))
            }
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
            lastFailureWasBackground = activityIsPrefetch
            lastError = error.localizedDescription
            throw error
        }
    }

    /// How many source units can safely be shown as context. This is derived
    /// from the configured llama context window (tokens) and leaves room for
    /// the current unit, instructions, glossary, and the output token budget.
    /// Progress label for a finished chapter. Never claims an unqualified
    /// "完成" when the model left paragraphs untranslated.
    private func completionText(addedTerms: Int, incomplete: Int) -> String {
        var text = incomplete > 0 ? "完成 · \(incomplete) 段未译" : "翻译完成"
        if addedTerms > 0 { text += " · 补充 \(addedTerms) 条私有术语" }
        return text
    }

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
        // Attempt 1 carries the few-shot example (it stabilizes the segment
        // markers). If the model parrots the example or the parse fails, attempt 2
        // drops it. Attempt 3 also drops the preceding context, which is the
        // biggest prompt contributor: a prompt that did not fit the window used to
        // fail the whole chapter with a tokenization error.
        for attempt in 0..<3 {
            try ensureAgentActive(generationSerial)
            let prompt = TranslationPlanner.translationPrompt(
                pieces: chunk.pieces,
                language: language,
                glossary: glossary,
                novelTitle: novel.title,
                genre: novel.genreLabel,
                precedingContext: attempt < 2 ? precedingContext : "",
                includeExample: attempt == 0
            )
            do {
                let output = try await backend.generate(prompt: prompt, maxTokens: 1600)
                if let segments = TranslationPlanner.parseSegmented(
                    output,
                    expectedCount: chunk.pieces.count,
                    language: language
                ) {
                    return segments
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as TranslationError {
                throw error
            } catch {
                // A single generator failure must not abort the chapter: the next
                // attempt uses a smaller prompt and the caller still has its
                // one-piece-at-a-time retry as a last resort.
                if Task.isCancelled || error.isEngineCancellation {
                    throw TranslationError.cancelled
                }
            }
        }
        return []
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
        // Purely structural: a term must recur. No content-word allow/deny list.
        term.frequency >= 2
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
                                   modelName: String,
                                   isPrefetch: Bool = false) async throws -> ChapterTranslation {
        guard modelStore.model != nil else { throw TranslationError.noModel }
        // Two concurrent runs share `cancelled`, `activity` and `progress`; the
        // second one used to clobber the first one's progress and cancel state.
        guard !agentRunInProgress else { throw TranslationError.cancelled }
        agentRunInProgress = true
        defer { agentRunInProgress = false }

        // Journal this run. `defer` clears it for success, failure and cancel; a
        // killed process leaves the entry, which is what marks the chapter as
        // interrupted on the next launch (LLM output cannot be resumed reliably,
        // so the answer is to translate it again from the start).
        if let translationStore {
            await translationStore.beginTranslation(
                code: novel.code,
                index: chapter.index,
                language: language
            )
            defer {
                let store = translationStore
                let code = novel.code
                let index = chapter.index
                Task { await store.finishTranslation(code: code, index: index, language: language) }
            }
        }
        activityIsPrefetch = isPrefetch
        defer { activityIsPrefetch = false }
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
                var source = TranslationPlanner.trimTermQuotes(suggestion.source)
                if let stripped = TranslationPlanner.splitLeadingPronoun(source, in: fullText) {
                    source = stripped
                }
                let isName = suggestion.note.contains("人名")
                let isValid = isName
                    ? TranslationPlanner.looksLikeProperName(source)
                    : TranslationPlanner.looksLikeTerm(source)
                guard isValid, fullText.contains(source) else { return }
                // A lone kanji/kana is almost always a function word (他, 何);
                // real one-character names arrive with a 人名 note.
                if source.count == 1, !isName { return }
                // A format-label echo must never become a term.
                if TranslationPlanner.formatLabels.contains(
                    TranslationPlanner.normalizeTermKey(source)
                ) { return }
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
                    guard target != candidate.note.trimmingCharacters(in: .whitespacesAndNewlines) else {
                        return false
                    }
                    guard target == candidate.source else { return true }
                    return candidate.note.contains("人名")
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

                // Simple, type-aware translation first. The 2B model is
                // generally better at term translation than at contextual
                // reasoning; source echo is not guaranteed, so the parser
                // supports positional rows as a fallback.
                var batchStart = 0
                while batchStart < unresolved.count {
                    try ensureAgentActive(serial)
                    let end = min(batchStart + 10, unresolved.count)
                    let batch = Array(unresolved[batchStart..<end])
                    let entries = batch.map { (source: $0.source, note: $0.note) }
                    let prompt = TranslationPlanner.termTranslationPrompt(
                        entries: entries,
                        language: language,
                        novelTitle: novel.title
                    )
                    do {
                        let output = try await backend.generate(prompt: prompt, maxTokens: 900)
                        try ensureAgentActive(serial)
                        collectPairs(output, candidates: batch)
                    } catch {
                        try ensureAgentActive(serial)
                    }
                    batchStart = end
                    progress = 0.36 + 0.06 * (Double(batchStart) / Double(max(1, unresolved.count)))
                    progressText = "补全术语 \(batchStart) / \(unresolved.count)"
                }

                // Contextual decision only for terms the simple pass missed.
                let contextCandidates = unresolved.filter {
                    resolvedTargets[$0.source] == nil
                }
                var contextStart = 0
                while contextStart < contextCandidates.count {
                    try ensureAgentActive(serial)
                    let end = min(contextStart + 10, contextCandidates.count)
                    let batch = Array(contextCandidates[contextStart..<end])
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
                        let output = try await backend.generate(prompt: prompt, maxTokens: 900)
                        try ensureAgentActive(serial)
                        collectPairs(output, candidates: batch)
                    } catch {
                        try ensureAgentActive(serial)
                    }
                    contextStart = end
                    progress = 0.42 + 0.02 * (Double(contextStart) / Double(max(1, contextCandidates.count)))
                    progressText = "补全术语 \(contextStart) / \(contextCandidates.count)"
                }

                progress = 0.46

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
                    if candidate.target == candidate.note.trimmingCharacters(in: .whitespacesAndNewlines) {
                        continue
                    }
                    if candidate.target == candidate.source,
                       !candidate.note.contains("人名") {
                        continue
                    }
                    suggestions.append(GlossarySuggestion(
                        source: candidate.source,
                        target: candidate.target,
                        note: candidate.note
                    ))
                }
                let merged = glossaryStore.mergeAgentTerms(suggestions, novelCode: novel.code)
                addedTerms = merged.added + merged.updated
                if addedTerms > 0 {
                    glossaryStore.saveNow(changedPrivateCode: glossaryStore.privateKey(for: novel.code))
                }
            }

            let glossary = glossaryStore.glossaryMap(for: novel.code)
            // Only inject terms that actually occur in this chapter; the full
            // map is still stored for cache validation.
            let promptGlossary = glossary.filter { fullText.contains($0.key) }

            // Title translation deliberately comes after term resolution: the
            // chapter title often contains a name or a setting term that only
            // becomes translatable once the private glossary exists.
            activity = .translatingTitle
            progress = 0.465
            progressText = "翻译章节标题…"
            let translatedTitle = await resolveChapterTitle(
                chapter: chapter,
                novel: novel,
                language: language,
                glossary: glossary,
                serial: serial
            )
            try ensureAgentActive(serial)

            let unitsPlan = TranslationPlanner.chunks(for: paragraphs, maxCharacters: pageBudget)
            guard !unitsPlan.isEmpty else { throw TranslationError.invalidResponse }

            activity = .translating
            progress = 0.48
            progressText = "0 / \(unitsPlan.count) 页"
            translationPage = 0
            translationPageCount = unitsPlan.count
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
                translationPage = unitIndex + 1
            }

            // Repair pass: pieces that never produced usable output (echo
            // rejection, marker loss) leave their paragraphs untranslated.
            // Regroup just those paragraphs and try once more — a different
            // chunking often gets the model unstuck.
            let untranslated = paragraphs.indices.filter { index in
                let source = paragraphs[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return !source.isEmpty && (translatedByParagraph[index]?.isEmpty ?? true)
            }
            if !untranslated.isEmpty {
                progressText = "补译 \(untranslated.count) 段"
                let missingTexts = untranslated.map {
                    paragraphs[$0].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                for chunk in TranslationPlanner.chunks(for: missingTexts, maxCharacters: pageBudget) {
                    try ensureAgentActive(serial)
                    let outputs = try await translateUnitOutputs(
                        chunk,
                        language: language,
                        glossary: promptGlossary,
                        novel: novel,
                        precedingContext: ""
                    )
                    for (piece, output) in zip(chunk.pieces, outputs) {
                        let normalized = TranslationPlanner.normalizeTargetText(output)
                        let cleaned = TranslationPlanner.enforceGlossary(normalized, glossary: promptGlossary)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { continue }
                        // Append, like the main loop does: a paragraph longer than
                        // twice the page budget is split into several pieces that
                        // all share one paragraph index, and overwriting kept only
                        // the last piece's translation.
                        let key = untranslated[piece.paragraphIndex]
                        if let existing = translatedByParagraph[key], !existing.isEmpty {
                            translatedByParagraph[key] = existing + cleaned
                        } else {
                            translatedByParagraph[key] = cleaned
                        }
                    }
                }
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
            let incomplete = translatedParagraphs.reduce(0) { $0 + ($1.target.isEmpty ? 1 : 0) }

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
            result.translatedTitle = translatedTitle
            result.units = units
            result.pageCharacterBudget = pageBudget
            result.agentVersion = TranslationPlanner.currentAgentVersion
            result.autoGlossaryAdded = addedTerms
            result.incompleteParagraphs = incomplete
            activity = .finished
            progress = 1
            progressText = completionText(addedTerms: addedTerms, incomplete: incomplete)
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

    /// Translates the book title independently from the chapter body. The
    /// caller only invokes this when the current language has no title yet.
    func translateNovelTitle(novel: Novel,
                             language: TranslationLanguage,
                             glossary: [String: String],
                             modelName: String,
                             isPrefetch: Bool = false) async throws -> String? {
        guard modelStore.model != nil else { throw TranslationError.noModel }
        guard !activity.isBusy else { throw TranslationError.cancelled }
        activityIsPrefetch = isPrefetch
        defer { activityIsPrefetch = false }
        let serial = generationSerial
        cancelled = false
        lastError = nil
        try await prepareModel()
        try ensureAgentActive(serial)

        let sourceTitle = novel.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceTitle.isEmpty else {
            activity = .finished
            progress = 1
            return nil
        }

        activity = .translatingTitle
        progress = 0.5
        progressText = "翻译书名…"
        let context = sourceTitle + "\n" + novel.synopsis
        let titleGlossary = glossary.filter { context.contains($0.key) }
        let prompt = TranslationPlanner.bookTitlePrompt(
            title: sourceTitle,
            synopsis: novel.synopsis,
            genre: novel.genreLabel,
            language: language,
            glossary: titleGlossary
        )
        do {
            let output = try await backend.generate(prompt: prompt, maxTokens: 128)
            try ensureAgentActive(serial)
            let translated = TranslationPlanner.parseTitle(
                output,
                language: language,
                source: sourceTitle
            )
            activity = .finished
            progress = 1
            progressText = "翻译完成"
            return translated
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

    private func resolveChapterTitle(chapter: Chapter,
                                     novel: Novel,
                                     language: TranslationLanguage,
                                     glossary: [String: String],
                                     serial: Int) async -> String? {
        let sourceTitle = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceTitle.isEmpty else { return nil }
        if ChapterTitleResolver.isBare(sourceTitle, index: chapter.index) {
            return language.chapterLabel(index: chapter.index)
        }
        let excerpt = String(chapter.plainText.prefix(700))
        let context = sourceTitle + "\n" + excerpt
        let titleGlossary = glossary.filter { context.contains($0.key) }
        let prompt = TranslationPlanner.chapterTitlePrompt(
            title: sourceTitle,
            index: chapter.index,
            excerpt: excerpt,
            novelTitle: novel.title,
            language: language,
            glossary: titleGlossary
        )
        do {
            let output = try await backend.generate(prompt: prompt, maxTokens: 128)
            try ensureAgentActive(serial)
            return TranslationPlanner.parseTitle(
                output,
                language: language,
                source: sourceTitle
            )
        } catch is CancellationError {
            return nil
        } catch {
            // A bad title answer must never fail the chapter translation.
            return nil
        }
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
    static func extract(from text: String, limit: Int = 20) -> [GlossarySuggestion] {
        let katakana = extractKatakana(from: text)
        let kanjiNouns = extractKanjiNouns(from: text)
        let onomatopoeia = extractOnomatopoeia(from: text)
        let quoted = extractQuoted(from: text)
        let names = extractKanjiNames(from: text)
        let latinNames = extractLatinNames(from: text)
        let foreignNames = katakana.filter {
            $0.contains("・") && $0.split(separator: "・").count >= 2
        }
        let nameSet = Set(names + latinNames + foreignNames)

        var kind: [String: String] = [:]
        func classify(_ words: [String], as note: String) {
            for word in words where kind[word] == nil {
                kind[word] = note
            }
        }
        classify(names + latinNames + foreignNames, as: "人名")
        classify(onomatopoeia, as: "拟声词/拟态词")
        classify(katakana, as: "片假名术语")
        classify(kanjiNouns, as: "名词")
        classify(quoted, as: "引用词")

        var counts: [String: Int] = [:]
        var order: [String] = []
        for word in names + latinNames + onomatopoeia + katakana + kanjiNouns + quoted {
            guard word.count >= 1, word.count <= 48 else { continue }
            if word.count < 2, !nameSet.contains(word) { continue }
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
            #"(([一-龥々])\2)"#,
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
                result.append(candidate)
            }
        }
        return result
    }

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
            return candidate
        }
    }

    private static func extractKanjiNouns(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"[一-龥々]{2,10}"#) else { return [] }
        let ns = text as NSString
        let result: [String] = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range)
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

}
