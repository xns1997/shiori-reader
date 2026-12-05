import Foundation

// MARK: - Platform and requirements

enum ModelPlatform: String, CaseIterable, Hashable, Sendable {
    case ios
    case macOS

    static var current: ModelPlatform {
        #if os(macOS)
        .macOS
        #else
        .ios
        #endif
    }

    var label: String {
        switch self {
        case .ios: "iPhone / iPad"
        case .macOS: "macOS"
        }
    }
}

struct ModelRequirement: Hashable, Sendable {
    var platforms: Set<ModelPlatform>
    var minimumMemoryGB: Int
    var recommendedMemoryGB: Int
    var note: String?

    var platformLabel: String {
        if platforms == Set(ModelPlatform.allCases) {
            return "全平台"
        }
        return platforms
            .sorted { $0.rawValue < $1.rawValue }
            .map(\.label)
            .joined(separator: " · ")
    }
}

// MARK: - Quantization

/// The Index-Translate-2B GGUF quantizations. The raw value is the tag used in
/// the distributed file name.
enum ModelQuant: String, CaseIterable, Identifiable, Sendable {
    case q2K = "Q2_K"
    case q3KS = "Q3_K_S"
    case q3KM = "Q3_K_M"
    case q3KL = "Q3_K_L"
    case iq4XS = "IQ4_XS"
    case q4KS = "Q4_K_S"
    case q4KM = "Q4_K_M"
    case q5KS = "Q5_K_S"
    case q5KM = "Q5_K_M"
    case q6K = "Q6_K"
    case q8 = "Q8_0"
    case f16 = "f16"

    var id: String { rawValue }

    var fileName: String { "Index-Translate-2B.\(rawValue).gguf" }

    init?(fileName: String) {
        guard fileName.hasPrefix("Index-Translate-2B."), fileName.hasSuffix(".gguf") else {
            return nil
        }
        let tag = String(fileName.dropFirst("Index-Translate-2B.".count).dropLast(".gguf".count))
        self.init(rawValue: tag)
    }

    /// Exact byte counts from the published GGUF repository.
    var expectedBytes: Int64 {
        switch self {
        case .q2K: 990_491_136
        case .q3KS: 1_046_349_312
        case .q3KM: 1_127_802_368
        case .q3KL: 1_195_304_448
        case .iq4XS: 1_234_377_216
        case .q4KS: 1_246_308_864
        case .q4KM: 1_312_164_352
        case .q5KS: 1_415_932_416
        case .q5KM: 1_454_787_072
        case .q6K: 1_606_323_712
        case .q8: 2_076_674_560
        case .f16: 3_897_387_520
        }
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
    }

    var bits: Double {
        switch self {
        case .q2K: 2
        case .q3KS, .q3KM, .q3KL: 3
        case .iq4XS, .q4KS, .q4KM: 4
        case .q5KS, .q5KM: 5
        case .q6K: 6
        case .q8: 8
        case .f16: 16
        }
    }

    var qualityNote: String {
        switch self {
        case .q2K: "2-bit · 质量损失大"
        case .q3KS, .q3KM, .q3KL: "3-bit · 质量损失明显"
        case .iq4XS: "4-bit · 体积小"
        case .q4KS: "4-bit · 略小略快"
        case .q4KM: "4-bit · 均衡之选"
        case .q5KS, .q5KM: "5-bit · 损失很低"
        case .q6K: "6-bit · 损失很低"
        case .q8: "8-bit · 接近无损"
        case .f16: "16-bit · 无损基线"
        }
    }

    var isDefault: Bool { self == .q4KM }
}

enum ModelQuantTier: String, CaseIterable, Identifiable, Sendable {
    case compact
    case balanced
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: "省空间"
        case .balanced: "均衡"
        case .high: "高精度"
        }
    }

    var detail: String {
        switch self {
        case .compact: "2–3-bit，占用最小，适合手机或空间紧张时"
        case .balanced: "4-bit，质量与体积的平衡点"
        case .high: "5-bit 及以上，质量优先，占用更大"
        }
    }
}

// MARK: - Files and runtime

struct ModelFile: Identifiable, Hashable, Sendable {
    var name: String
    var byteCount: Int64

    var id: String { name }
    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

enum ModelPromptStyle: String, Hashable, Sendable {
    case chatML
    case qwen4ReasoningOff
    case miniCPM5ReasoningOff
}

struct ModelSampling: Hashable, Sendable {
    var temperature: Double
    var topK: Int
    var topP: Double
    var minP: Double
    var presencePenalty: Double
    var repetitionPenalty: Double

    /// Deterministic decoding. Used by the small translation model.
    static let greedy = ModelSampling(
        temperature: 0,
        topK: 0,
        topP: 1,
        minP: 0,
        presencePenalty: 0,
        repetitionPenalty: 1
    )

    /// Qwen4's recommended non-thinking sampling.
    static let qwen4NonThinking = ModelSampling(
        temperature: 0.7,
        topK: 20,
        topP: 0.8,
        minP: 0,
        presencePenalty: 1.5,
        repetitionPenalty: 1
    )

    /// MiniCPM5-2B's recommended non-thinking sampling, with a small
    /// repetition penalty to reduce loops on long translation prompts.
    static let miniCPM5NonThinking = ModelSampling(
        temperature: 1.0,
        topK: 0,
        topP: 0.95,
        minP: 0,
        presencePenalty: 0,
        repetitionPenalty: 1.05
    )
}

struct ModelRuntime: Hashable, Sendable {
    var promptStyle: ModelPromptStyle
    var sampling: ModelSampling
    var lazyLoading: Bool
    var keepsEngramOnCPU: Bool

    static let chatMLGreedy = ModelRuntime(
        promptStyle: .chatML,
        sampling: .greedy,
        lazyLoading: false,
        keepsEngramOnCPU: false
    )

    static let qwen4 = ModelRuntime(
        promptStyle: .qwen4ReasoningOff,
        sampling: .qwen4NonThinking,
        lazyLoading: true,
        keepsEngramOnCPU: true
    )

    static let miniCPM5 = ModelRuntime(
        promptStyle: .miniCPM5ReasoningOff,
        sampling: .miniCPM5NonThinking,
        lazyLoading: false,
        keepsEngramOnCPU: false
    )
}

// MARK: - Variants and families

/// Static architecture facts used by the performance estimator. These are
/// deliberately separate from runtime measurements: they describe the model,
/// while calibration describes this device's actual throughput.
struct ModelArchitecture: Hashable, Sendable {
    var layerCount: Int
    /// Layers that keep a growing KV cache. Hybrid models only have a handful
    /// of full-attention layers; linear/recurrent layers keep constant state.
    var attentionLayers: Int
    var kvHeads: Int
    var headDim: Int
    var totalParametersB: Double
    var activeParametersB: Double
    var kvElementBytes: Int = 2

    var isMoE: Bool { activeParametersB < totalParametersB * 0.9 }
    var activeParameterShare: Double { activeParametersB / totalParametersB }

    /// FP16 K + V for one token across every full-attention layer.
    var kvBytesPerToken: Int {
        attentionLayers * kvHeads * headDim * 2 * kvElementBytes
    }
}

struct ModelVariant: Identifiable, Hashable, Sendable {
    var id: String
    var familyID: String
    var name: String
    var bits: Double
    var qualityNote: String
    var isDefault: Bool
    var recommendationRank: Int
    var files: [ModelFile]
    var requirement: ModelRequirement
    var runtime: ModelRuntime
    var architecture: ModelArchitecture? = nil

    var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.byteCount }
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var tier: ModelQuantTier {
        if bits <= 3 { return .compact }
        if bits <= 4 { return .balanced }
        return .high
    }

    var isMultiPart: Bool { files.count > 1 }

    var primaryFileName: String? { files.first?.name }

    var fileCountLabel: String? {
        isMultiPart ? "\(files.count) 个分片" : nil
    }

    func isMemoryTight(memoryGB: Int) -> Bool {
        guard requirement.minimumMemoryGB > 0 else { return false }
        return memoryGB >= requirement.minimumMemoryGB
            && memoryGB < requirement.recommendedMemoryGB
    }

    /// Evaluates platform, memory and (optionally) storage for this variant.
    func compatibility(memoryGB: Int,
                       availableStorageBytes: Int64,
                       requiresStorage: Bool) -> ModelCompatibility {
        guard requirement.platforms.contains(.current) else {
            return .unsupportedPlatform(requirement.platformLabel)
        }
        if requirement.minimumMemoryGB > 0, memoryGB < requirement.minimumMemoryGB {
            return .insufficientMemory(requiredGB: requirement.minimumMemoryGB,
                                       availableGB: memoryGB)
        }
        if requiresStorage {
            let required = totalBytes + ModelCatalog.downloadReserveBytes
            if availableStorageBytes > 0, availableStorageBytes < required {
                return .insufficientStorage(requiredBytes: required,
                                            availableBytes: availableStorageBytes)
            }
        }
        return .supported
    }
}

struct ModelFamily: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var shortName: String
    var publisher: String
    var parameterLabel: String
    var languageLabel: String
    var license: String
    var summary: String
    var notes: String
    var badge: String
    var sourceURL: URL?
    var downloadPageURL: URL?
    var repository: String?
    var isCustom: Bool
    var variants: [ModelVariant]
}

enum ModelCompatibility: Equatable, Sendable {
    case supported
    case unsupportedPlatform(String)
    case insufficientMemory(requiredGB: Int, availableGB: Int)
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)

    var isSupported: Bool { self == .supported }

    var badgeText: String {
        switch self {
        case .supported:
            "可用"
        case .unsupportedPlatform(let label):
            label == "macOS" ? "仅 macOS" : "仅 \(label)"
        case .insufficientMemory(let requiredGB, _):
            "需 \(requiredGB) GB 内存"
        case .insufficientStorage(_, _):
            "空间不足"
        }
    }

    var detailText: String {
        switch self {
        case .supported:
            return "当前设备可以运行这个版本。"
        case .unsupportedPlatform(let label):
            return "这个模型只提供 \(label) 版本；iPhone / iPad 无法运行。"
        case .insufficientMemory(let requiredGB, let availableGB):
            return "需要至少 \(requiredGB) GB 内存，本机为 \(availableGB) GB。请换用更低量化版本，或在内存更大的 Mac 上使用。"
        case .insufficientStorage(let requiredBytes, let availableBytes):
            let required = ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .file)
            let available = ByteCountFormatter.string(fromByteCount: max(0, availableBytes), countStyle: .file)
            let shortfall = ByteCountFormatter.string(fromByteCount: max(0, requiredBytes - availableBytes), countStyle: .file)
            return "下载需要约 \(required) 可用空间，本机只有 \(available)；还差 \(shortfall)。请先清理存储。"
        }
    }
}

// MARK: - Catalog

enum ModelCatalog {
    static let indexFamilyID = "index-translate-2b"
    static let miniCPMFamilyID = "minicpm5-2b"
    static let qwenFamilyID = "qwen4-35b-a3b"
    static let customFamilyID = "custom"

    static let defaultFamilyID = indexFamilyID

    static let downloadReserveBytes: Int64 = 512 * 1024 * 1024

    static let families: [ModelFamily] = [indexFamily, miniCPMFamily, qwenFamily]

    static let selectableFamilies: [ModelFamily] = families + [customFamily]

    static var defaultVariant: ModelVariant {
        indexFamily.variants.first(where: \.isDefault) ?? indexFamily.variants[0]
    }

    static func family(id: String) -> ModelFamily? {
        selectableFamilies.first { $0.id == id }
    }

    static func variant(id: String?) -> ModelVariant? {
        guard let id else { return nil }
        for family in families {
            if let match = family.variants.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    static func variant(primaryFileName: String) -> ModelVariant? {
        for family in families {
            if let match = family.variants.first(where: { $0.primaryFileName == primaryFileName }) {
                return match
            }
        }
        return nil
    }

    static func variant(containingFileName: String) -> ModelVariant? {
        for family in families {
            if let match = family.variants.first(where: { variant in
                variant.files.contains { $0.name == containingFileName }
            }) {
                return match
            }
        }
        return nil
    }

    /// The best locally runnable variant for a family. Storage is checked by
    /// the caller because an already-installed variant does not need more.
    static func recommendedVariant(for family: ModelFamily,
                                   memoryGB: Int) -> ModelVariant? {
        let candidates = family.variants.filter { variant in
            variant.compatibility(
                memoryGB: memoryGB,
                availableStorageBytes: 0,
                requiresStorage: false
            ).isSupported
        }
        let comfortable = candidates.filter { !$0.isMemoryTight(memoryGB: memoryGB) }
        return (comfortable.isEmpty ? candidates : comfortable).max { lhs, rhs in
            lhs.recommendationRank < rhs.recommendationRank
        }
    }

    // MARK: Index-Translate 2B

    static let indexFamily: ModelFamily = {
        let variants = ModelQuant.allCases.map { quant in
            ModelVariant(
                id: "\(indexFamilyID).\(quant.rawValue)",
                familyID: indexFamilyID,
                name: quant.rawValue,
                bits: quant.bits,
                qualityNote: quant.qualityNote,
                isDefault: quant.isDefault,
                recommendationRank: quant.isDefault ? 100 : 40,
                files: [
                    ModelFile(name: quant.fileName, byteCount: quant.expectedBytes)
                ],
                requirement: ModelRequirement(
                    platforms: Set(ModelPlatform.allCases),
                    minimumMemoryGB: 0,
                    recommendedMemoryGB: 0,
                    note: nil
                ),
                runtime: .chatMLGreedy,
                architecture: ModelArchitecture(
                    layerCount: 24,
                    attentionLayers: 6,
                    kvHeads: 2,
                    headDim: 256,
                    totalParametersB: 2,
                    activeParametersB: 2
                )
            )
        }

        return ModelFamily(
            id: indexFamilyID,
            name: "Index-Translate 2B",
            shortName: "Index 2B",
            publisher: "Bilibili Index",
            parameterLabel: "2B 参数",
            languageLabel: "150 种语言",
            license: "Apache 2.0",
            summary: "轻量多语言翻译模型，针对日文小说文体优化。iPhone、iPad、Mac 都能运行，是移动端的默认选择。",
            notes: "Q4_K_M 是质量与体积的平衡点；手机建议 Q2–Q4，桌面可选 Q5 以上。",
            badge: "轻量 · 全平台",
            sourceURL: URL(string: "https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF"),
            downloadPageURL: URL(string: "https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF"),
            repository: "IndexTeam/Index-Translate-2B-GGUF",
            isCustom: false,
            variants: variants
        )
    }()

    // MARK: MiniCPM5-2B

    static let miniCPMFamily: ModelFamily = {
        let variants: [ModelVariant] = [
            miniCPMVariant(
                name: "Q4_K_M",
                bits: 4,
                qualityNote: "4-bit · 体积小，均衡之选",
                recommendationRank: 100,
                fileName: "MiniCPM5-2B-Q4_K_M.gguf",
                byteCount: 1_561_318_368,
                minimumMemoryGB: 4,
                recommendedMemoryGB: 6
            ),
            miniCPMVariant(
                name: "Q8_0",
                bits: 8,
                qualityNote: "8-bit · 接近无损",
                recommendationRank: 60,
                fileName: "MiniCPM5-2B-Q8_0.gguf",
                byteCount: 2_679_710_688,
                minimumMemoryGB: 6,
                recommendedMemoryGB: 8
            ),
            miniCPMVariant(
                name: "F16",
                bits: 16,
                qualityNote: "16-bit · 无损基线",
                recommendationRank: 40,
                fileName: "MiniCPM5-2B-F16.gguf",
                byteCount: 5_039_006_688,
                minimumMemoryGB: 8,
                recommendedMemoryGB: 12
            )
        ]

        return ModelFamily(
            id: miniCPMFamilyID,
            name: "MiniCPM5 2B",
            shortName: "MiniCPM5",
            publisher: "OpenBMB",
            parameterLabel: "2.5B 参数",
            languageLabel: "中 / 英",
            license: "Apache 2.0",
            summary: "面向端侧的中英双语通用模型，长上下文、指令遵循和工具调用能力突出；翻译依赖提示词约束，适合想要更通用能力的用户。",
            notes: "Q4_K_M 1.56 GB，Q8_0 2.68 GB，F16 5.04 GB；iPhone、iPad、Mac 均可运行。原生上下文 131K，本机翻译建议 8192–16384。默认推荐 Q4_K_M。",
            badge: "通用 · 全平台",
            sourceURL: URL(string: "https://huggingface.co/openbmb/MiniCPM5-2B"),
            downloadPageURL: URL(string: "https://huggingface.co/openbmb/MiniCPM5-2B-GGUF"),
            repository: "openbmb/MiniCPM5-2B-GGUF",
            isCustom: false,
            variants: variants
        )
    }()

    // MARK: Qwen4-35B-A3B

    static let qwenFamily: ModelFamily = {
        let variants: [ModelVariant] = [
            qwenVariant(
                name: "Q2_K",
                bits: 2,
                qualityNote: "2-bit · 内存占用最低，质量损失可见",
                recommendationRank: 90,
                files: [
                    ("Qwen4-35B-A3B-Q2_K-00001-of-00003.gguf", 10_948_256),
                    ("Qwen4-35B-A3B-Q2_K-00002-of-00003.gguf", 23_459_811_904),
                    ("Qwen4-35B-A3B-Q2_K-00003-of-00003.gguf", 4_393_913_760)
                ],
                minimumMemoryGB: 32,
                recommendedMemoryGB: 48
            ),
            qwenVariant(
                name: "Q4_K_M",
                bits: 4,
                qualityNote: "4-bit · 质量与体积均衡",
                recommendationRank: 100,
                files: [
                    ("Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf", 10_948_032),
                    ("Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf", 27_989_660_224),
                    ("Qwen4-35B-A3B-Q4_K_M-00003-of-00003.gguf", 4_897_230_240)
                ],
                minimumMemoryGB: 48,
                recommendedMemoryGB: 64
            ),
            qwenVariant(
                name: "Q8_0",
                bits: 8,
                qualityNote: "8-bit · 接近无损，磁盘与内存开销大",
                recommendationRank: 50,
                files: [
                    ("Qwen4-35B-A3B-Q8_0-00001-of-00003.gguf", 10_948_032),
                    ("Qwen4-35B-A3B-Q8_0-00002-of-00003.gguf", 42_619_392_576),
                    ("Qwen4-35B-A3B-Q8_0-00003-of-00003.gguf", 6_373_625_248)
                ],
                minimumMemoryGB: 64,
                recommendedMemoryGB: 96
            )
        ]

        return ModelFamily(
            id: qwenFamilyID,
            name: "Qwen4 35B A3B",
            shortName: "Qwen4 35B",
            publisher: "Qwen · Alibaba",
            parameterLabel: "35B 总参 / 3B 激活",
            languageLabel: "多语言",
            license: "Apache 2.0",
            summary: "Qwen4 稀疏 MoE 通用模型，长上下文和多语言表达更自然；体积与内存开销远高于 2B 模型。",
            notes: "仅 macOS。Q2_K 需 32 GB 内存，Q4_K_M 需 48 GB，Q8_0 需 64 GB；建议内存分别为 48 / 64 / 96 GB。首次加载会从磁盘读取大量权重，可能需要数分钟。",
            badge: "大型 · 仅 macOS",
            sourceURL: URL(string: "https://huggingface.co/Qwen/Qwen4-35B-A3B"),
            downloadPageURL: URL(string: "https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF"),
            repository: "ggml-org/Qwen4-35B-A3B-GGUF",
            isCustom: false,
            variants: variants
        )
    }()

    static let customFamily = ModelFamily(
        id: customFamilyID,
        name: "本地导入",
        shortName: "本地",
        publisher: "自定义",
        parameterLabel: "GGUF",
        languageLabel: "取决于模型",
        license: "取决于模型",
        summary: "使用你已经拥有的 GGUF 文件。适合实验新模型，或使用与电脑上其他工具共享的权重。",
        notes: "支持单文件 GGUF。多分片模型请把全部 00001-of-0000N 分片放进模型文件夹，再点刷新。模型必须能被 llama.cpp 加载。",
        badge: "自定义",
        sourceURL: nil,
        downloadPageURL: URL(string: "https://github.com/ggml-org/llama.cpp"),
        repository: nil,
        isCustom: true,
        variants: []
    )

    private static func miniCPMVariant(
        name: String,
        bits: Double,
        qualityNote: String,
        recommendationRank: Int,
        fileName: String,
        byteCount: Int64,
        minimumMemoryGB: Int,
        recommendedMemoryGB: Int
    ) -> ModelVariant {
        ModelVariant(
            id: "\(miniCPMFamilyID).\(name)",
            familyID: miniCPMFamilyID,
            name: name,
            bits: bits,
            qualityNote: qualityNote,
            isDefault: name == "Q4_K_M",
            recommendationRank: recommendationRank,
            files: [ModelFile(name: fileName, byteCount: byteCount)],
            requirement: ModelRequirement(
                platforms: Set(ModelPlatform.allCases),
                minimumMemoryGB: minimumMemoryGB,
                recommendedMemoryGB: recommendedMemoryGB,
                note: "需要 \(minimumMemoryGB) GB 以上内存"
            ),
            runtime: .miniCPM5,
            architecture: ModelArchitecture(
                layerCount: 42,
                attentionLayers: 42,
                kvHeads: 2,
                headDim: 128,
                totalParametersB: 2.5,
                activeParametersB: 2.5
            )
        )
    }

    private static func qwenVariant(
        name: String,
        bits: Double,
        qualityNote: String,
        recommendationRank: Int,
        files: [(String, Int64)],
        minimumMemoryGB: Int,
        recommendedMemoryGB: Int
    ) -> ModelVariant {
        ModelVariant(
            id: "\(qwenFamilyID).\(name)",
            familyID: qwenFamilyID,
            name: name,
            bits: bits,
            qualityNote: qualityNote,
            isDefault: name == "Q4_K_M",
            recommendationRank: recommendationRank,
            files: files.map { ModelFile(name: $0.0, byteCount: $0.1) },
            requirement: ModelRequirement(
                platforms: [.macOS],
                minimumMemoryGB: minimumMemoryGB,
                recommendedMemoryGB: recommendedMemoryGB,
                note: "需要 macOS 与 \(minimumMemoryGB) GB 以上内存"
            ),
            runtime: .qwen4,
            architecture: ModelArchitecture(
                layerCount: 40,
                attentionLayers: 10,
                kvHeads: 2,
                headDim: 256,
                totalParametersB: 35,
                activeParametersB: 3
            )
        )
    }
}
