import Foundation

/// A committed reference run, compared against later runs on the same major macOS version.
struct Baseline: Codable {
    var macOS: String
    var engine: String
    var cases: [String: Score]

    /// Only an absent reference is a normal first run. A damaged one must be visible to the caller.
    static func read(from url: URL, engine: String, major: Int) throws -> Baseline? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let baseline = try JSONDecoder().decode(Baseline.self, from: data)
        let version = baseline.macOS.split(separator: ".", omittingEmptySubsequences: false)
        guard baseline.engine == engine, let first = version.first, Int(first) == major,
              version.allSatisfy({ UInt($0) != nil }) else {
            throw BenchError("Expected \(engine) on macOS \(major), found \(baseline.engine) on macOS \(baseline.macOS).")
        }
        guard !baseline.cases.isEmpty else { throw BenchError("The baseline contains no scores.") }
        for (id, score) in baseline.cases {
            guard !id.isEmpty, score.cerContent >= 0, score.cerRaw >= 0, (0...1).contains(score.lineOrder),
                  (0...1).contains(score.indentation ?? 0), (0...1).contains(score.tableCells ?? 0),
                  (score.tableShape == nil) == (score.tableCells == nil) else {
                throw BenchError("Invalid baseline score for \(id).")
            }
        }
        return baseline
    }

    static func record(_ run: EngineRun, macOS: String, replacing previous: Baseline?, to url: URL, encoder: JSONEncoder) throws {
        let failed = run.cases.filter { $0.score == nil || $0.error != nil }.map(\.id)
        guard !run.cases.isEmpty, failed.isEmpty else {
            throw BenchError("Cannot record an incomplete run. Failed cases: \(failed.joined(separator: ", ")).")
        }
        var scores: [String: Score] = [:]
        for item in run.cases { scores[item.id] = item.score }
        if let previous {
            let lost = Set(previous.cases.keys).subtracting(scores.keys)
            guard lost.isEmpty else {
                throw BenchError("Refusing to drop baseline cases: \(lost.sorted().joined(separator: ", ")).")
            }
        }
        let baseline = Baseline(macOS: macOS, engine: run.engine, cases: scores)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(baseline).write(to: url, options: .atomic)
    }
}
