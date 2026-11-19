import Foundation

/// A cheap, synchronous snapshot used to choose safe defaults for this device.
/// It deliberately avoids benchmarks: CPU topology, memory and the volume's
/// free space are enough to pick conservative inference and cache budgets.
struct DeviceAssessment: Sendable {
    enum PerformanceTier: String, Sendable {
        case constrained
        case balanced
        case high

        var label: String {
            switch self {
            case .constrained: "轻量"
            case .balanced: "均衡"
            case .high: "高性能"
            }
        }
    }

    static let modelDownloadBytes: Int64 = ModelQuant.q4KM.expectedBytes
    static let downloadHeadroomBytes: Int64 = 256 * 1024 * 1024

    let performanceTier: PerformanceTier
    let memoryGB: Int
    let totalCores: Int
    let performanceCores: Int
    let efficiencyCores: Int
    let availableStorageBytes: Int64
    let totalStorageBytes: Int64
    let recommendedContextLength: Int
    let recommendedCacheLimitMB: Int
    let isThermallyConstrained: Bool
    let isLowPowerMode: Bool

    var canDownloadModel: Bool {
        availableStorageBytes > Self.modelDownloadBytes + Self.downloadHeadroomBytes
    }

    var storageShortfallBytes: Int64 {
        max(0, Self.modelDownloadBytes + Self.downloadHeadroomBytes - availableStorageBytes)
    }

    var summary: String {
        "\(performanceTier.label) · \(memoryGB) GB 内存 · \(totalCores) 核"
    }

    static func current(storageURL: URL = AppFiles.supportRoot) -> DeviceAssessment {
        let capability = DeviceCapability.current
        let tier: PerformanceTier
        if capability.isSimulator {
            tier = .balanced
        } else if capability.memoryGB >= 12, capability.totalCores >= 8 {
            tier = .high
        } else if capability.memoryGB >= 6, capability.totalCores >= 6 {
            tier = .balanced
        } else {
            tier = .constrained
        }

        let values = try? storageURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey,
        ])
        let available = values?.volumeAvailableCapacityForImportantUsage
            ?? Int64(values?.volumeAvailableCapacity ?? 0)
        let total = Int64(values?.volumeTotalCapacity ?? 0)

        let context: Int
        switch tier {
        case .constrained: context = 4_096
        case .balanced: context = 8_192
        case .high: context = 16_384
        }

        let cacheMB: Int
        if available >= 8 * 1024 * 1024 * 1024 {
            cacheMB = 512
        } else if available >= 3 * 1024 * 1024 * 1024 {
            cacheMB = 256
        } else {
            cacheMB = 128
        }

        return DeviceAssessment(
            performanceTier: tier,
            memoryGB: capability.memoryGB,
            totalCores: capability.totalCores,
            performanceCores: capability.performanceCores,
            efficiencyCores: capability.efficiencyCores,
            availableStorageBytes: max(0, available),
            totalStorageBytes: max(0, total),
            recommendedContextLength: context,
            recommendedCacheLimitMB: cacheMB,
            isThermallyConstrained: ProcessInfo.processInfo.thermalState != .nominal,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}
