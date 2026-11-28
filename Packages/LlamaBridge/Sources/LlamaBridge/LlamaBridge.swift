import Foundation
import llama

public enum LlamaError: LocalizedError {
    case modelMissing(String)
    case modelLoad(String)
    case contextCreation
    case tokenization(Int32)
    case decoding(Int32)
    case cancelled
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let path): "找不到模型文件：\(path)"
        case .modelLoad(let message): "模型加载失败：\(message)"
        case .contextCreation: "无法创建模型上下文。设备可用内存可能不足。"
        case .tokenization(let code): "输入文本无法进行分词（\(code)）。"
        case .decoding(let code): "模型推理失败（\(code)）。"
        case .cancelled: "翻译已取消。"
        case .emptyOutput: "模型没有生成内容。"
        }
    }
}

/// A single, reusable llama.cpp session. Access must be serialized by the caller.
public final class LlamaRunner: @unchecked Sendable {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var batch: llama_batch?
    private var batchCapacity: Int32 = 0
    private var generationThreads: Int32 = 0
    private var batchThreads: Int32 = 0
    private let cancelLock = NSLock()
    private var cancelled = false

    public private(set) var modelPath: String = ""
    public private(set) var contextLength: Int = 0
    public private(set) var modelName: String = ""

    private static let backendInitialization: Void = {
        llama_backend_init()
    }()

    public init(modelPath: String,
                contextLength: Int = 4096,
                threadCount: Int? = nil,
                batchThreadCount: Int? = nil,
                batchSize: Int = 512) throws {
        _ = Self.backendInitialization
        let resolvedContextLength = min(max(256, contextLength), 1_048_576)
        self.modelPath = modelPath
        self.contextLength = resolvedContextLength

        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = Int32(max(2, min(threadCount ?? max(2, cores / 2), 32)))
        let batchThreads = Int32(max(2, min(batchThreadCount ?? Int(threads), 32)))
        let resolvedBatchSize = max(1, min(batchSize, 2_048))
        self.generationThreads = threads
        self.batchThreads = batchThreads

        var modelParams = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelParams.n_gpu_layers = 0
        #else
        modelParams.n_gpu_layers = 99
        #endif
        modelParams.split_mode = LLAMA_SPLIT_MODE_NONE

        guard let loadedModel = llama_model_load_from_file(modelPath, modelParams) else {
            throw LlamaError.modelLoad("无法读取 \(URL(fileURLWithPath: modelPath).lastPathComponent)")
        }
        model = loadedModel
        vocab = llama_model_get_vocab(loadedModel)
        modelName = URL(fileURLWithPath: modelPath).lastPathComponent

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(resolvedContextLength)
        contextParams.n_batch = UInt32(resolvedBatchSize)
        contextParams.n_ubatch = UInt32(min(resolvedBatchSize, 256))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = batchThreads
        contextParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
        contextParams.no_perf = true

        guard let createdContext = llama_init_from_model(loadedModel, contextParams) else {
            llama_model_free(loadedModel)
            model = nil
            throw LlamaError.contextCreation
        }
        context = createdContext

        let capacity = Int32(resolvedBatchSize)
        batch = llama_batch_init(capacity, 0, 1)
        batchCapacity = capacity
    }

    deinit {
        unload()
    }

    /// Adjusts generation and prompt-processing parallelism without rebuilding
    /// the context. Safe to call between generations.
    public func setThreadCounts(generation: Int32, batch: Int32) {
        guard let context else { return }
        generationThreads = max(2, generation)
        batchThreads = max(2, batch)
        llama_set_n_threads(context, generationThreads, batchThreads)
    }

    public func unload() {
        if let batch {
            let copy = batch
            llama_batch_free(copy)
            self.batch = nil
        }
        if let context {
            llama_free(context)
            self.context = nil
        }
        if let model {
            llama_model_free(model)
            self.model = nil
        }
        vocab = nil
        batchCapacity = 0
    }

    public func cancel() {
        cancelLock.lock()
        cancelled = true
        cancelLock.unlock()
    }

    public func resetCancellation() {
        cancelLock.lock()
        cancelled = false
        cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelled
    }

    /// Generates a completion for a raw ChatML prompt. The prompt is expected to
    /// end with the assistant generation prefix.
    public func complete(prompt: String,
                         maxTokens: Int = 1200,
                         onToken: ((String) -> Void)? = nil) throws -> String {
        guard let context, let vocab else {
            throw LlamaError.modelLoad("模型尚未加载")
        }
        resetCancellation()

        guard let memory = llama_get_memory(context) else {
            throw LlamaError.contextCreation
        }
        // Prefix reuse was evaluated and dropped: this model family has
        // recurrent (gated delta net) layers whose state cannot be truncated
        // mid-stream (partial seq_rm returns false), and seq_cp asserts on
        // its non-full KV buffer. A full clear is the only safe reset.
        llama_memory_clear(memory, true)

        // Tokenize. `parse_special` lets ChatML markers become their control tokens.
        var initial = [llama_token](repeating: 0, count: max(64, prompt.utf8.count + 16))
        let needed = llama_tokenize(
            vocab,
            prompt,
            Int32(prompt.utf8.count),
            &initial,
            Int32(initial.count),
            false,
            true
        )
        if needed < 0 {
            initial = [llama_token](repeating: 0, count: Int(-needed) + 8)
            let retry = llama_tokenize(
                vocab,
                prompt,
                Int32(prompt.utf8.count),
                &initial,
                Int32(initial.count),
                false,
                true
            )
            guard retry > 0, Int(retry) <= initial.count else {
                throw LlamaError.tokenization(retry)
            }
            initial.removeSubrange(Int(retry)..<initial.count)
        } else {
            guard needed > 0, Int(needed) <= initial.count else {
                throw LlamaError.tokenization(needed)
            }
            initial.removeSubrange(Int(needed)..<initial.count)
        }

        // Always leave room for at least one output token, and never budget more
        // than the window has left. The old fixed 32-token reservation let a long
        // prompt consume the whole context, after which the generation loop simply
        // stopped and returned a mid-sentence fragment as a successful result.
        guard initial.count < contextLength else {
            throw LlamaError.tokenization(Int32(initial.count))
        }

        let outputBudget = max(1, min(maxTokens, contextLength - initial.count - 1))
        let tokens = initial
        let batchSize = Int(batchCapacity)

        // Evaluate the prompt in chunks that fit the logical batch.
        var cursor = 0
        while cursor < tokens.count {
            // Prompt evaluation is the longest single phase on a phone; without
            // this a cancel only took effect after the whole prompt was decoded.
            if isCancelled { throw LlamaError.cancelled }
            let take = min(batchSize, tokens.count - cursor)
            guard var batch = self.batch else { throw LlamaError.contextCreation }
            batch.n_tokens = Int32(take)
            for offset in 0..<take {
                let index = cursor + offset
                batch.token[index - cursor] = tokens[index]
                batch.pos[index - cursor] = Int32(index)
                batch.n_seq_id[index - cursor] = 1
                if let ids = batch.seq_id?[index - cursor] {
                    ids[0] = 0
                }
                batch.logits[index - cursor] = (index == tokens.count - 1) ? 1 : 0
            }
            let result = llama_decode(context, batch)
            guard result == 0 else { throw LlamaError.decoding(result) }
            cursor += take
        }

        var outputBytes = [UInt8]()
        outputBytes.reserveCapacity(outputBudget * 3)
        var produced = 0
        var position = tokens.count

        guard let greedy = llama_sampler_init_greedy() else {
            throw LlamaError.contextCreation
        }
        defer { llama_sampler_free(greedy) }

        while produced < outputBudget {
            if isCancelled { throw LlamaError.cancelled }
            if produced > 0, produced % 32 == 0 {
                // Thread counts are updated between chunks; this is the
                // last-resort backpressure while a single generation runs.
                switch ProcessInfo.processInfo.thermalState {
                case .critical: Thread.sleep(forTimeInterval: 0.25)
                case .serious: Thread.sleep(forTimeInterval: 0.06)
                default: break
                }
            }
            guard var batch = self.batch else { break }
            let token = llama_sampler_sample(greedy, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            llama_sampler_accept(greedy, token)

            var piece = [CChar](repeating: 0, count: 256)
            var length = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if length < 0 {
                piece = [CChar](repeating: 0, count: Int(-length) + 8)
                length = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            }
            if length > 0 {
                for index in 0..<Int(length) {
                    outputBytes.append(UInt8(bitPattern: piece[index]))
                }
                if let onToken {
                    let slice = outputBytes.suffix(16)
                    let preview = String(decoding: slice, as: UTF8.self)
                    onToken(preview)
                }
            }

            guard position < contextLength else { break }
            batch.n_tokens = 1
            batch.token[0] = token
            batch.pos[0] = Int32(position)
            batch.n_seq_id[0] = 1
            if let ids = batch.seq_id?[0] { ids[0] = 0 }
            batch.logits[0] = 1
            position += 1
            produced += 1

            let result = llama_decode(context, batch)
            guard result == 0 else { throw LlamaError.decoding(result) }
        }

        var result = String(decoding: outputBytes, as: UTF8.self)
            .replacingOccurrences(of: "<|im_end|>", with: "")
            .replacingOccurrences(of: "<|endoftext|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let closing = result.range(of: "</think>") {
            result = String(result[closing.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if result.hasPrefix("<|im_start|>assistant") {
            result = result.replacingOccurrences(of: "<|im_start|>assistant", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !result.isEmpty else { throw LlamaError.emptyOutput }
        return result
    }

    /// Formats a prompt using the ChatML template shipped with Qwen 3.5 based
    /// Index-Translate models, with reasoning explicitly disabled.
    public static func chatMLPrompt(_ userText: String) -> String {
        """
        <|im_start|>user
        \(userText)<|im_end|>
        <|im_start|>assistant
        <think>

        </think>

        """
    }
}
