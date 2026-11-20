import CryptoKit
import Foundation

enum CachePolicy {
    static let limitMBKey = "cache.automaticLimitMB"
    static var defaultLimitMB: Int {
        DeviceAssessment.current().recommendedCacheLimitMB
    }
    static let allowedLimits = [128, 256, 512]

    static var limitMB: Int {
        let stored = UserDefaults.standard.integer(forKey: limitMBKey)
        return allowedLimits.contains(stored) ? stored : defaultLimitMB
    }

    static var limitBytes: Int64 {
        Int64(limitMB) * 1024 * 1024
    }
}

enum CacheDigest {
    static func text(_ text: String) -> String {
        digest(Data(text.utf8))
    }

    static func glossary(_ map: [String: String]) -> String {
        let canonical = map.keys.sorted()
            .map { "\($0)\u{1F}\(map[$0] ?? "")" }
            .joined(separator: "\u{1E}")
        return text(canonical)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension ChapterTranslation {
    /// Legacy entries (no digests) are treated as stale if their recorded
    /// glossary snapshot differs from the current merged glossary. Entries
    /// produced by an older agent version are always stale: prompt or parsing
    /// fixes must invalidate the translations they could have poisoned.
    func isStale(sourceText: String, glossary: [String: String]) -> Bool {
        if (agentVersion ?? 0) < TranslationPlanner.currentAgentVersion {
            return true
        }
        if let sourceDigest, sourceDigest != CacheDigest.text(sourceText) {
            return true
        }
        if let glossaryDigest {
            return glossaryDigest != CacheDigest.glossary(glossary)
        }
        return glossarySnapshot != glossary
    }
}
