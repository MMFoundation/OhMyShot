import Foundation

/// Evaluation of a finished recording's actual file size against the user's configured target size limit.
public struct RecordingSizeReport: Equatable, Sendable {
    public let actualBytes: Int
    public let targetBytes: Int

    public init(actualBytes: Int, targetBytes: Int) {
        self.actualBytes = max(0, actualBytes)
        self.targetBytes = max(1, targetBytes)
    }

    /// Measure the file being delivered. A render may replace the file at this path, so read fresh attributes
    /// instead of a cached URL resource value or the size reported by the original writer.
    public static func measuring(_ file: URL, targetBytes: Int) -> Self? {
        guard targetBytes > 0,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)),
              attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? NSNumber else { return nil }
        return Self(actualBytes: size.intValue, targetBytes: targetBytes)
    }

    /// Whether the final file size stayed at or under the target limit.
    public var metTarget: Bool {
        actualBytes <= targetBytes
    }

    /// How many bytes over the target limit (0 when within target).
    public var overageBytes: Int {
        max(0, actualBytes - targetBytes)
    }

    /// Human-readable file size strings using macOS file-size formatting (1000-based MB, matching Finder & upload forms).
    public var actualText: String {
        RecordingSizeTarget.formatBytes(actualBytes)
    }

    public var targetText: String {
        RecordingSizeTarget.formatBytes(targetBytes)
    }

    public var overageText: String {
        RecordingSizeTarget.formatBytes(overageBytes)
    }

    /// Full sentence for notices and VoiceOver announcements.
    public var summary: String {
        if metTarget {
            return String(localized: "Recording size: \(actualText) — met \(targetText) target", bundle: .module)
        }
        return String(localized: "Recording size: \(actualText) — \(overageText) over \(targetText) target", bundle: .module)
    }

    /// Compact label for Quick Access card badges.
    public var badgeText: String {
        if metTarget {
            return String(localized: "\(actualText) · Met \(targetText)", bundle: .module)
        }
        return String(localized: "\(actualText) · Over \(targetText)", bundle: .module)
    }
}

/// Constants and calculations for optional video recording file-size limits and testing.
public enum RecordingSizeTarget {
    /// Preset target sizes in megabytes (0 = Off). Common upload caps: Discord 8/10/25 MB, GitHub 10 MB, Email 25 MB.
    public static let presetsMB = [0, 8, 10, 25, 50, 100]
    public static let maxCustomMB = 10_000

    /// Bytes for a target in decimal megabytes (matching Finder and upload form limits like 10 MB = 10,000,000 bytes).
    public static func bytes(forMB megabytes: Int) -> Int {
        max(0, megabytes) * 1_000_000
    }

    /// Clamps any stored or typed target size in MB to a valid non-negative integer.
    public static func clampedMB(_ megabytes: Int) -> Int {
        min(max(megabytes, 0), maxCustomMB)
    }

    /// Threshold at which auto-stop triggers during live fragmented recording, reserving a small headroom (3% or at
    /// least 200 KB, capped at 2 MB) for finishing the MP4 index (`moov` atom) and final fragment flush.
    public static func autoStopThresholdBytes(forTargetBytes targetBytes: Int) -> Int {
        guard targetBytes > 0 else { return 0 }
        let margin = min(max(targetBytes * 3 / 100, 200_000), 2_000_000)
        return max(targetBytes / 2, targetBytes - margin)
    }

    /// Formats a byte count cleanly with decimal file units (e.g. "6.4 MB", "10 MB").
    public static func formatBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = bytes < 1_000 ? [.useBytes] : [.useKB, .useMB, .useGB]
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    /// Formats a whole-megabyte target concisely (e.g. "10 MB", "1 GB").
    public static func formatTargetMB(_ megabytes: Int) -> String {
        formatBytes(bytes(forMB: megabytes))
    }
}
