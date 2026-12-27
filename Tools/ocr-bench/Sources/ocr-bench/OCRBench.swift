import CoreGraphics
import Foundation
import ImageIO
import OMSOCR
import UniformTypeIdentifiers

/// Scores OhMyShot's OCR engines on the synthetic corpus.
///
///     swift run -c release --package-path Tools/ocr-bench ocr-bench [options]
///
/// Options:
///   --engine NAME      run only this engine (repeatable), including the probes; see --list
///   --case PREFIX      run only cases whose id starts with PREFIX (repeatable)
///   --real DIR         add real screenshots: DIR/NAME.png with its truth in DIR/NAME.txt (keep these
///                      outside the repository)
///   --save DIR         write each case's image and every engine's output to DIR
///   --pack DIR         also run L2 ("l2") with the PP-OCR model pack in DIR (Tools/model-packs/ppocr_pack.py), and L1
///                      with L2 beside it ("l1+l2")
///   --json PATH        write every run, outputs included, as JSON
///   --write-baseline   record a complete, unfiltered run for this major macOS version
///   --list             list engines and cases, then exit
///   --trace            print how long each step and Vision request of L1 took, on standard error
///
/// Engines run one request at a time: Vision can stall when several accurate requests overlap. (The
/// `text-zh-en+en` probe runs two on purpose, to measure how Vision runs two models side by side.)
///
/// Every run first checks the scorer against the cases it is about to score (`SelfCheck`), and stops if
/// the scorer fails.
@main
struct OCRBench {
    private static let zhHans = Locale.Language(identifier: "zh-Hans")
    private static let zhHant = Locale.Language(identifier: "zh-Hant")
    private static let en = Locale.Language(identifier: "en-US")
    private static let ja = Locale.Language(identifier: "ja-JP")
    private static let ko = Locale.Language(identifier: "ko-KR")

    static let l1 = VisionPipeline(name: "l1", options: .init(
        primaryLanguages: [zhHans, en],
        fallbackLanguages: [[ko, en], [en]],
        timeout: timeout
    ))

    static func engines(l1: VisionPipeline) -> [any OCREngine] {
        [
            VisionTextEngine(name: "text-zh-en", configuration: .init(languages: [zhHans, en]), timeout: timeout),
            VisionTextEngine(name: "text-auto", configuration: .init(automaticallyDetectsLanguage: true), timeout: timeout),
            VisionDocumentEngine(name: "documents", timeout: timeout),
            l1,
            PanelReading(pipeline: l1),
        ]
    }

    /// Generous, so a model loading on first use reads as slow rather than as a hang.
    private static let timeout = Duration.seconds(30)

    /// Single-purpose engines for questions about Vision itself (for example, whether the first
    /// language picks the model). They run only when named with --engine.
    static let probes: [any OCREngine] = [
        // Every language in one request: scores exactly like text-zh-en (one model per request).
        VisionTextEngine(name: "text-cjk", configuration: .init(languages: [zhHans, zhHant, en, ja, ko]), timeout: timeout),
        VisionDocumentEngine(name: "documents-cjk", languages: [zhHans, zhHant, en, ja, ko], timeout: timeout),
        VisionTextEngine(name: "text-ko-first", configuration: .init(languages: [ko, zhHans, en]), timeout: timeout),
        VisionTextEngine(name: "text-ja-first", configuration: .init(languages: [ja, zhHans, en]), timeout: timeout),
        VisionTextEngine(name: "text-hant-first", configuration: .init(languages: [zhHant, en]), timeout: timeout),
        VisionTextEngine(name: "text-en", configuration: .init(languages: [en]), timeout: timeout),
        // The Chinese and the Latin model on the same image at once: does Vision run them side by side?
        ConcurrentProbe(
            name: "text-zh-en+en",
            first: VisionTextEngine(name: "zh-en", configuration: .init(languages: [zhHans, en]), timeout: timeout),
            second: VisionTextEngine(name: "en", configuration: .init(languages: [en]), timeout: timeout)
        ),
    ]

    static func main() async {
        do {
            try await run(Options(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("ocr-bench: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func run(_ options: Options) async throws {
        let real = try options.realDirectory.map(Corpus.real(in:)) ?? []
        let pipeline = options.tracing(l1)
        let builtins = engines(l1: pipeline)
        let packNames = options.packDirectory == nil ? [] : ["l2", "l1+l2"]
        let names = builtins.map(\.name) + packNames
        let corpus = try options.select(from: Corpus.all + real, availableEngines: names + probes.map(\.name))
        if options.list {
            print("Engines: " + names.joined(separator: ", "))
            print("Probes: " + probes.map(\.name).joined(separator: ", "))
            print("Cases: " + corpus.map { "\($0.id) (\($0.category.rawValue))" }.joined(separator: ", "))
            return
        }

        let unsound = SelfCheck.failures(in: corpus)
        guard unsound.isEmpty else {
            throw BenchError("The scorer fails its own check:\n" + unsound.joined(separator: "\n"))
        }

        let requested = options.engines.isEmpty ? names : options.engines
        var selected = builtins.filter { requested.contains($0.name) }
        for probe in probes where requested.contains(probe.name) {
            if let probe = probe as? VisionPipeline {
                selected.append(options.tracing(probe))
            } else {
                selected.append(probe)
            }
        }
        if let folder = options.packDirectory, packNames.contains(where: requested.contains) {
            let reader = try await PPOCRReader.load(from: folder)
            if requested.contains(reader.name) { selected.append(reader) }
            if requested.contains("l1+l2") { selected.append(PairedReading(first: pipeline, second: reader)) }
        }

        let environment = Environment.current
        let images = Dictionary(uniqueKeysWithValues: corpus.map { ($0.id, $0.render()) })
        if let directory = options.saveDirectory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for item in corpus {
                try write(images[item.id]!, to: directory.appending(path: "\(item.id).png"))
                try item.truth.text.write(to: directory.appending(path: "\(item.id).truth.txt"), atomically: true, encoding: .utf8)
            }
        }

        var runs: [EngineRun] = []
        for engine in selected {
            FileHandle.standardError.write(Data("Running \(engine.name)…\n".utf8))
            let readsTables = environment.readsTables(engine)
            // The first call loads models; it is timed apart so it does not skew the per-image numbers.
            let warmupStart = ContinuousClock.now
            let warmup = (try? await engine.recognize(images[corpus[0].id]!)).map { _ in
                (ContinuousClock.now - warmupStart).milliseconds
            }

            var cases: [CaseRun] = []
            for item in corpus {
                var run = CaseRun(id: item.id, category: item.category)
                var lineDetails: [String] = []
                if options.trace { FileHandle.standardError.write(Data("— \(item.id)\n".utf8)) }
                do {
                    let result = try await engine.recognize(images[item.id]!)
                    lineDetails = result.lines.map { line in
                        let box = line.box.integral
                        return "\(line.direction.map { "\($0)" } ?? "-")\t\(Int(box.minX)),\(Int(box.minY)) \(Int(box.width))×\(Int(box.height))\t\(String(format: "%.2f", line.confidence))\t\(line.wrapsToNextLine.map { $0 ? "wraps" : "ends" } ?? "-")\t\(line.text)"
                    }
                    run.score = Metrics.score(result, against: item.truth, category: item.category, readsTables: readsTables)
                    run.milliseconds = result.duration.milliseconds
                    run.output = result.text
                    run.tables = result.tables.isEmpty ? nil : result.tables.map(\.rows)
                } catch {
                    run.error = String(describing: error)
                }
                if let directory = options.saveDirectory {
                    try (run.output ?? "error: \(run.error ?? "")").write(
                        to: directory.appending(path: "\(item.id).\(engine.name).txt"), atomically: true, encoding: .utf8)
                    try lineDetails.joined(separator: "\n").write(
                        to: directory.appending(path: "\(item.id).\(engine.name).lines.txt"), atomically: true, encoding: .utf8)
                }
                cases.append(run)
            }
            runs.append(EngineRun(engine: engine.name, readsTables: readsTables, warmupMilliseconds: warmup, cases: cases))
        }

        var regressions: [String] = []
        var skipped: [String] = []
        var errors: [String] = []
        for run in runs {
            let url = baselineURL(engine: run.engine, major: environment.macOSMajor)
            do {
                let reference = try Baseline.read(from: url, engine: run.engine, major: environment.macOSMajor)
                if options.writeBaseline {
                    try Baseline.record(run, macOS: environment.macOS, replacing: reference, to: url, encoder: encoder)
                } else if let reference {
                    let missing = run.cases.filter { reference.cases[$0.id] == nil }.map(\.id)
                    if !missing.isEmpty {
                        skipped.append("\(run.engine) has no baseline for \(missing.joined(separator: ", ")).")
                    }
                    regressions += Report.regressions(run, baseline: reference)
                } else {
                    skipped.append("No baseline for \(run.engine) on macOS \(environment.macOSMajor).")
                }
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if let path = options.jsonPath {
            try encoder.encode(runs).write(to: path)
        }
        if !options.writeBaseline { skipped += errors }
        print(Report.markdown(runs: runs, corpus: corpus, environment: environment, regressions: regressions, skipped: skipped), terminator: "")
        guard errors.isEmpty else {
            let operation = options.writeBaseline ? "write" : "comparison"
            throw BenchError("Baseline \(operation) failed:\n" + errors.joined(separator: "\n"))
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// `Tools/ocr-bench/baselines/<engine>-macos<major>.json`, next to this package.
    private static func baselineURL(engine: String, major: Int) -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent() // ocr-bench
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // package root
            .appending(path: "baselines/\(engine)-macos\(major).json")
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct BenchError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

struct Options {
    var engines: [String] = []
    var cases: [String] = []
    var saveDirectory: URL?
    var jsonPath: URL?
    var realDirectory: URL?
    /// An installed PP-OCR model pack, read as the "l2" engine.
    var packDirectory: URL?
    var writeBaseline = false
    var list = false
    /// Each step and Vision request of L1, on standard error.
    var trace = false

    init(_ arguments: ArraySlice<String>) throws {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            func operand() throws -> String {
                guard let value = iterator.next(), !value.isEmpty, !value.hasPrefix("-") else {
                    throw BenchError("Missing value for \(argument).")
                }
                return value
            }
            switch argument {
            case "--engine": engines.append(try operand())
            case "--case": cases.append(try operand())
            case "--save": saveDirectory = URL(filePath: try operand())
            case "--json": jsonPath = URL(filePath: try operand())
            case "--real": realDirectory = URL(filePath: try operand(), directoryHint: .isDirectory)
            case "--pack": packDirectory = URL(filePath: try operand(), directoryHint: .isDirectory)
            case "--write-baseline": writeBaseline = true
            case "--list": list = true
            case "--trace": trace = true
            default: throw BenchError("Unknown option \(argument).")
            }
        }
        if writeBaseline && !cases.isEmpty {
            throw BenchError("--write-baseline requires all cases. Use --json to save a filtered run.")
        }
    }

    func select(from corpus: [BenchCase], availableEngines: [String]) throws -> [BenchCase] {
        let missingEngines = engines.filter { !availableEngines.contains($0) }
        let missingPrefixes = cases.filter { prefix in !corpus.contains { $0.id.hasPrefix(prefix) } }
        let errors = missingEngines.map { "Unavailable engine: \($0)" } + missingPrefixes.map { "No cases match: \($0)" }
        guard errors.isEmpty else { throw BenchError(errors.joined(separator: "\n")) }
        return corpus.filter { item in cases.isEmpty || cases.contains { item.id.hasPrefix($0) } }
    }

    func tracing(_ pipeline: VisionPipeline) -> VisionPipeline {
        guard trace else { return pipeline }
        var pipeline = pipeline
        pipeline.options.trace = { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
        return pipeline
    }
}

extension Environment {
    /// The quick L1 reading never carries tables. Document detection is available only from macOS 26.
    func readsTables(_ engine: any OCREngine) -> Bool {
        documentLanguages != nil && (engine is PanelReading || engine is VisionDocumentEngine)
    }

    static var current: Environment {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let documentLanguages: [String]?
        if #available(macOS 26, *) {
            documentLanguages = VisionDocumentEngine.supportedLanguages.map(\.minimalIdentifier)
        } else {
            documentLanguages = nil
        }
        return Environment(
            date: formatter.string(from: .now),
            macOS: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            macOSMajor: version.majorVersion,
            textLanguages: VisionTextEngine.supportedLanguages.map(\.minimalIdentifier),
            documentLanguages: documentLanguages
        )
    }
}

extension Duration {
    var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}

/// L1 as the OCR panel runs it (`VisionPipeline.analyze`): the same lines and text as "l1", and the tables the
/// document request finds, their cells filled from those lines. The time is L1's alone.
struct PanelReading: OCREngine {
    let name = "panel"
    let pipeline: VisionPipeline

    @concurrent
    func recognize(_ image: CGImage) async throws -> OCRResult {
        let analysis = try await pipeline.analyze(image)
        var result = analysis.result
        result.tables = analysis.tables
        return result
    }
}

/// Two engines on the same image at once; reports the first one's reading and the time both took.
struct ConcurrentProbe: OCREngine {
    let name: String
    let first: any OCREngine
    let second: any OCREngine

    @concurrent
    func recognize(_ image: CGImage) async throws -> OCRResult {
        let started = ContinuousClock.now
        async let a = first.recognize(image)
        async let b = second.recognize(image)
        let (result, _) = try await (a, b)
        return OCRResult(lines: result.lines, text: result.text, duration: ContinuousClock.now - started)
    }
}
