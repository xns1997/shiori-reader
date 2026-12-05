import Foundation
import Metal
import Observation
import os

// MARK: - Samples

/// One measured `LlamaRunner` completion. Token counts and timings come from
/// llama.cpp itself; this is the calibration input, not a UI estimate.
struct GenerationPerformanceSample: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var variantID: String
    var familyID: String
    var contextLength: Int
    var promptTokens: Int
    var outputTokens: Int
    var prefillSeconds: Double
    var decodeSeconds: Double
    var loadSeconds: Double
    var chipName: String
    var createdAt: Date

    var prefillTokensPerSecond: Double {
        guard prefillSeconds > 0 else { return 0 }
        return Double(promptTokens) / prefillSeconds
    }

    var decodeTokensPerSecond: Double {
        guard decodeSeconds > 0 else { return 0 }
        return Double(outputTokens) / decodeSeconds
    }
}

/// One completed chapter translation, used to calibrate the per-chapter
/// estimate without assuming a fixed chapter length.
struct ChapterPerformanceSample: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var variantID: String
    var familyID: String
    var sourceCharacters: Int
    var seconds: Double
    var contextLength: Int
    var chipName: String
    var createdAt: Date
}

// MARK: - Store

@MainActor
@Observable
final class PerformanceStore {
    static let shared = PerformanceStore()

    private(set) var generationSamples: [GenerationPerformanceSample] = []
    private(set) var chapterSamples: [ChapterPerformanceSample] = []

    private let fileURL = AppFiles.performanceSamples
    private let logger = Logger(subsystem: "app.shiori.narou", category: "performance")
    private let maxGenerationSamples = 300
    private let maxChapterSamples = 120

    private init() {
        load()
    }

    func record(_ sample: GenerationPerformanceSample) {
        guard sample.promptTokens > 0,
              sample.outputTokens > 0,
              sample.decodeSeconds > 0 else { return }
        generationSamples.append(sample)
        if generationSamples.count > maxGenerationSamples {
            generationSamples.removeFirst(generationSamples.count - maxGenerationSamples)
        }
        save()
    }

    func recordChapter(_ sample: ChapterPerformanceSample) {
        guard sample.sourceCharacters > 0, sample.seconds > 0 else { return }
        chapterSamples.append(sample)
        if chapterSamples.count > maxChapterSamples {
            chapterSamples.removeFirst(chapterSamples.count - maxChapterSamples)
        }
        save()
    }

    func clear() {
        generationSamples.removeAll()
        chapterSamples.removeAll()
        save()
    }

    private struct Payload: Codable {
        var version = 1
        var generation: [GenerationPerformanceSample] = []
        var chapters: [ChapterPerformanceSample] = []
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            generationSamples = payload.generation
            chapterSamples = payload.chapters
        } catch {
            logger.error("Performance samples could not be decoded: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func save() {
        let payload = Payload(generation: generationSamples, chapters: chapterSamples)
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Performance samples could not be saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Device profile

/// Device-level fallback used only when no model on this machine has been
/// measured yet. Once a generation sample exists, calibration takes over.
struct DevicePerformanceProfile: Sendable {
    var chipName: String
    var tier: DeviceAssessment.PerformanceTier
    var isSimulator: Bool
    var storageReadGBPerSecond: Double
    var referenceDecodeTokensPerSecond: Double

    static var current: DevicePerformanceProfile {
        let capability = DeviceCapability.current
        let tier: DeviceAssessment.PerformanceTier
        if capability.isSimulator {
            tier = .balanced
        } else if capability.memoryGB >= 12, capability.totalCores >= 8 {
            tier = .high
        } else if capability.memoryGB >= 6, capability.totalCores >= 6 {
            tier = .balanced
        } else {
            tier = .constrained
        }

        let storage: Double
        let decode: Double
        switch tier {
        case .high:
            storage = 2.5
            decode = 90
        case .balanced:
            storage = 1.8
            decode = 45
        case .constrained:
            storage = 1.2
            decode = 20
        }

        return DevicePerformanceProfile(
            chipName: MTLCreateSystemDefaultDevice()?.name ?? "Unknown GPU",
            tier: tier,
            isSimulator: capability.isSimulator,
            storageReadGBPerSecond: capability.isSimulator ? 1.0 : storage,
            referenceDecodeTokensPerSecond: capability.isSimulator ? 45 : decode
        )
    }
}

// MARK: - Estimate

enum PerformanceConfidence: String, Codable, Sendable {
    case measured
    case family
    case estimated

    var label: String {
        switch self {
        case .measured: "本机实测"
        case .family: "同族校准"
        case .estimated: "规格估算"
        }
    }

    var isMeasured: Bool { self == .measured }
}

struct PerformanceEstimate: Sendable, Equatable {
    var weightBytes: Int64
    var kvCacheBytes: Int64
    var runtimeBytes: Int64
    var peakMemoryBytes: Int64
    var headroomBytes: Int64

    var loadSeconds: Double
    var prefillTokensPerSecond: Double
    var decodeTokensPerSecond: Double
    var chapterSeconds: Double

    var decodeRange: ClosedRange<Double>
    var chapterRange: ClosedRange<Double>
    var confidence: PerformanceConfidence
    var generationSampleCount: Int
    var chapterSampleCount: Int
    var basis: String

    var memoryLabel: String { "~\(Self.bytesLabel(peakMemoryBytes))" }
    var kvLabel: String { "~\(Self.bytesLabel(kvCacheBytes))" }
    var loadLabel: String { "~\(Self.secondsLabel(loadSeconds))" }
    var decodeLabel: String { "~\(Int(decodeTokensPerSecond.rounded())) tok/s" }
    var chapterLabel: String { "~\(Self.minutesLabel(chapterSeconds))" }
    var decodeRangeLabel: String {
        "\(Int(decodeRange.lowerBound.rounded()))–\(Int(decodeRange.upperBound.rounded())) tok/s"
    }
    var chapterRangeLabel: String {
        "\(Self.minutesLabel(chapterRange.lowerBound))–\(Self.minutesLabel(chapterRange.upperBound))"
    }
    var isMemoryTight: Bool { headroomBytes < 0 }

    private static func bytesLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private static func secondsLabel(_ seconds: Double) -> String {
        if seconds < 10 {
            return String(format: "%.1f 秒", seconds)
        }
        return "\(Int(seconds.rounded())) 秒"
    }

    private static func minutesLabel(_ seconds: Double) -> String {
        if seconds < 60 {
            return "\(Int(max(1, seconds.rounded()))) 秒"
        }
        return String(format: "%.1f 分钟", seconds / 60)
    }
}

@MainActor
enum PerformanceEstimator {
    /// The UI estimate assumes a typical Narou chapter. Actual chapter samples
    /// replace this assumption as soon as they exist.
    static let chapterSourceCharacters = 4_000.0
    private static let chapterCalls = 6.0
    private static let pipelineFactor = 1.6

    static func estimate(variant: ModelVariant,
                         contextLength: Int,
                         device: DeviceAssessment,
                         profile: DevicePerformanceProfile = .current,
                         store: PerformanceStore = .shared) -> PerformanceEstimate {
        let weightBytes = variant.totalBytes
        let activeBytes = activeWeightBytes(for: variant)
        let architecture = variant.architecture

        let chip = profile.chipName
        let exact = store.generationSamples.filter {
            $0.variantID == variant.id && $0.chipName == chip && $0.outputTokens >= 8
        }
        let family = store.generationSamples.filter {
            $0.familyID == variant.familyID && $0.chipName == chip && $0.outputTokens >= 8
        }

        let decode: Double
        let prefill: Double
        let confidence: PerformanceConfidence
        let sampleCount: Int
        let basis: String

        if exact.count >= 2 {
            decode = median(exact.map(\.decodeTokensPerSecond))
            prefill = median(exact.map(\.prefillTokensPerSecond))
            confidence = .measured
            sampleCount = exact.count
            basis = "本机 \(exact.count) 次生成实测"
        } else if !family.isEmpty {
            let throughputs = family.compactMap { sample -> Double? in
                guard let source = ModelCatalog.variant(id: sample.variantID) else { return nil }
                let sourceActive = activeWeightBytes(for: source)
                guard sourceActive > 0 else { return nil }
                return sample.decodeTokensPerSecond * sourceActive
            }
            let prefillScale = family.compactMap { sample -> Double? in
                guard let source = ModelCatalog.variant(id: sample.variantID),
                      let sourceArch = source.architecture,
                      let targetArch = architecture,
                      targetArch.activeParametersB > 0 else { return nil }
                return sample.prefillTokensPerSecond
                    * (sourceArch.activeParametersB / targetArch.activeParametersB)
            }
            decode = throughputs.isEmpty
                ? fallbackDecode(activeBytes: activeBytes, variant: variant, profile: profile)
                : max(1, median(throughputs) / max(1, activeBytes))
            prefill = prefillScale.isEmpty
                ? fallbackPrefill(decode: decode)
                : max(1_000, median(prefillScale))
            confidence = exact.isEmpty ? .family : .measured
            sampleCount = exact.isEmpty ? family.count : exact.count
            basis = exact.isEmpty
                ? "同家族 \(family.count) 次实测缩放"
                : "本机 \(exact.count) 次生成实测"
        } else {
            decode = fallbackDecode(activeBytes: activeBytes, variant: variant, profile: profile)
            prefill = fallbackPrefill(decode: decode)
            confidence = .estimated
            sampleCount = 0
            basis = "设备档位规格估算"
        }

        let chapterExact = store.chapterSamples.filter {
            $0.variantID == variant.id && $0.chipName == chip
        }
        let chapterFamily = store.chapterSamples.filter {
            $0.familyID == variant.familyID && $0.chipName == chip
        }
        let chapter: Double
        let chapterSamples: Int
        let finalConfidence: PerformanceConfidence
        let finalBasis: String

        if chapterExact.count >= 2 {
            chapter = median(chapterExact.map { normalizedChapterSeconds($0) })
            chapterSamples = chapterExact.count
            finalConfidence = confidence == .measured ? .measured : confidence
            finalBasis = "本机 \(chapterExact.count) 章实测"
        } else if !chapterFamily.isEmpty {
            let sourceDecode = median(chapterFamily.compactMap { sample -> Double? in
                guard let source = ModelCatalog.variant(id: sample.variantID) else { return nil }
                return store.generationSamples
                    .filter { $0.variantID == source.id && $0.outputTokens >= 8 }
                    .map(\.decodeTokensPerSecond)
                    .median
            })
            let scale = sourceDecode > 0 ? sourceDecode / max(1, decode) : 1
            chapter = max(1, median(chapterFamily.map { normalizedChapterSeconds($0) }) * scale)
            chapterSamples = chapterFamily.count
            finalConfidence = confidence
            finalBasis = "\(basis)；章节按同族实测缩放"
        } else {
            let promptTokens = chapterSourceCharacters * 0.55 + chapterCalls * 480
            let outputTokens = chapterSourceCharacters * 0.95
            let perChapter = promptTokens / max(1, prefill)
                + outputTokens / max(1, decode)
                + chapterCalls * 0.15
            chapter = max(1, perChapter * pipelineFactor)
            chapterSamples = 0
            finalConfidence = confidence
            finalBasis = "\(basis)；每章按 \(Int(chapterSourceCharacters)) 字、6 次调用估算"
        }

        let kvBytes = Int64(architecture?.kvBytesPerToken ?? Int(weightBytes / 10)) * Int64(max(256, contextLength))
        let runtimeBytes = min(
            2 * 1_073_741_824,
            max(384 * 1_048_576, weightBytes / 16 + 256 * 1_048_576)
        )
        let peak = weightBytes + kvBytes + runtimeBytes
        let headroom = Int64(device.memoryGB) * 1_073_741_824 - peak - 536_870_912
        let load = Double(weightBytes)
            / (max(0.1, profile.storageReadGBPerSecond) * 1_000_000_000)
        let loadSeconds = load * (variant.runtime.lazyLoading ? 6.0 : 1.0) + 0.4

        let decodeMargin: Double
        let chapterMargin: Double
        switch finalConfidence {
        case .measured:
            decodeMargin = 0.20
            chapterMargin = 0.25
        case .family:
            decodeMargin = 0.35
            chapterMargin = 0.35
        case .estimated:
            decodeMargin = 0.50
            chapterMargin = 0.45
        }

        return PerformanceEstimate(
            weightBytes: weightBytes,
            kvCacheBytes: kvBytes,
            runtimeBytes: runtimeBytes,
            peakMemoryBytes: peak,
            headroomBytes: headroom,
            loadSeconds: loadSeconds,
            prefillTokensPerSecond: prefill,
            decodeTokensPerSecond: decode,
            chapterSeconds: chapter,
            decodeRange: max(1, decode * (1 - decodeMargin))...max(1, decode * (1 + decodeMargin)),
            chapterRange: max(1, chapter * (1 - chapterMargin))...max(1, chapter * (1 + chapterMargin)),
            confidence: finalConfidence,
            generationSampleCount: sampleCount,
            chapterSampleCount: chapterSamples,
            basis: finalBasis
        )
    }

    static func activeWeightBytes(for variant: ModelVariant) -> Double {
        guard let architecture = variant.architecture else {
            return Double(variant.totalBytes)
        }
        return Double(variant.totalBytes) * architecture.activeParameterShare
    }

    private static func fallbackDecode(activeBytes: Double,
                                       variant: ModelVariant,
                                       profile: DevicePerformanceProfile) -> Double {
        let referenceBytes = 1.31 * 1_000_000_000.0
        let moePenalty = variant.architecture?.isMoE == true ? 0.65 : 1.0
        return max(1, profile.referenceDecodeTokensPerSecond
            * (referenceBytes / max(1, activeBytes))
            * moePenalty)
    }

    private static func fallbackPrefill(decode: Double) -> Double {
        min(12_000, max(2_500, decode * 80))
    }

    private static func normalizedChapterSeconds(_ sample: ChapterPerformanceSample) -> Double {
        sample.seconds * chapterSourceCharacters / Double(max(1, sample.sourceCharacters))
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}

private extension Array where Element == Double {
    var median: Double {
        guard !isEmpty else { return 0 }
        let sorted = self.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}
