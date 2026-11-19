import Foundation
import LlamaBridge

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("usage: LlamaProbe <model.gguf> [prompt ...]\n", stderr)
    exit(2)
}
let modelPath = arguments[1]
let defaultPrompt = "请将以下日语小说文本翻译成简体中文，并且严格遵循所有约束要求。\n\n【源文】\n　旧校舎のトイレに四人の男子生徒が集まっている。\n　そのうち三人が一人に殴る蹴るの暴行を加えていた。\n\n【约束要求】\n1. 【注意】保留原有分段，使用自然的中文文学叙事语言。\n\n只输出译文，不要有任何额外说明。"
let prompts = arguments.count >= 3 ? Array(arguments.dropFirst(2)) : [defaultPrompt]

do {
    let start = Date()
    let runner = try LlamaRunner(modelPath: modelPath, contextLength: 4096)
    let loaded = Date()
    print("MODEL: \(modelPath)")
    print("LOAD_SECONDS: \(String(format: "%.1f", loaded.timeIntervalSince(start)))")
    for (index, prompt) in prompts.enumerated() {
        let callStart = Date()
        let output = try runner.complete(prompt: LlamaRunner.chatMLPrompt(prompt), maxTokens: 512)
        print("CALL_\(index + 1)_SECONDS: \(String(format: "%.1f", Date().timeIntervalSince(callStart)))")
        print("--- OUTPUT \(index + 1) ---")
        print(output)
    }
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
