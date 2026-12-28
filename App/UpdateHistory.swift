import Foundation

/// Local reminder decisions are tied to the offered build. Continue to respect
/// decisions from releases that only stored the marketing version.
struct UpdateHistory {
    let defaults: UserDefaults?
    private let pending = "updates.pending"
    private let skippedVersion = "updates.skippedVersion"
    private let skippedBuild = "updates.skippedBuild"

    func restore(installedBuild: String) -> String? {
        guard let record = defaults?.dictionary(forKey: pending),
              let build = record["build"] as? String, let version = record["version"] as? String,
              build.compare(installedBuild, options: .numeric) == .orderedDescending,
              !isSkipped(version: version, build: build) else {
            clear()
            return nil
        }
        return version
    }

    func remember(version: String, build: String) {
        defaults?.set(["build": build, "version": version], forKey: pending)
    }

    func clear() {
        defaults?.removeObject(forKey: pending)
    }

    func isSkipped(version: String, build: String) -> Bool {
        guard defaults?.string(forKey: skippedVersion) == version else { return false }
        guard let previous = defaults?.string(forKey: skippedBuild) else { return true }
        return previous == build
    }

    func skip(version: String, build: String) {
        defaults?.set(version, forKey: skippedVersion)
        defaults?.set(build, forKey: skippedBuild)
        clear()
    }

    func remindTomorrow(version: String, build: String, now: Date = .now) {
        defaults?.set(now, forKey: "updates.reminded." + version)
        defaults?.set(build, forKey: "updates.remindedBuild." + version)
    }

    func isDue(version: String, build: String, now: Date = .now) -> Bool {
        if isSkipped(version: version, build: build) { return false }
        if let previous = defaults?.string(forKey: "updates.remindedBuild." + version), previous != build { return true }
        guard let last = defaults?.object(forKey: "updates.reminded." + version) as? Date else { return true }
        return now.timeIntervalSince(last) >= 24 * 60 * 60
    }
}
