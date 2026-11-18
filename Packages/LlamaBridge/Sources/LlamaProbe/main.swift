import Foundation
import LlamaBridge

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("usage: LlamaProbe <model.gguf> [prompt]\n", stderr)
    exit(2)
}
let modelPath = arguments[1]
let prompt = arguments.count >= 3
    ? arguments[2]
    : "请将以下日语小说文本翻译成简体中文，并且严格遵循所有约束要求。\n\n【源文】\n　旧校舎のトイレに四人の男子生徒が集まっている。\n　そのうち三人が一人に殴る蹴るの暴行を加えていた。\n\n【约束要求】\n1. 【注意】保留原有分段，使用自然的中文文学叙事语言。\n\n只输出译文，不要有任何额外说明。"

do {
    let start = Date()
    let runner = try LlamaRunner(modelPath: modelPath, contextLength: 4096)
    let loaded = Date()
    let output = try runner.complete(prompt: LlamaRunner.chatMLPrompt(prompt), maxTokens: 512)
    let finished = Date()
    print("MODEL: \(modelPath)")
    print("LOAD_SECONDS: \(String(format: "%.1f", loaded.timeIntervalSince(start)))")
    print("GEN_SECONDS: \(String(format: "%.1f", finished.timeIntervalSince(loaded)))")
    print("--- OUTPUT ---")
    print(output)
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
