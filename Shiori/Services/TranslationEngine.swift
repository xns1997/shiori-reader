import Foundation

#if canImport(LlamaBridge)
import LlamaBridge
#endif

// MARK: - Backend

actor LocalLlamaBackend {
    #if canImport(LlamaBridge)
    private var runner: LlamaRunner?
    private let runnerBox = RunnerBox()
    #endif
    private var loadedPath: String?
    private var loadedContextLength: Int = 0
    private var loadedRuntime: ModelRuntime?
    private var loadedVariantID: String?
    private var budget: InferenceBudget?

    var isLoaded: Bool {
        #if canImport(LlamaBridge)
        runner != nil
        #else
        false
        #endif
    }

    var loadedContext: Int { loadedContextLength }

    func matches(modelURL: URL, contextLength: Int, runtime: ModelRuntime) -> Bool {
        #if canImport(LlamaBridge)
        return loadedPath == modelURL.path
            && loadedContextLength == contextLength
            && loadedRuntime == runtime
            && runner != nil
        #else
        return false
        #endif
    }

    func load(modelURL: URL,
              contextLength: Int = 8_192,
              runtime: ModelRuntime,
              variantID: String? = nil) throws {
        #if canImport(LlamaBridge)
        if loadedPath == modelURL.path,
           loadedContextLength == contextLength,
           loadedRuntime == runtime,
           runner != nil {
            return
        }
        unload()
        let currentBudget = InferencePolicy.currentBudget()
        let created = try LlamaRunner(
            modelPath: modelURL.path,
            contextLength: contextLength,
            threadCount: Int(currentBudget.generationThreads),
            batchThreadCount: Int(currentBudget.batchThreads),
            batchSize: Int(currentBudget.batchSize),
            options: Self.bridgeOptions(for: runtime)
        )
        runner = created
        runnerBox.set(created)
        loadedPath = modelURL.path
        loadedContextLength = contextLength
        loadedRuntime = runtime
        loadedVariantID = variantID
        budget = currentBudget
        #else
        throw TranslationError.engineUnavailable
        #endif
    }

    #if canImport(LlamaBridge)
    private static func bridgeOptions(for runtime: ModelRuntime) -> LlamaModelOptions {
        LlamaModelOptions(
            promptStyle: {
                switch runtime.promptStyle {
                case .qwen4ReasoningOff: .qwen4ReasoningOff
                case .miniCPM5ReasoningOff: .miniCPM5ReasoningOff
                case .chatML: .chatML
                }
            }(),
            sampling: LlamaSampling(
                temperature: Float(runtime.sampling.temperature),
                topK: Int32(runtime.sampling.topK),
                topP: Float(runtime.sampling.topP),
                minP: Float(runtime.sampling.minP),
                presencePenalty: Float(runtime.sampling.presencePenalty),
                repetitionPenalty: Float(runtime.sampling.repetitionPenalty)
            ),
            lazyLoading: runtime.lazyLoading,
            keepsEngramOnCPU: runtime.keepsEngramOnCPU
        )
    }
    #endif

    @discardableResult
    func refreshBudget() -> InferenceBudget {
        let updated = InferencePolicy.currentBudget()
        let changed = budget?.generationThreads != updated.generationThreads
            || budget?.batchThreads != updated.batchThreads
        budget = updated
        if changed {
            runner?.setThreadCounts(
                generation: updated.generationThreads,
                batch: updated.batchThreads
            )
        }
        return updated
    }

    func generate(prompt: String, maxTokens: Int = 1400) async throws -> String {
        #if canImport(LlamaBridge)
        guard let runner else { throw TranslationError.engineUnavailable }
        let currentBudget = refreshBudget()
        let output = try runner.complete(
            userText: prompt,
            maxTokens: maxTokens
        )
        if let metrics = runner.lastMetrics,
           let variantID = loadedVariantID,
           let variant = ModelCatalog.variant(id: variantID) {
            let sample = GenerationPerformanceSample(
                variantID: variantID,
                familyID: variant.familyID,
                contextLength: loadedContextLength,
                promptTokens: metrics.promptTokens,
                outputTokens: metrics.outputTokens,
                prefillSeconds: metrics.prefillSeconds,
                decodeSeconds: metrics.decodeSeconds,
                loadSeconds: metrics.modelLoadSeconds,
                chipName: DevicePerformanceProfile.current.chipName,
                createdAt: .now
            )
            await PerformanceStore.shared.record(sample)
        }
        if currentBudget.cooldown > .zero, !Task.isCancelled {
            try? await Task.sleep(for: currentBudget.cooldown)
        }
        return output
        #else
        throw TranslationError.engineUnavailable
        #endif
    }

    func unload() {
        #if canImport(LlamaBridge)
        // Release the llama model/context deterministically rather than
        // waiting for ARC to collect the runner on an arbitrary thread.
        runner?.unload()
        runnerBox.set(nil)
        runner = nil
        loadedPath = nil
        loadedContextLength = 0
        loadedRuntime = nil
        loadedVariantID = nil
        budget = nil
        #endif
    }

    nonisolated func cancelGeneration() {
        #if canImport(LlamaBridge)
        runnerBox.cancel()
        #endif
    }
}

#if canImport(LlamaBridge)
private final class RunnerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var runner: LlamaRunner?

    func set(_ runner: LlamaRunner?) {
        lock.lock()
        self.runner = runner
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let current = runner
        lock.unlock()
        current?.cancel()
    }
}
#endif

enum TranslationError: LocalizedError, Equatable {
    case engineUnavailable
    case noModel
    case invalidResponse
    case cancelled

    var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            "本机翻译引擎尚未编译进当前构建。请使用包含 LlamaBridge 的完整构建。"
        case .noModel:
            "还没有安装翻译模型。请在“设置 → 翻译模型”导入 GGUF 文件。"
        case .invalidResponse:
            "模型返回的内容无法解析为译文。请重试。"
        case .cancelled:
            "翻译已取消。"
        }
    }
}

// MARK: - Prompt planning

struct TranslationPiece: Sendable {
    var paragraphIndex: Int
    var text: String
}

struct TranslationChunk: Sendable {
    var pieces: [TranslationPiece]
}

enum TranslationPlanner {
    static func chunks(for paragraphs: [String], maxCharacters: Int = 700) -> [TranslationChunk] {
        var result: [TranslationChunk] = []
        var current: [TranslationPiece] = []
        var currentLength = 0

        func flush() {
            if !current.isEmpty {
                result.append(TranslationChunk(pieces: current))
                current = []
                currentLength = 0
            }
        }

        for (index, paragraph) in paragraphs.enumerated() {
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.count > maxCharacters * 2 {
                flush()
                let pieces = splitLongParagraph(trimmed, limit: maxCharacters)
                for piece in pieces {
                    result.append(TranslationChunk(pieces: [
                        TranslationPiece(paragraphIndex: index, text: piece)
                    ]))
                }
                continue
            }

            if currentLength + trimmed.count > maxCharacters, !current.isEmpty {
                flush()
            }
            current.append(TranslationPiece(paragraphIndex: index, text: trimmed))
            currentLength += trimmed.count
        }
        flush()
        return result
    }

    /// Sentence terminators we are willing to break a long paragraph on.
    private static let sentenceTerminators: Set<Character> = ["。", "！", "？", "…", "」", "』"]

    private static func splitLongParagraph(_ text: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var remaining = text
        var safety = 0
        while remaining.count > limit {
            // Defensive only: the branch below always advances `splitIndex` past
            // `startIndex`, so this cannot trigger unless the split logic changes.
            safety += 1
            guard safety <= 10_000 else { break }

            let cutoff = remaining.index(remaining.startIndex, offsetBy: limit)
            let prefix = remaining[..<cutoff]
            let sentenceBreak = prefix.lastIndex(where: { sentenceTerminators.contains($0) })
            // A break at `startIndex` means the previous cut already consumed the
            // only terminator in range. Splitting there would yield an empty piece
            // and leave `remaining` unchanged, which used to spin forever. Fall
            // back to a hard cut so every iteration provably shortens the tail.
            let splitIndex: String.Index
            if let sentenceBreak, sentenceBreak > remaining.startIndex {
                splitIndex = sentenceBreak
            } else {
                splitIndex = cutoff
            }

            let piece = String(remaining[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
            remaining = String(remaining[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !remaining.isEmpty { pieces.append(remaining) }
        return pieces
    }

    static func translationPrompt(pieces: [TranslationPiece],
                                  language: TranslationLanguage,
                                  glossary: [String: String],
                                  novelTitle: String,
                                  genre: String,
                                  precedingContext: String = "",
                                  maxGlossaryTerms: Int = 80,
                                  includeExample: Bool = true) -> String {
        let numbered = pieces.count > 1
        var source = ""
        for (offset, piece) in pieces.enumerated() {
            if numbered {
                source += "@@SEG\(offset + 1)@@\n\(piece.text)\n\n"
            } else {
                source += "\(piece.text)\n\n"
            }
        }

        var constraints: [String] = []
        if !glossary.isEmpty {
            let pairs = glossary
                .sorted { $0.key < $1.key }
                .prefix(maxGlossaryTerms)
                .map { "\($0.key)→\($0.value)" }
                .joined(separator: "、")
            constraints.append("专名/术语对照：\(pairs)")
        }
        if numbered {
            constraints.append("逐段翻译，保留每个 @@SEG编号@@ 标记、标记顺序与原有分段；每个标记单独占一行。")
        } else {
            constraints.append("保留原有分段与对白分行。")
        }
        constraints.append("人物姓名、地名、组织、称号、亲属称谓、技能和设定词按上下文取义；同一人物在不同身份/场合下的称呼要符合关系与场景。例如「父」可译为父亲、父王或父皇，「兄」可译为哥哥、兄长或王兄。")
        constraints.append(language == .english
            ? "人名按日文读音转写成自然英文拼写，不要保留汉字或假名；称号和亲属称谓保留身份关系。"
            : "汉字姓名保留汉字，片假名姓名按常见读音音译；不要按字面意思翻译姓名，称号和亲属称谓保留身份关系。")
        constraints.append("普通亲属称谓和临时称呼（如父、兄、殿下）不是固定术语，按当前对话关系翻译，不要强行套用术语表。日文常省略主语；根据对话双方和上下文补足必要主语，但不要添加原文没有的信息。保持说话人的语气、敬语层级、称呼、性别和时态。")
        constraints.append("保留全部内容、数字、单位和标点；不要合并、拆分、省略、概括、续写或添加解释；不要保留日文假名。")
        constraints.append("使用自然的\(language.promptName)文学叙事语言，不按字面硬译。")

        let constraintText = constraints.enumerated()
            .map { index, value in
                if index == 0 {
                    return glossary.isEmpty ? "1. 【注意】\(value)" : "1. 【硬性要求】\(value)"
                }
                return "\(index + 1). 【注意】\(value)"
            }
            .joined(separator: "\n")

        let contextBlock = precedingContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : """

            【前文对照｜只用于保持人物关系、称呼、语气、时态和译名一致；不要翻译、复述或续写这部分】
            \(precedingContext)
            """

        // A compact few-shot example stabilizes the segment-marker format for
        // the 2B model better than rules alone, which avoids the expensive
        // one-piece-at-a-time retry path.
        let exampleBlock: String
        if numbered {
            exampleBlock = language == .english ? """
            【原文】
            @@SEG1@@
            「行くぞ」と兄は言った。

            @@SEG2@@
            外は雨だった。

            【译文】
            @@SEG1@@
            "Let's go," my brother said.

            @@SEG2@@
            It was raining outside.
            """ : """
            【原文】
            @@SEG1@@
            「行くぞ」と兄は言った。

            @@SEG2@@
            外は雨だった。

            【译文】
            @@SEG1@@
            「走吧。」哥哥说。

            @@SEG2@@
            外面下着雨。
            """
        } else {
            exampleBlock = language == .english ? """
            【原文】
            「行くぞ」と兄は言った。外は雨だった。

            【译文】
            "Let's go," my brother said. It was raining outside.
            """ : """
            【原文】
            「行くぞ」と兄は言った。外は雨だった。

            【译文】
            「走吧。」哥哥说。外面下着雨。
            """
        }

        // Small models parrot whatever sits closest to the generation point,
        // so the example goes first and the prompt ends with the actual source
        // plus a 【译文】 cue. The example can be dropped entirely on retry.
        let exampleSection = includeExample ? """

        【格式示例｜仅示范分段与标记格式，不要翻译、复述示例内容】
        \(exampleBlock)
        """ : ""

        return """
        请将以下日语小说《\(novelTitle)》的\(genre)当前片段翻译成\(language.promptName)，并且严格遵循所有约束要求。
        \(contextBlock)
        【约束要求】
        \(constraintText)
        \(exampleSection)

        【当前原文】
        \(source.trimmingCharacters(in: .whitespacesAndNewlines))

        【译文】
        """
    }

    static func chapterTitlePrompt(title: String,
                                   index: Int,
                                   excerpt: String,
                                   novelTitle: String,
                                   language: TranslationLanguage,
                                   glossary: [String: String]) -> String {
        let glossaryBlock = glossaryBlock(glossary, limit: 60)
        let contextBlock = excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : """

            【章节开头｜只用于理解标题语境，不要翻译或复述】
            \(excerpt)
            """
        return """
        请把日文小说《\(novelTitle)》的第 \(index) 话标题翻译成\(language.promptName)。

        【标题】
        \(title.trimmingCharacters(in: .whitespacesAndNewlines))
        \(contextBlock)
        \(glossaryBlock)
        【要求】
        1. 只输出翻译后的标题，一行；不要输出原文、引号、书名号、编号列表、解释或“译文：”前缀。
        2. 保留原标题的话数/序号结构；如果标题本身只有“第\(index)話”这类编号，输出对应语言的编号标题。
        3. 人名、地名、称号和设定词按术语表；没有收录的专名要自然音译，不要按字面意译。
        4. 标题要自然、简洁，不添加原文没有的信息，不要保留日文假名。

        【译文】
        """
    }

    static func bookTitlePrompt(title: String,
                                synopsis: String,
                                genre: String,
                                language: TranslationLanguage,
                                glossary: [String: String]) -> String {
        let glossaryBlock = glossaryBlock(glossary, limit: 60)
        let trimmedSynopsis = synopsis.trimmingCharacters(in: .whitespacesAndNewlines)
        let contextBlock = trimmedSynopsis.isEmpty
            ? ""
            : """

            【作品简介｜只用于理解标题语境，不要翻译或复述】
            \(String(trimmedSynopsis.prefix(700)))
            """
        return """
        请把日文小说书名翻译成\(language.promptName)。类型：\(genre)。

        【书名】
        \(title.trimmingCharacters(in: .whitespacesAndNewlines))
        \(contextBlock)
        \(glossaryBlock)
        【要求】
        1. 只输出翻译后的书名，一行；不要输出原文、引号、书名号、解释或“译名：”前缀。
        2. 书名要自然、简洁，保留作品气质与关键意象，不添加原文没有的信息。
        3. 人名、地名、称号和设定词按术语表；没有收录的专名要自然音译，不要按字面意译。
        4. 不要保留日文假名；不要输出任何格式说明。

        【译文】
        """
    }

    private static func glossaryBlock(_ glossary: [String: String], limit: Int) -> String {
        guard !glossary.isEmpty else { return "" }
        let pairs = glossary
            .sorted { $0.key < $1.key }
            .prefix(limit)
            .map { "\($0.key)→\($0.value)" }
            .joined(separator: "、")
        return """

        【术语表｜硬性要求】
        \(pairs)
        """
    }

    /// Cleans a one-line title answer from the 2B model. Titles are much
    /// shorter than paragraphs, so strict echo/label checks are cheap here.
    static func parseTitle(_ output: String,
                           language: TranslationLanguage,
                           source: String) -> String? {
        var text = stripExampleEcho(output, language: language)
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "```", with: "")
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var line = lines.first else { return nil }
        line = line.replacingOccurrences(
            of: #"^\s*(?:[-•·*]|\d+[.)、．])\s*"#,
            with: "",
            options: .regularExpression
        )
        let labels = ["标题：", "标题:", "译名：", "译名:", "书名：", "书名:",
                      "翻译：", "翻译:", "译文：", "译文:",
                      "【标题】", "【译名】", "【书名】", "【译文】",
                      "Title:", "Chapter title:"]
        for label in labels where line.hasPrefix(label) {
            line.removeFirst(label.count)
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        line = trimTermQuotes(line)
            .trimmingCharacters(in: CharacterSet(charactersIn: "「」『』《》\"“”'‘’ "))
        guard !line.isEmpty,
              !line.contains("|"),
              !line.contains("→"),
              !formatLabels.contains(normalizeTermKey(line)) else { return nil }

        let sourceKey = normalizeTermKey(source)
        guard normalizeTermKey(line) != sourceKey else { return nil }
        guard line.count <= max(40, min(180, source.count * 3 + 24)) else { return nil }
        guard line.range(of: #"[ぁ-んァ-ヶ]"#, options: .regularExpression) == nil else { return nil }
        if language == .english {
            guard line.range(of: #"[一-龥ぁ-んァ-ヶ]"#, options: .regularExpression) == nil else {
                return nil
            }
        }
        return line
    }

    static func termExtractionPrompt(text: String,
                                     novelTitle: String,
                                     language: TranslationLanguage) -> String {
        """
        请从下面的日文小说《\(novelTitle)》片段中提取所有需要统一译名的名词和固定表达，并直接给出\(language.promptName)译名与简短说明。

        【需要提取】
        1. 人名：日式、中式、西式姓名、姓氏、昵称、别名。
        2. 地名、国家、组织、种族、职业、称号。
        3. 技能、魔法、物品、装备、设定词、计量单位。
        4. 拟声词、拟态词、口癖、反复出现的固定表达。
        5. 其他名词，包括普通名词、复合名词和反复出现的固定表达；每一项都要给出自然中文译名。

        【不要提取】
        代词、助词、动词、形容词、普通寒暄、一次性修饰语，以及没有固定译名需求的普通句子。
        【软约束】
        - 不要仅凭连续两个汉字判断人名或地名；结合敬称、称号、对话动词和上下文再决定。
        - 称号、身份、职业本身不是人名；人名可以带称号，但不要把称号单独归为人名。
        - 动词词干、形容词、注音、半截复合词和括号里的读音不要作为术语输出。
        - 普通名词只保留会影响理解或需要全书统一译名的；不确定时说明写“名词/术语”。
        - 遇到无法判断的类型，不要编造类别；译名不确定时留空。

        【输出格式】
        每行只输出一条，使用竖线分成三列：
        原文|译名|说明

        示例格式（不要照抄示例内容）：
        John Stone|约翰斯通|人名

        说明使用简短中文类型，例如：人名、地名、组织、称号、技能、拟声词。
        如果没有合适译名，译名列留空；不要输出编号、标题、Markdown、解释或额外文字。

        【原文】
        \(text.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    /// A prompt-only candidate review. The code does not encode content-word
    /// allow/deny lists; it only supplies general editorial constraints.
    static func termReviewPrompt(candidates: [String], novelTitle: String) -> String {
        let lines = candidates.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        请为日文小说《\(novelTitle)》审阅术语候选。

        默认保留所有候选；只列出**明显不适合进入术语表**的项目。
        明显不适合的情况包括：代词、助词、动词/形容词词干、单纯数量词、注音、半截复合词、一次性普通名词。
        人名、地名、组织、称号、技能、物品、设定、拟声词，以及不确定的项目都不要列出。
        不要仅凭连续汉字判断人名；称号、身份、职业本身不是人名。

        【候选】
        \(lines)

        【输出格式】
        只输出要丢弃的项目，每行：原词|no|简短原因
        原词必须原样复制；没有明显该丢弃的项目时，输出空内容。不要输出保留项或 Markdown。
        """
    }

    static func parseTermReview(_ output: String,
                                expectedSources: [String]) -> [String: (keep: Bool, note: String)] {
        let expected = Set(expectedSources.map { normalizeTermKey($0) })
        var result: [String: (keep: Bool, note: String)] = [:]
        for rawLine in output
            .replacingOccurrences(of: "```", with: "")
            .components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            line = line.replacingOccurrences(
                of: #"^\s*(?:[-•·*]|\d+[.)、．])\s*"#,
                with: "",
                options: .regularExpression
            )
            let columns = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard columns.count >= 2 else { continue }
            let source = String(columns[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let keepText = String(columns[1]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard expected.contains(normalizeTermKey(source)) else { continue }
            let keep = !(keepText.contains("no") || keepText.contains("n") || keepText.contains("丢弃") || keepText.contains("drop"))
            let note = columns.count > 2
                ? String(columns[2]).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            result[source] = (keep, note)
        }
        return result
    }

    static func termDecisionPrompt(entries: [(source: String, context: String, note: String)],
                                   language: TranslationLanguage,
                                   novelTitle: String) -> String {
        let blocks = entries.enumerated().map { index, entry in
            let context = entry.context.isEmpty ? "（无可用上下文）" : entry.context
            let note = entry.note.isEmpty ? "名词/术语" : entry.note
            return """
            \(index + 1). 原词：\(entry.source)
               类型：\(note)
               上下文：\(context)
            """
        }.joined(separator: "\n\n")
        return """
        请根据上下文和类型，为《\(novelTitle)》中的日文术语确定\(language.promptName)译名。

        【判断原则】
        1. 必须优先遵守每条给出的“类型”。
        2. 人名不得按字面意思翻译：汉字姓名优先保留原汉字（猫猫→猫猫）；片假名姓名按日文读音音译；西文姓名按普通中文音译（John Stone→约翰·斯通）。
        3. 地名/组织保留专名性，可意译王国、教会、骑士团等后缀。
        4. 称号/身份按身份层级翻译（如妃、女官、宦官、皇帝），不要当成人名。
        5. 拟声词/拟态词译成自然中文拟声表达。
        6. 其他名词按上下文给出自然中文，不要省略。
        7. 若原词明显是动词词干、形容词、注音或半截复合词，可输出空译名，不要猜造。
        8. 类型不确定时优先按上下文判断，不要因为词形像人名就强行当人名。

        【术语与上下文】
        \(blocks)

        【输出格式】
        每行只输出一条，格式为：原词|译名。
        原词必须从输入原样复制；行数必须与输入一致；每行只有两列。
        「原词」「译名」只是格式占位说明，严禁把它们当作输出内容；不要编号、解释或 Markdown。
        """
    }

    // MARK: Example echo defense

    /// Bump when the translation prompt or output contract changes in a way
    /// that makes older cached translations suspect. Caches with a lower
    /// version are reported stale so they get re-translated.
    static let currentAgentVersion = 3

    /// The few-shot example sentences embedded in translation prompts. Small
    /// models sometimes parrot them back—verbatim or lightly rephrased—as the
    /// "translation" of an unrelated paragraph. Outputs must be scrubbed of
    /// these before parsing.
    static func exampleEchoLines(language: TranslationLanguage) -> [String] {
        let japanese = ["「行くぞ」と兄は言った。", "外は雨だった。", "「行くぞ」と兄は言った。外は雨だった。"]
        let targets: [String] = language == .english
            ? ["\"Let's go,\" my brother said.", "It was raining outside.",
               "\"Let's go,\" my brother said. It was raining outside."]
            : ["「走吧。」哥哥说。", "外面下着雨。", "「走吧。」哥哥说。外面下着雨。"]
        return japanese + targets
    }

    /// Width/case-folded, whitespace- and quote-free form for echo matching.
    static func normalizeEchoLine(_ raw: String) -> String {
        raw.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
            .components(separatedBy: CharacterSet(charactersIn: " \t　\"'「」『』“”"))
            .joined()
    }

    /// Character-bigram Jaccard similarity. Catches lightly rephrased echoes
    /// ("「走！」哥哥说道。外面下着雨。" vs the example "「走吧。」哥哥说。外面下着雨。")
    /// that exact matching would miss.
    static func bigramSimilarity(_ a: String, _ b: String) -> Double {
        func bigrams(_ s: String) -> Set<String> {
            let chars = Array(s)
            guard chars.count >= 2 else { return s.isEmpty ? [] : [s] }
            return Set((0..<chars.count - 1).map { String([chars[$0], chars[$0 + 1]]) })
        }
        let setA = bigrams(a)
        let setB = bigrams(b)
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let intersection = setA.intersection(setB).count
        return Double(intersection) / Double(setA.count + setB.count - intersection)
    }

    /// True when a parsed segment is the few-shot example parroted back:
    /// exact match, containment (short segments only, so a genuine long
    /// translation that happens to mention rain is safe), or high similarity.
    static func isExampleEcho(_ text: String, language: TranslationLanguage) -> Bool {
        let normalized = normalizeEchoLine(text)
        guard !normalized.isEmpty else { return false }
        for line in exampleEchoLines(language: language) {
            let example = normalizeEchoLine(line)
            guard example.count >= 4 else { continue }
            if normalized == example { return true }
            if normalized.count <= example.count * 2 {
                if normalized.contains(example) { return true }
                // Short lines share most bigrams with the example by accident
                // ("下着雨。" scored 0.60, "哥哥说。" 0.50), so they were rejected as
                // echoes and the paragraph ended up untranslated. Only a near-copy
                // counts for them; a real echo scores ~1.0 either way.
                let threshold = normalized.count < 24 ? 0.75 : 0.45
                if bigramSimilarity(normalized, example) >= threshold { return true }
            }
        }
        return false
    }

    /// Removes few-shot example echoes and prompt-section header echoes from
    /// raw model output before parsing.
    static func stripExampleEcho(_ output: String, language: TranslationLanguage) -> String {
        let banned = Set(exampleEchoLines(language: language).map(normalizeEchoLine))
        let headerKeywords = ["译文", "原文", "示例", "约束", "格式", "前文", "术语", "输出"]
        let kept = output
            .replacingOccurrences(of: "```", with: "")
            .components(separatedBy: .newlines)
            .filter { line in
                let normalized = normalizeEchoLine(line)
                guard !normalized.isEmpty else { return true }
                if banned.contains(normalized) { return false }
                if normalized.hasPrefix("【"), normalized.hasSuffix("】"),
                   headerKeywords.contains(where: { normalized.contains($0) }) {
                    return false
                }
                return true
            }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Column labels from the output contracts. The 2B model sometimes echoes
    /// them as content; they must never be parsed or stored as terms/targets.
    static let formatLabels: Set<String> = [
        "原词", "原文", "译名", "译文", "翻译", "说明", "类型", "上下文",
        "输出", "格式", "候选", "source", "target", "note"
    ]

    /// A target is corrupt when it is a leaked format label or carries raw
    /// `|` column separators from a malformed row.
    static func isCorruptTermTarget(_ raw: String) -> Bool {
        if raw.contains("|") { return true }
        return formatLabels.contains(normalizeTermKey(raw))
    }

    /// Parses the structured `source|target` line contract. Source echo makes
    /// pair alignment verifiable instead of trusting row order alone.
    static func parseTermPairs(_ output: String,
                               expectedSources: [String]) -> [String: String] {
        let expected = Set(expectedSources.map { normalizeTermKey($0) })
        var entries: [(key: String?, target: String)] = []

        for rawLine in output
            .replacingOccurrences(of: "```", with: "")
            .components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            line = line.replacingOccurrences(
                of: #"^\s*(?:[-•·*]|\d+[.)、．])\s*"#,
                with: "",
                options: .regularExpression
            )
            let metadata = ["原词：", "原词:", "原文：", "原文:", "类型：", "类型:",
                            "上下文：", "上下文:", "说明：", "说明:"]
            if metadata.contains(where: { line.hasPrefix($0) }) { continue }

            let columns = line.split(separator: "|", omittingEmptySubsequences: false)
            if columns.count >= 2 {
                // Extra columns (notes the model was told not to add) are
                // dropped instead of leaking into the target.
                let left = String(columns[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(columns[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                let leftKey = normalizeTermKey(left)
                let rightKey = normalizeTermKey(right)
                guard !right.isEmpty else { continue }
                if formatLabels.contains(leftKey) || formatLabels.contains(rightKey) {
                    continue
                }
                if expected.contains(leftKey) {
                    entries.append((leftKey, right))
                } else if expected.contains(rightKey) {
                    entries.append((rightKey, left))
                } else {
                    // The 2B model usually emits target-first rows and may
                    // rewrite the source column. Preserve the target as a
                    // positional fallback; the caller only uses positional
                    // assignment when the row count matches the request.
                    entries.append((nil, left.isEmpty ? right : left))
                }
            } else if !line.isEmpty, !isCorruptTermTarget(line) {
                entries.append((nil, line))
            }
        }

        guard !entries.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for entry in entries {
            guard let key = entry.key,
                  let source = expectedSources.first(where: { normalizeTermKey($0) == key }),
                  !entry.target.isEmpty,
                  !isCorruptTermTarget(entry.target) else { continue }
            result[source] = entry.target
        }

        if entries.count == expectedSources.count {
            let unmatchedTargets = entries
                .filter { $0.key == nil }
                .map(\.target)
                .filter { !isCorruptTermTarget($0) }
            var targetIndex = 0
            for source in expectedSources where result[source] == nil {
                guard targetIndex < unmatchedTargets.count else { break }
                let target = unmatchedTargets[targetIndex]
                targetIndex += 1
                if !target.isEmpty { result[source] = target }
            }
        }
        return result
    }

    /// Folds width, case and surrounding quotes for pair matching only.
    static func normalizeTermKey(_ raw: String) -> String {
        trimTermQuotes(raw)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func looksLikeTerm(_ raw: String) -> Bool {
        let text = trimTermQuotes(raw)
        guard text.count >= 1, text.count <= 60 else { return false }
        // Do not forbid ASCII spaces here: Western names and terms use them
        // ("John Stone"). Sentence punctuation is still rejected.
        let forbidden = CharacterSet(charactersIn: "。！？!?、，,；;：:「」『』（）()\u{3000}\n\r\t")
        guard text.rangeOfCharacter(from: forbidden) == nil else { return false }

        let hasKanaOrKanji = text.unicodeScalars.contains { scalar in
            (0x30A0...0x30FF).contains(scalar.value)
                || (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }
        let hasLatin = text.unicodeScalars.contains { scalar in
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        }
        guard hasKanaOrKanji || hasLatin else { return false }

        if hasLatin, !hasKanaOrKanji {
            // Western names and terms may contain spaces, hyphens, apostrophes
            // and middle dots. Reject sentence-like strings.
            let allowedLatin = CharacterSet(charactersIn: " -'’・.")
            guard text.unicodeScalars.allSatisfy({
                (0x41...0x5A).contains($0.value)
                    || (0x61...0x7A).contains($0.value)
                    || (0x30...0x39).contains($0.value)
                    || allowedLatin.contains($0)
            }) else { return false }
            guard text.rangeOfCharacter(from: .letters) != nil else { return false }
        }
        return true
    }

    static func looksLikeProperName(_ raw: String) -> Bool {
        let text = trimTermQuotes(raw)
        guard text.count >= 1, text.count <= 48 else { return false }
        // ASCII spaces are part of Western full names.
        let forbidden = CharacterSet(charactersIn: "。！？!?、，,；;：:「」『』（）()\u{3000}\n\r\t")
        guard text.rangeOfCharacter(from: forbidden) == nil else { return false }
        // Person names can be kanji, katakana, or Western Latin names,
        // optionally separated by a middle dot or spaces.
        return text.unicodeScalars.allSatisfy { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x30A0...0x30FF).contains(scalar.value)
                || (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
                || scalar.value == 0x30FB // ・
                || scalar.value == 0x3005 // 々
                || scalar.value == 0x20   // space
                || scalar.value == 0x27   // '
                || scalar.value == 0x2D   // -
                || scalar.value == 0x2019 // ’
        }
    }

    /// Generic CJK fallback: Japanese kanji-only terms often use traditional
    /// forms. ICU can produce a simplified Chinese candidate without a
    /// per-novel dictionary.
    static func simplifiedKanji(_ raw: String) -> String? {
        let text = trimTermQuotes(raw)
        guard !text.isEmpty else { return nil }
        let transformed = text.applyingTransform(
            StringTransform("Traditional-Simplified"),
            reverse: false
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let transformed, !transformed.isEmpty, transformed != text else { return nil }
        return transformed
    }

    /// Auto-added glossary targets must be actual target-language terms, not
    /// echoed source text or a sentence the model improvised.
    static func normalizeTermTarget(_ raw: String) -> String {
        trimTermQuotes(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?、，,；;：:"))
    }

    static func isUsableTermTarget(_ raw: String, source: String) -> Bool {
        let target = normalizeTermTarget(raw)
        guard !target.isEmpty, target.count <= 30 else { return false }
        guard !isCorruptTermTarget(target) else { return false }
        guard target != source else {
            // A kanji-only name may legitimately stay the same.
            return !source.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        }
        // A target containing Japanese kana is usually an untranslated fragment.
        guard !target.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) else {
            return false
        }
        return target.unicodeScalars.contains { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
                || (0x30...0x39).contains(scalar.value)
        }
    }

    static func trimTermQuotes(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t「」『』“”\"'"))
    }

    /// The scanner sometimes fuses a first-person pronoun onto a name
    /// ("私ニア・リストン" from sentences like 私ニア・リストンは…). Split it
    /// only when the remainder stands alone in the text as a katakana-style
    /// name, so legitimate prefixes (武神リュト・ビリアン) stay untouched.
    static func splitLeadingPronoun(_ source: String, in text: String) -> String? {
        let pronouns = ["あたし", "わたくし", "わたし", "ぼく", "おれ", "私", "僕", "俺", "儂", "我", "吾"]
        for pronoun in pronouns where source.hasPrefix(pronoun) && source.count > pronoun.count {
            let rest = String(source.dropFirst(pronoun.count))
            let katakanaOnly = rest.unicodeScalars.allSatisfy {
                (0x30A0...0x30FF).contains($0.value) || $0.value == 0x30FB
            }
            guard rest.contains("・") || katakanaOnly,
                  looksLikeProperName(rest),
                  text.contains(rest) else { continue }
            return rest
        }
        return nil
    }

    static func termTranslationPrompt(entries: [(source: String, note: String)],
                                      language: TranslationLanguage,
                                      novelTitle: String) -> String {
        let lines = entries.enumerated().map { index, entry in
            let note = entry.note.isEmpty ? "名词/术语" : entry.note
            return "\(index + 1). 原词：\(entry.source)\n   类型：\(note)"
        }.joined(separator: "\n")
        let exampleTarget = language == .english ? "Lute Bilian" : "吕托·比利安"
        return """
        请将以下日文小说《\(novelTitle)》中的术语翻译为\(language.promptName)。

        \(lines)

        【要求】
        1. 每行只输出一条，格式为：原词|译名。原词从输入原样复制，不要编号、解释或 Markdown。
        2. 每行只有两列，译名里不要写类型、说明或第二个竖线。
        3. 「原词」「译名」只是格式占位说明，严禁把它们当作输出内容。
        4. 不要保留日文原词作为译名（汉字人名除外）；人名优先保留原汉字或按日文读音音译；称号/身份不要当成人名；地名/组织保留专名性。
        5. 普通名词也必须给出自然译名，不要省略任何一行。

        示例输出（只示范格式，不要照抄内容）：
        リュト・ビリアン|\(exampleTarget)
        睡眠薬|\(language == .english ? "sleeping pills" : "安眠药")
        """
    }

    static func parseExtractedTerms(_ output: String) -> [GlossarySuggestion] {
        let cleaned = output
            .replacingOccurrences(of: "```", with: "")
            .components(separatedBy: .newlines)
        var result: [GlossarySuggestion] = []
        var seen = Set<String>()

        for rawLine in cleaned {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            line = line.replacingOccurrences(
                of: #"^\s*(?:[-•·*]|\d+[.)、．])\s*"#,
                with: "",
                options: .regularExpression
            )
            let columns = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard columns.count >= 2 else { continue }
            let source = String(columns[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let target = String(columns[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let note = columns.count > 2
                ? String(columns[2]).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            guard !source.isEmpty, source.count <= 60 else { continue }
            let key = source.lowercased()
            guard seen.insert(key).inserted else { continue }
            // A header echo ("原文|译名|说明") is never a real term.
            guard !formatLabels.contains(normalizeTermKey(source)) else { continue }
            let cleanTarget = isCorruptTermTarget(target) ? "" : target
            result.append(GlossarySuggestion(
                source: source,
                target: cleanTarget,
                note: note.isEmpty ? "智能体从原文提取" : note
            ))
            if result.count >= 200 { break }
        }
        return result
    }

    static func parseTermTranslations(_ output: String, expected: Int) -> [String] {
        guard expected > 0 else { return [] }
        let rawLines = output
            .replacingOccurrences(of: "```", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var result: [String] = []
        for var line in rawLines {
            line = line.replacingOccurrences(
                of: #"^\s*(?:[-•·*]|\d+[.)、．])\s*"#,
                with: "",
                options: .regularExpression
            )
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"“”「」『』"))
            if !line.isEmpty { result.append(line) }
        }
        return result.count == expected ? result : []
    }

    // MARK: Parsing

    static func parseSegmented(_ output: String,
                               expectedCount: Int,
                               language: TranslationLanguage) -> [String]? {
        guard expectedCount > 0 else { return [] }
        let cleaned = stripExampleEcho(output, language: language)
        guard expectedCount > 1 else {
            guard !cleaned.isEmpty, !isExampleEcho(cleaned, language: language) else { return nil }
            return [cleaned]
        }

        let pattern = #"@@SEG(\d+)@@"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let ns = cleaned as NSString
        let all = regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
        guard !all.isEmpty else { return nil }

        var segments: [Int: String] = [:]
        for (index, match) in all.enumerated() {
            guard match.numberOfRanges > 1,
                  let number = Int(ns.substring(with: match.range(at: 1))) else { continue }
            let start = match.range.location + match.range.length
            let end = index + 1 < all.count ? all[index + 1].range.location : ns.length
            guard start <= end else { continue }
            var text = ns.substring(with: NSRange(location: start, length: end - start))
            if text.hasPrefix("\n") { text.removeFirst() }
            segments[number - 1] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // The numbering has to cover exactly 1...expectedCount. A model that
        // counts from 0, repeats a number or skips one still yields the right
        // number of keys, and used to pass this check with every paragraph's
        // translation shifted by one.
        guard Set(segments.keys) == Set(0..<expectedCount) else { return nil }
        let ordered = (0..<expectedCount).map { segments[$0] ?? "" }
        // A segment that is just the few-shot example parroted back poisons
        // the cache with wrong translations; reject the whole parse so the
        // caller can retry without the example in the prompt.
        guard !ordered.contains(where: { isExampleEcho($0, language: language) }) else { return nil }
        return ordered
    }

    static func normalizeTargetText(_ text: String) -> String {
        var value = text
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
        value = value.replacingOccurrences(
            of: #"(?<=[，。！？；：、])\s+"#,
            with: "",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"\s+([，。！？；：、])"#,
            with: "$1",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"\n{3,}"#,
            with: "\n\n",
            options: .regularExpression
        )
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Rewrites any proper noun the model left in the source language. The scan
    /// is a single pass over the *original* text with longest-match-first, so a
    /// replacement can never be rewritten again (王→国王 used to turn 王子 into
    /// 国王子) and リュト・ビリアン always wins over the shorter リュト,
    /// independently of Swift's per-process dictionary ordering.
    static func enforceGlossary(_ text: String, glossary: [String: String]) -> String {
        let entries = glossary.filter { !$0.key.isEmpty && !$0.value.isEmpty && $0.key != $0.value }
        guard !entries.isEmpty, !text.isEmpty else { return text }

        var byFirst: [Character: [(key: [Character], target: String)]] = [:]
        for entry in entries.sorted(by: { $0.key.count > $1.key.count }) {
            let key = Array(entry.key)
            guard let first = key.first else { continue }
            byFirst[first, default: []].append((key, entry.value))
        }

        let source = Array(text)
        var result = String()
        result.reserveCapacity(text.count)
        var index = 0
        while index < source.count {
            var matched = false
            if let candidates = byFirst[source[index]] {
                for candidate in candidates {
                    let length = candidate.key.count
                    guard index + length <= source.count else { continue }
                    guard Array(source[index..<(index + length)]) == candidate.key else { continue }
                    // A single character is almost always a fragment of a compound
                    // (王 inside 王子 / 魔王 / 王都). Only enforce it standalone.
                    if length == 1, isCompoundNeighbour(source, at: index) { continue }
                    result.append(candidate.target)
                    index += length
                    matched = true
                    break
                }
            }
            if !matched {
                result.append(source[index])
                index += 1
            }
        }
        return result
    }

    private static func isCompoundNeighbour(_ characters: [Character], at index: Int) -> Bool {
        let previous = index > 0 ? characters[index - 1] : nil
        let next = index + 1 < characters.count ? characters[index + 1] : nil
        if let previous, isIdeographic(previous) { return true }
        if let next, isIdeographic(next) { return true }
        // A kanji core inside a kana word (お兄さん) is a compound too. A lone
        // character followed by a particle (王は / 王の / 王です) is a real
        // standalone name and must still be enforced.
        if let next, isParticle(next) { return false }
        if let previous, isKana(previous), let next, isKana(next) { return true }
        return false
    }

    /// Particles that mark the end of a noun in Japanese. Used only to tell a
    /// standalone one-character name from a fragment inside a word.
    private static let particles: Set<Character> = [
        "は", "が", "を", "に", "で", "と", "も", "へ", "や", "の", "か", "ね", "よ", "ぞ", "ぜ", "わ"
    ]

    private static func isParticle(_ character: Character) -> Bool {
        particles.contains(character)
    }

    private static func isIdeographic(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)      // CJK Unified Ideographs
                || (0x3400...0x4DBF).contains(scalar.value) // Extension A
                || scalar.value == 0x3005                   // 々
        }
    }

    private static func isKana(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value)      // Hiragana
                || (0x30A0...0x30FF).contains(scalar.value) // Katakana
        }
    }
}

extension Error {
    /// Cancellation as reported by the llama bridge. Classified here because this
    /// file is the one that can see `LlamaBridge`; the rest of the app should not
    /// have to import it just to tell "the user cancelled" from a real failure.
    var isEngineCancellation: Bool {
        #if canImport(LlamaBridge)
        if let llamaError = self as? LlamaError, case .cancelled = llamaError {
            return true
        }
        #endif
        return isAppCancellation
    }
}
