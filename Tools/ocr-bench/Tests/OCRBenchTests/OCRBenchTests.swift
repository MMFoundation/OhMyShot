import Foundation
import OMSOCR
import Testing
@testable import ocr_bench

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
}

struct OCRBenchTests {
    private let perfect = Score(cerRaw: 0, cerContent: 0, lineOrder: 1)
    private let environment = Environment(date: "", macOS: "27.3.0", macOSMajor: 27, textLanguages: ["en"], documentLanguages: ["en"])

    @Test func invalidArgumentsDoNotSelectAPartialRun() throws {
        for flag in ["--case", "--engine", "--real", "--pack", "--save", "--json"] {
            #expect(throws: BenchError.self) { try Options([flag]) }
            #expect(throws: BenchError.self) { try Options([flag, "--list"]) }
        }
        #expect(throws: BenchError.self) { try Options(["--unknown"]) }
        #expect(throws: BenchError.self) { try Options(["--case", "ko", "--write-baseline"]) }
        let options = try Options(["--engine", "l1", "--engine", "l2", "--case", "ko", "--case", "unknown"])
        do {
            _ = try options.select(from: Corpus.all, availableEngines: ["l1"])
            Issue.record("Expected both unmatched selectors to fail")
        } catch {
            #expect(error.localizedDescription.contains("l2"))
            #expect(error.localizedDescription.contains("unknown"))
        }
        let valid = try Options(["--case", "ko", "--case", "ja", "--engine", "l1"])
        let selection = try valid.select(from: Corpus.all, availableEngines: ["l1"])
        #expect(selection.map(\.id) == ["ja", "ko"])
    }

    @Test func listingNeedsNeitherAPackNorImageDecoding() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appending(path: "missing")
        try Data().write(to: directory.appending(path: "sample.png"))
        try Data("example".utf8).write(to: directory.appending(path: "sample.txt"))
        let options = try Options(["--list", "--pack", missing.path, "--real", directory.path,
                                   "--engine", "l2", "--engine", "l1+l2", "--case", "real-sample"])
        try await OCRBench.run(options)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func traceAndTableCapabilitiesFollowThePipelineAndOS() throws {
        let traced = try Options(["--trace"]).tracing(OCRBench.l1)
        let engines = OCRBench.engines(l1: traced)
        let panel = try #require(engines.compactMap { $0 as? PanelReading }.first)
        #expect(traced.options.trace != nil)
        #expect(panel.pipeline.options.trace != nil)
        #expect(OCRBench.l1.options.trace == nil)
        var fallback = environment
        fallback.documentLanguages = nil
        let all = engines + OCRBench.probes
        #expect(all.filter(environment.readsTables).map(\.name) == ["documents", "panel", "documents-cjk"])
        #expect(all.filter(fallback.readsTables).isEmpty)
        let run = EngineRun(engine: panel.name, readsTables: false, cases: [])
        let report = Report.markdown(runs: [run], corpus: [], environment: fallback, regressions: [])
        #expect(report.contains("fall back to text recognition"))
        #expect(report.contains("| panel | — | N/A | N/A |"))
        #expect(!report.contains("RecognizeDocumentsRequest languages"))
    }

    @Test func baselineAbsenceCorruptionAndIdentityAreDistinct() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.json")
        func read() throws -> Baseline? { try Baseline.read(from: url, engine: "l1", major: 27) }
        #expect(try read() == nil)
        try Data("{".utf8).write(to: url)
        #expect(throws: DecodingError.self) { try read() }
        let encoder = JSONEncoder()
        for invalid in [
            Baseline(macOS: "27.3", engine: "panel", cases: ["ko": perfect]),
            Baseline(macOS: "26.4", engine: "l1", cases: ["ko": perfect]),
            Baseline(macOS: "27.invalid", engine: "l1", cases: ["ko": perfect]),
            Baseline(macOS: "27.3", engine: "l1", cases: [:]),
            Baseline(macOS: "27.3", engine: "l1", cases: ["ko": Score(cerRaw: 0, cerContent: 0, lineOrder: 2)]),
        ] {
            try encoder.encode(invalid).write(to: url)
            #expect(throws: BenchError.self) { try read() }
        }
    }

    @Test func incompleteRunsCannotEraseBaselineCases() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "l1-macos27.json")
        var run = EngineRun(engine: "l1", readsTables: false, cases: [
            CaseRun(id: "ko", category: .ko, score: perfect), CaseRun(id: "ja", category: .ja, score: perfect),
        ])
        func record(_ run: EngineRun) throws {
            let previous = try Baseline.read(from: url, engine: run.engine, major: 27)
            try Baseline.record(run, macOS: "27.3", replacing: previous, to: url, encoder: JSONEncoder())
        }
        try record(run)
        let original = try Data(contentsOf: url)
        var partial = run
        partial.cases.removeLast()
        #expect(throws: BenchError.self) { try record(partial) }
        partial.cases.append(CaseRun(id: "ja", category: .ja, error: "failed"))
        #expect(throws: BenchError.self) { try record(partial) }
        #expect(try Data(contentsOf: url) == original)
        run.cases[0].score?.cerContent = 0.1
        try record(run)
        let updated = try #require(try Baseline.read(from: url, engine: "l1", major: 27))
        #expect(updated.cases.count == 2)
        #expect(updated.cases["ko"]?.cerContent == 0.1)
    }

    @Test func failuresDoNotLookLikePerfectZeroTimeReadings() {
        let failed = CaseRun(id: "ko", category: .ko, error: "failed")
        let success = CaseRun(id: "ja", category: .ja, score: perfect, milliseconds: 12)
        func report(_ cases: [CaseRun]) -> String {
            let run = EngineRun(engine: "l1", readsTables: false, cases: cases)
            return Report.markdown(runs: [run], corpus: [Corpus.ko, Corpus.ja], environment: environment, regressions: [])
        }
        let none = report([failed])
        #expect(none.contains("| **mean** | | **—** |"))
        #expect(none.contains("| l1 | 0/1 | — | — | — | — |"))
        let mixed = report([failed, success])
        #expect(mixed.contains("| scored | | 1/2 |"))
        #expect(mixed.contains("| l1 | 1/2 | — | 12 ms | 12 ms | 12 ms |"))
        let full = report([success])
        #expect(full.contains("| scored | | 1/1 |"))
        #expect(full.contains("| **mean** | | **0.0%** |"))
    }

    @Test func structureRegressionsSurviveIdenticalText() throws {
        let item = Corpus.tableEn
        let rows = try #require(item.truth.table)
        func score(_ rows: [[String]]?) -> Score {
            let result = OCRResult(lines: [], tables: rows.map { [OCRTable(rows: $0)] } ?? [], text: item.truth.text, duration: .zero)
            return Metrics.score(result, against: item.truth, category: item.category, readsTables: true)
        }
        let baseline = Baseline(macOS: "27.3", engine: "panel", cases: [item.id: score(rows)])
        func compare(_ score: Score, readsTables: Bool = true) -> String {
            let run = EngineRun(engine: "panel", readsTables: readsTables, cases: [CaseRun(id: item.id, category: .table, score: score)])
            return Report.regressions(run, baseline: baseline).joined()
        }
        #expect(compare(score(rows)).isEmpty)
        let lost = compare(score(nil))
        #expect(lost.contains("table shape"))
        #expect(lost.contains("table cells"))
        var damaged = rows
        damaged[0][0] += "x"
        let cells = compare(score(damaged))
        #expect(cells.contains("table cells"))
        #expect(!cells.contains("table shape"))
        #expect(compare(perfect).contains("unavailable"))
        #expect(compare(perfect, readsTables: false).isEmpty)
    }

    @Test func lostTablesAgainstCommittedReferences() throws {
        let directory = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "baselines")
        for engine in ["panel", "documents", "l1", "text-auto", "text-zh-en"] {
            let url = directory.appending(path: "\(engine)-macos27.json")
            let baseline = try #require(try Baseline.read(from: url, engine: engine, major: 27))
            let readsTables = engine == "panel" || engine == "documents"
            let cases = try [Corpus.tableEn, Corpus.tableZh].map { item in
                var score = try #require(baseline.cases[item.id])
                if readsTables {
                    score.tableShape = false
                    score.tableCells = 0
                }
                return CaseRun(id: item.id, category: item.category, score: score)
            }
            let run = EngineRun(engine: engine, readsTables: readsTables, cases: cases)
            let regressions = Report.regressions(run, baseline: baseline)
            #expect(regressions.count == (readsTables ? 2 : 0))
        }
    }

    @Test func indentationAndCERThresholds() {
        let item = Corpus.codeSwift
        var reference = perfect
        reference.indentation = 1
        let baseline = Baseline(macOS: "27.3", engine: "l1", cases: [item.id: reference])
        func compare(_ score: Score) -> String {
            let run = EngineRun(engine: "l1", readsTables: false, cases: [CaseRun(id: item.id, category: item.category, score: score)])
            return Report.regressions(run, baseline: baseline).joined()
        }
        let text = item.truth.lines.map { "  " + $0 }.joined(separator: "\n")
        let score = Metrics.score(OCRResult(lines: [], text: text, duration: .zero), against: item.truth, category: .code, readsTables: false)
        #expect(score.cerContent == 0 && score.lineOrder == 1)
        #expect(compare(score).contains("indentation"))
        #expect(compare(perfect).contains("unavailable"))
        var changed = reference
        changed.cerRaw = 0.02
        #expect(compare(changed).isEmpty)
        changed.cerRaw = 0.021
        #expect(compare(changed).contains("raw CER"))
        changed.cerContent = 0.5
        #expect(compare(changed).contains("content CER"))
    }
}
