import Foundation
import Darwin

/// A snapshot of the current machine's CPU topology and memory. The policy
/// uses this instead of assuming every device is an 8-core desktop.
struct DeviceCapability: Sendable {
    let performanceCores: Int
    let efficiencyCores: Int
    let totalCores: Int
    let memoryGB: Int
    let isSimulator: Bool

    static let current = DeviceCapability()

    private init() {
        let fallback = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let total = Self.sysctlInt("hw.logicalcpu") ?? fallback
        let performance = Self.sysctlInt("hw.perflevel0.logicalcpu")
            ?? max(2, total)
        let efficiency = Self.sysctlInt("hw.perflevel1.logicalcpu")
            ?? max(0, total - performance)

        self.totalCores = max(2, total)
        self.performanceCores = max(2, min(performance, self.totalCores))
        self.efficiencyCores = max(0, min(efficiency, self.totalCores - self.performanceCores))
        self.memoryGB = max(1, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
        #if targetEnvironment(simulator)
        self.isSimulator = true
        #else
        self.isSimulator = false
        #endif
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else {
            return nil
        }
        return Int(value)
    }
}

/// The amount of parallelism and the thermal pause for one inference session.
struct InferenceBudget: Sendable {
    var generationThreads: Int32
    var batchThreads: Int32
    var batchSize: Int32
    var cooldown: Duration

    var summary: String {
        "生成 \(generationThreads) 线程 / 预处理 \(batchThreads) 线程 · batch \(batchSize)"
    }
}

enum InferencePolicy {
    /// Chooses a budget from the device topology plus the live thermal /
    /// Low Power state. Prompt processing gets every available core; token
    /// generation also spreads across the machine unless macOS reports
    /// thermal pressure or the user enabled Low Power Mode.
    static func currentBudget(
        capability: DeviceCapability = .current,
        thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> InferenceBudget {
        // Keep one logical core for the UI, audio, and the rest of the app.
        // The simulator shares the host CPU and has no Metal backend, so it
        // deliberately gets a smaller slice instead of heating the whole Mac.
        let all = max(2, capability.totalCores - 1)
        let workers = capability.isSimulator ? min(6, all) : all
        let performance = max(2, min(capability.performanceCores, workers))
        let baseBatch = !capability.isSimulator && capability.totalCores >= 10 && capability.memoryGB >= 16 ? 512 : 256

        switch thermal {
        case .critical:
            return InferenceBudget(
                generationThreads: Int32(max(2, performance / 2)),
                batchThreads: 2,
                batchSize: 128,
                cooldown: .milliseconds(1_200)
            )
        case .serious:
            return InferenceBudget(
                generationThreads: Int32(max(2, performance - 1)),
                batchThreads: Int32(performance),
                batchSize: Int32(min(baseBatch, 256)),
                cooldown: .milliseconds(600)
            )
        default:
            if lowPowerMode {
                return InferenceBudget(
                    generationThreads: Int32(performance),
                    batchThreads: Int32(workers),
                    batchSize: Int32(min(baseBatch, 256)),
                    cooldown: .milliseconds(200)
                )
            }
            return InferenceBudget(
                generationThreads: Int32(workers),
                batchThreads: Int32(workers),
                batchSize: Int32(baseBatch),
                cooldown: .zero
            )
        }
    }
}
