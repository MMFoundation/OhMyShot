import Foundation

/// One engine on one case.
struct CaseRun: Codable, Sendable {
    var id: String
    var category: Category
    var score: Score?
    var milliseconds: Double?
    var output: String?
    var tables: [[[String]]]?
    var error: String?
}

/// One engine on the whole corpus.
struct EngineRun: Codable, Sendable {
    var engine: String
    /// Whether the engine's results carry tables; one that reads none is not scored on them.
    var readsTables: Bool
    var warmupMilliseconds: Double?
    var cases: [CaseRun]
}

enum Report {
    static func markdown(
        runs: [EngineRun], corpus: [BenchCase], environment: Environment, regressions: [String], skipped: [String] = []
    ) -> String {
        var out: [String] = []
        out.append("# OCR benchmark")
        out.append("")
        out.append("\(environment.date) · macOS \(environment.macOS) · \(corpus.count) cases · \(runs.count) engines")
        out.append("")
        out.append("- RecognizeTextRequest languages (\(environment.textLanguages.count)): \(environment.textLanguages.joined(separator: ", "))")
        if let languages = environment.documentLanguages {
            out.append("- RecognizeDocumentsRequest languages (\(languages.count)): \(languages.joined(separator: ", "))")
        } else {
            out.append("- RecognizeDocumentsRequest is unavailable. Document engines fall back to text recognition and the panel cannot detect tables.")
        }
        out.append("")
        out.append("Content CER ignores whitespace, punctuation width, and emoji. Raw CER measures what a paste would contain.")
        out.append("Regressions include a rise of more than two percentage points in either CER, a line order drop over 0.05, or any loss in indentation, table shape or cell accuracy.")
        out.append("")

        out.append("## Content CER by case (lower is better)")
        out.append("")
        out.append(contentsOf: caseTable(runs: runs, corpus: corpus) { $0.cerContent })
        out.append("")
        out.append("## Raw CER by case")
        out.append("")
        out.append(contentsOf: caseTable(runs: runs, corpus: corpus) { $0.cerRaw })
        out.append("")
        out.append("## Line order by case (higher is better)")
        out.append("")
        out.append(contentsOf: caseTable(runs: runs, corpus: corpus, format: ratio) { $0.lineOrder })
        out.append("")

        out.append("## Structure")
        out.append("")
        out.append("| engine | code indentation | table shape | table cells |")
        out.append("| --- | --- | --- | --- |")
        for run in runs {
            let indents = run.cases.compactMap { $0.score?.indentation }
            let shapes = run.cases.compactMap { $0.score?.tableShape }
            let cells = run.cases.compactMap { $0.score?.tableCells }
            let shape = !run.readsTables ? "N/A" : shapes.isEmpty ? "—" : "\(shapes.filter { $0 }.count)/\(shapes.count)"
            let cell = run.readsTables ? mean(cells).map(ratio) ?? "—" : "N/A"
            out.append("| \(run.engine) | \(mean(indents).map(ratio) ?? "—") | \(shape) | \(cell) |")
        }
        if runs.contains(where: { !$0.readsTables }) {
            out.append("")
            out.append("N/A means this engine does not return tables on the current macOS version.")
        }
        out.append("")

        out.append("## Time per image")
        out.append("")
        out.append("| engine | successful | first call | p50 | p95 | max |")
        out.append("| --- | --- | --- | --- | --- | --- |")
        for run in runs {
            let times = run.cases.compactMap(\.milliseconds).sorted()
            let timings = [run.warmupMilliseconds, percentile(times, 0.5), percentile(times, 0.95), times.last]
            out.append("| \(run.engine) | \(times.count)/\(run.cases.count) | " + timings.map { $0.map(milliseconds) ?? "—" }.joined(separator: " | ") + " |")
        }

        let failures = runs.flatMap { run in run.cases.compactMap { item in item.error.map { "- \(run.engine) / \(item.id): \($0)" } } }
        if !failures.isEmpty {
            out.append("")
            out.append("## Failures")
            out.append("")
            out.append(contentsOf: failures)
        }
        if !skipped.isEmpty {
            out.append("")
            out.append("## Skipped baseline comparisons")
            out.append("")
            out.append(contentsOf: skipped.map { "- \($0)" })
        }
        if !regressions.isEmpty {
            out.append("")
            out.append("## Regressions against the baseline")
            out.append("")
            out.append(contentsOf: regressions.map { "- \($0)" })
        }
        return out.joined(separator: "\n") + "\n"
    }

    private static func caseTable(runs: [EngineRun], corpus: [BenchCase], format: (Double) -> String = percent, value: (Score) -> Double) -> [String] {
        var rows = ["| case | category | " + runs.map(\.engine).joined(separator: " | ") + " |"]
        rows.append("| --- | --- | " + runs.map { _ in "---" }.joined(separator: " | ") + " |")
        for item in corpus {
            let cells = runs.map { run -> String in
                guard let found = run.cases.first(where: { $0.id == item.id }) else { return "—" }
                guard let score = found.score else { return "error" }
                return format(value(score))
            }
            rows.append("| \(item.id) | \(item.category.rawValue) | " + cells.joined(separator: " | ") + " |")
        }
        let means = runs.map { run in mean(run.cases.compactMap { $0.score.map(value) }).map(format) ?? "—" }
        rows.append("| **mean** | | " + means.map { "**\($0)**" }.joined(separator: " | ") + " |")
        let counts = runs.map { "\($0.cases.compactMap(\.score).count)/\($0.cases.count)" }
        rows.append("| scored | | " + counts.joined(separator: " | ") + " |")
        return rows
    }

    /// Both raw and content CER have a two-point tolerance. Any loss of structure counts, even one cell.
    static func regressions(_ run: EngineRun, baseline: Baseline) -> [String] {
        run.cases.compactMap { item in
            guard let score = item.score, let reference = baseline.cases[item.id] else { return nil }
            var problems: [String] = []
            if score.cerContent > reference.cerContent + 0.02 {
                problems.append("content CER \(percent(reference.cerContent)) → \(percent(score.cerContent))")
            }
            if score.cerRaw > reference.cerRaw + 0.02 {
                problems.append("raw CER \(percent(reference.cerRaw)) → \(percent(score.cerRaw))")
            }
            if score.lineOrder < reference.lineOrder - 0.05 {
                problems.append("line order \(ratio(reference.lineOrder)) → \(ratio(score.lineOrder))")
            }
            func compare(_ name: String, _ prior: Double?, _ current: Double?) {
                guard let prior else { return }
                if let current, current >= prior { return }
                problems.append("\(name) \(ratio(prior)) → \(current.map(ratio) ?? "unavailable")")
            }
            compare("indentation", reference.indentation, score.indentation)
            if run.readsTables {
                if let prior = reference.tableShape, score.tableShape == nil || (prior && score.tableShape == false) {
                    problems.append("table shape \(prior) → \(score.tableShape.map(String.init) ?? "unavailable")")
                }
                compare("table cells", reference.tableCells, score.tableCells)
            }
            return problems.isEmpty ? nil : "\(run.engine) / \(item.id): " + problems.joined(separator: ", ")
        }
    }

    static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let index = Int((Double(sorted.count - 1) * fraction).rounded())
        return sorted[min(max(index, 0), sorted.count - 1)]
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    static func ratio(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    static func milliseconds(_ value: Double) -> String {
        String(format: "%.0f ms", value)
    }
}

struct Environment {
    var date: String
    var macOS: String
    var macOSMajor: Int
    var textLanguages: [String]
    var documentLanguages: [String]?
}
