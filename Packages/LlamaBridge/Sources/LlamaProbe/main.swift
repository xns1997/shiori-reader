import Foundation
import LlamaBridge

var arguments = Array(CommandLine.arguments.dropFirst())

var style = LlamaPromptStyle.chatML
if let index = arguments.firstIndex(where: { $0.hasPrefix("--style=") }) {
    let raw = String(arguments.remove(at: index).dropFirst("--style=".count))
    switch raw.lowercased() {
    case "minicpm5": style = .miniCPM5ReasoningOff
    case "qwen4": style = .qwen4ReasoningOff
    default: style = .chatML
    }
}

guard let modelPath = arguments.first else {
    fputs("usage: LlamaProbe [--style=chatml|minicpm5|qwen4] <model.gguf> [prompt ...]\n", stderr)
    exit(2)
}

let defaultPrompt = "请将以下日语小说文本翻译成简体中文，并且严格遵循所有约束要求。\n\n【源文】\n　旧校舎のトイレに四人の男子生徒が集まっている。\n　そのうち三人が一人に殴る蹴るの暴行を加えていた。\n\n【约束要求】\n1. 【注意】保留原有分段，使用自然的中文文学叙事语言。\n\n只输出译文，不要有任何额外说明。"
let prompts = arguments.count >= 2 ? Array(arguments.dropFirst()) : [defaultPrompt]

let options: LlamaModelOptions
switch style {
case .miniCPM5ReasoningOff:
    options = LlamaModelOptions(
        promptStyle: .miniCPM5ReasoningOff,
        sampling: .miniCPM5NonThinking,
        lazyLoading: false,
        keepsEngramOnCPU: false
    )
case .qwen4ReasoningOff:
    options = LlamaModelOptions(
        promptStyle: .qwen4ReasoningOff,
        sampling: LlamaSampling(
            temperature: 0.7,
            topK: 20,
            topP: 0.8,
            minP: 0,
            presencePenalty: 1.5,
            repetitionPenalty: 1
        ),
        lazyLoading: true,
        keepsEngramOnCPU: true
    )
case .chatML:
    options = .default
}

do {
    let start = Date()
    let runner = try LlamaRunner(
        modelPath: modelPath,
        contextLength: 4096,
        options: options
    )
    let loaded = Date()
    print("MODEL: \(modelPath)")
    print("STYLE: \(style)")
    print("LOAD_SECONDS: \(String(format: "%.1f", loaded.timeIntervalSince(start)))")
    for (index, prompt) in prompts.enumerated() {
        let callStart = Date()
        let output = try runner.complete(userText: prompt, maxTokens: 512)
        if let metrics = runner.lastMetrics {
            print("PROMPT_TOKENS: \(metrics.promptTokens)  OUTPUT_TOKENS: \(metrics.outputTokens)")
            print("PREFILL_TPs: \(String(format: "%.1f", metrics.prefillTokensPerSecond))  DECODE_TPs: \(String(format: "%.1f", metrics.decodeTokensPerSecond))")
        }
        print("CALL_\(index + 1)_SECONDS: \(String(format: "%.1f", Date().timeIntervalSince(callStart)))")
        print("--- OUTPUT \(index + 1) ---")
        print(output)
    }
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
