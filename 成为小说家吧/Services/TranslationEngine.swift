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
    private var budget: InferenceBudget?

    var isLoaded: Bool {
        #if canImport(LlamaBridge)
        runner != nil
        #else
        false
        #endif
    }

    var loadedContext: Int { loadedContextLength }

    func matches(modelURL: URL, contextLength: Int) -> Bool {
        #if canImport(LlamaBridge)
        return loadedPath == modelURL.path && loadedContextLength == contextLength && runner != nil
        #else
        return false
        #endif
    }

    func load(modelURL: URL, contextLength: Int = 8_192) throws {
        #if canImport(LlamaBridge)
        if loadedPath == modelURL.path, loadedContextLength == contextLength, runner != nil {
            return
        }
        unload()
        let currentBudget = InferencePolicy.currentBudget()
        let created = try LlamaRunner(
            modelPath: modelURL.path,
            contextLength: contextLength,
            threadCount: Int(currentBudget.generationThreads),
            batchThreadCount: Int(currentBudget.batchThreads),
            batchSize: Int(currentBudget.batchSize)
        )
        runner = created
        runnerBox.set(created)
        loadedPath = modelURL.path
        loadedContextLength = contextLength
        budget = currentBudget
        #else
        throw TranslationError.engineUnavailable
        #endif
    }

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
            prompt: LlamaRunner.chatMLPrompt(prompt),
            maxTokens: maxTokens
        )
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

    private static func splitLongParagraph(_ text: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var remaining = text
        while remaining.count > limit {
            let cutoff = remaining.index(remaining.startIndex, offsetBy: limit)
            let prefix = remaining[..<cutoff]
            let splitIndex = prefix.lastIndex(where: { "。！？…」』".contains($0) }) ?? cutoff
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
                                  maxGlossaryTerms: Int = 80) -> String {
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

        return """
        请将以下日语小说《\(novelTitle)》的\(genre)当前片段翻译成\(language.promptName)，并且严格遵循所有约束要求。
        \(contextBlock)
        【当前原文】
        \(source.trimmingCharacters(in: .whitespacesAndNewlines))

        【约束要求】
        \(constraintText)

        只输出当前原文的译文，不要输出前文参考，不要有任何额外说明。
        """
    }

    static func termDecisionPrompt(entries: [(source: String, context: String)],
                                   language: TranslationLanguage,
                                   novelTitle: String) -> String {
        let blocks = entries.enumerated().map { index, entry in
            let context = entry.context.isEmpty ? "（无可用上下文）" : entry.context
            return """
            \(index + 1). 原词：\(entry.source)
               上下文：\(context)
            """
        }.joined(separator: "\n\n")
        return """
        请根据上下文，为《\(novelTitle)》中的日文人物、地点、组织、称号和设定术语确定\(language.promptName)译名。

        【判断原则】
        1. 先判断类型：人名、地名、组织/国家、种族、职业/称号、技能/魔法、物品/设定。
        2. 人名：\(language == .english ? "按日文读音转写成自然英文拼写，不要保留汉字或假名" : "汉字姓名保留汉字，片假名姓名按常见读音音译")；不要按字面意思翻译姓名。同一人物的全名、简称、别名要统一到最常用的称呼。
        3. 称号、亲属称谓和身份词按上下文选择：例如「父」根据说话人和场合可译成父亲、父王或父皇；「兄」可译成哥哥、兄长或王兄；「殿下」「陛下」保留身份层级。
        4. 组织、技能和设定词可意译，但必须符合当前世界观，不要创造原文没有的设定。
        5. 普通日常名词不要当成专有术语；只保留在本书中反复出现、需要统一译名的词。

        【术语与上下文】
        \(blocks)

        【输出要求】
        1. 按照上面的顺序，每行只输出一个译名。
        2. 不要编号、不要解释、不要输出日文原词或括号注释。
        3. 行数必须与词条数量完全一致。
        """
    }

    static func looksLikeTerm(_ raw: String) -> Bool {
        let text = trimTermQuotes(raw)
        guard text.count >= 2, text.count <= 14 else { return false }
        guard !HeuristicTermExtractor.stopWords.contains(text) else { return false }
        guard !agentStopWords.contains(text) else { return false }
        let forbidden = CharacterSet(charactersIn: "。！？!?、，,；;：:「」『』（）() \u{3000}\n\r\t")
        guard text.rangeOfCharacter(from: forbidden) == nil else { return false }
        // Require a kanji or katakana character. Hiragana-only strings are
        // overwhelmingly grammar words ("です", "ように"), not glossary terms.
        return text.unicodeScalars.contains { scalar in
            (0x30A0...0x30FF).contains(scalar.value)
                || (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }
    }

    /// Everyday words the translation model should handle on its own. A
    /// terminology pass that captures these would pollute the private glossary.
    static let agentStopWords: Set<String> = [
        "トイレ", "リュック", "リュックサック", "ロープ", "グループ", "チャイム",
        "テープ", "ノート", "バケツ", "フック", "ベンチ", "スマートフォン",
        "教室", "校舎", "公園", "学校", "生徒", "男子", "女子", "少年", "少女",
        "先生", "声", "手", "目", "顔", "名前", "時間", "場所", "気持ち",
        "イエーイ", "イエーイ！", "うわっ", "おい", "ははは", "ゲロ",
        "テーブル", "椅子", "ドア", "窓", "ペン", "紙", "コップ", "皿",
        "学生", "高校生", "女子高生", "男子高生", "中学", "高校", "大学",
        "会社", "店", "駅", "電車", "バス", "車", "部屋", "家",
    ]

    static func looksLikeProperName(_ raw: String) -> Bool {
        let text = trimTermQuotes(raw)
        guard text.count >= 1, text.count <= 12 else { return false }
        guard !HeuristicTermExtractor.stopWords.contains(text) else { return false }
        guard !agentStopWords.contains(text) else { return false }
        let forbidden = CharacterSet(charactersIn: "。！？!?、，,；;：:「」『』（）() \u{3000}\n\r\t")
        guard text.rangeOfCharacter(from: forbidden) == nil else { return false }
        // Person names can be kanji or katakana, optionally separated by a
        // middle dot. Hiragana-only strings are almost always grammar words.
        return text.unicodeScalars.allSatisfy { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x30A0...0x30FF).contains(scalar.value)
                || scalar.value == 0x30FB // ・
                || scalar.value == 0x3005 // 々
        }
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

    static func termTranslationPrompt(terms: [String],
                                      language: TranslationLanguage,
                                      novelTitle: String) -> String {
        let lines = terms.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        请将以下日文小说《\(novelTitle)》中的人物、地点、组织和设定术语翻译为\(language.promptName)。

        \(lines)

        【要求】
        1. 保持原有顺序，每行只输出一个译名，行数与输入相同。
        2. 只输出译名，不要编号、不要解释、不要保留日文原词。
        3. 人名：\(language == .english ? "按日文读音转写为自然英文拼写，不保留汉字或假名" : "汉字姓名保留汉字，片假名姓名音译")，不按字面翻译；称号和亲属称谓保留身份关系。
        4. 组织、技能和设定词可意译；普通日常名词不要造术语。
        """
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

    static func parseSegmented(_ output: String, expectedCount: Int) -> [String]? {
        guard expectedCount > 0 else { return [] }
        let cleaned = output
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard expectedCount > 1 else { return [cleaned] }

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

        guard segments.count == expectedCount else { return nil }
        return (0..<expectedCount).map { segments[$0] ?? "" }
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

    static func enforceGlossary(_ text: String, glossary: [String: String]) -> String {
        var result = text
        for (source, target) in glossary where !target.isEmpty && source != target {
            // A model sometimes leaves a proper noun in the source language even
            // when the terminology constraint is present. Nudge it back.
            if result.contains(source) {
                result = result.replacingOccurrences(of: source, with: target)
            }
        }
        return result
    }
}
