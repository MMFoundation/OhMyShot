import AppKit
import Foundation
@testable import OMSCore
@testable import OMSOCR
@testable import OMSUI
import Testing
import Translation

/// Simulated responses deliberately finish even when cancelled. No windows, system pasteboard,
/// translation sessions, network requests or persisted credentials are used.
@MainActor
struct OCRReadingStateTests {
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var opened = false
        var waiting: Bool { continuation != nil }
        var returned = false

        func wait() async {
            guard !opened else { return }
            await withCheckedContinuation { continuation = $0 }
            returned = true
        }

        func open() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }

    private final class Service {
        var readings: [CloudModel] = []
        var targets: [String] = []
        var readingGate: Gate?
        var translationGate: Gate?
        var answer = "Cloud reading"
        var failure: CloudReadingError?
        var translationFailure: CloudReadingError?

        func read(_ provider: CloudModel) async throws -> CloudReading {
            readings.append(provider)
            let reading = CloudReading(text: answer, model: "response-model", isComplete: true)
            let failure = failure
            await readingGate?.wait()
            if let failure { throw failure }
            return reading
        }

        func translate(_ texts: [Int: String], into target: String) async throws -> [Int: String] {
            targets.append(target)
            await translationGate?.wait()
            if let translationFailure { throw translationFailure }
            return texts.mapValues { "\(target) — \($0)" }
        }
    }

    private final class Fixture {
        let suite = "OCRReadingStateTests-\(UUID())"
        let defaults: UserDefaults
        let settings: SettingsStore
        let store: CloudModelStore
        let service = Service()
        let board = NSPasteboard.withUniqueName()
        let image: CGImage

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            settings = SettingsStore(defaults: defaults)
            store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())
            store.choose(.anthropic)
            try store.setKey("fixture")
            settings.translationTarget = "fr"
            settings.translationModel = CloudModel.Choice(try #require(store.usableModel))
            let context = try #require(CGContext(
                data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            image = try #require(context.makeImage())
        }

        isolated deinit {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        func panel(pasteboard: (any OCRPasteboard)? = nil, translator: Translator? = nil) -> TextRecognitionModel {
            let service = service
            let cloud = TextRecognitionWindowController.Cloud(
                store: store, read: { _, model, _ in try await service.read(model) },
                translate: { texts, _, target, _ in try await service.translate(texts, into: target) }
            )
            let translator = translator ?? Translator(host: nil, ownsSessions: false) { _, _ in .unsupported }
            let model = TextRecognitionModel(settings: settings, translator: translator, cloud: cloud, pasteboard: pasteboard ?? board)
            model.confirmDiscardEdits = { Issue.record("Unexpected discard prompt"); return false }
            return model
        }
    }

    private static let first = OCRTable(rows: [["Item", "Count"], ["Blue", "10"]])
    private static let second = OCRTable(rows: [["Item", "Count"], ["Red", "20"]])
    private static let seed = CloudReading(
        text: "| Item | Count |\n|---|---|\n| Blue | 10 |\n\n| Item | Count |\n|---|---|\n| Red | 20 |",
        model: "response-model", isComplete: false
    )
    private static let line = OCRLine(text: "The book is on the table.", box: CGRect(x: 10, y: 10, width: 250, height: 20), confidence: 1)

    private static func analysis(
        _ lines: [OCRLine] = [line], tables: [OCRTable] = []
    ) -> @Sendable (CGImage) async throws -> TextAnalysis {
        { _ in TextAnalysis(result: .init(lines: lines, text: "", duration: .zero), tables: tables, codes: []) }
    }

    @Test(arguments: [false, true])
    func revertAndUndoAddressOneTableAndRetireOnImageReplacement(cloud: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        let tables = [Self.first, Self.second]
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: tables), seededCloudReading: cloud ? Self.seed : nil)
        try await requireEventually { model.visionTables == tables }
        try #require(model.tables == tables)
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.updateTableCell(source: model.source, tableIndex: 0, row: 1, column: 1, value: "11", undoManager: undo)
        undo.endUndoGrouping()
        model.tableIndex = 1
        #expect(!model.shownTableIsEdited && model.tableEdited)
        model.revertTables()
        #expect(model.tables[0].rows[1][1] == "11")
        model.updateTableCell(source: model.source, tableIndex: 1, row: 1, column: 1, value: "21")
        undo.beginUndoGrouping()
        model.revertTables(undoManager: undo)
        undo.endUndoGrouping()
        #expect(model.tables[0].rows[1][1] == "11" && model.currentTable == Self.second)
        model.tableIndex = 0
        undo.undo()
        #expect(model.tables[0].rows[1][1] == "11" && model.tables[1].rows[1][1] == "21")
        undo.redo()
        #expect(model.tables[1] == Self.second)
        model.confirmDiscardEdits = { false }
        #expect(!model.load(image: fixture.image, scale: 1, analyze: Self.analysis()))
        #expect(undo.canUndo)
        model.confirmDiscardEdits = { true }
        #expect(model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [Self.second])))
        try await requireEventually { model.currentTable == Self.second }
        #expect(!undo.canUndo && !undo.canRedo)
        undo.undo()
        #expect(model.tables == [Self.second])
    }

    @Test func retryProtectsDraftsUntilAnAcceptedNonemptyAnswer() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [Self.first]), seededCloudReading: Self.seed)
        try await requireEventually { !model.visionTables.isEmpty }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.pane = .table
        var pending: String? = "120"
        model.commitPendingTableEdit = { [weak model] in
            guard let model, let value = pending else { return }
            pending = nil
            undo.beginUndoGrouping()
            model.updateTableCell(source: .cloud, tableIndex: 0, row: 1, column: 1, value: value, undoManager: undo)
            undo.endUndoGrouping()
        }
        let gate = Gate()
        defer { gate.open() }
        fixture.service.readingGate = gate
        model.retryCloudReading()
        try await requireEventually { gate.waiting }
        #expect(model.shownTableIsEdited && model.currentTable?.rows[1][1] == "120")
        model.cancelCloudReading()
        gate.open()
        try await requireEventually { gate.returned }
        #expect(model.source == .cloud && model.currentTable?.rows[1][1] == "120")

        fixture.service.failure = .overloaded(nil)
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(model.shownTableIsEdited && model.currentTable?.rows[1][1] == "120")
        fixture.service.failure = nil
        fixture.service.answer = ""
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        model.readsInCloud = false
        model.readsInCloud = true
        #expect(fixture.service.readings.count == 3)
        #expect(model.copyTable(as: .csv))
        #expect(fixture.board.string(forType: .string) == "Item,Count\r\nBlue,120")

        var prompts = 0
        model.confirmDiscardEdits = { prompts += 1; return prompts > 1 }
        fixture.service.answer = "| Item | Count |\n|---|---|\n| Gold | 90 |"
        model.retryCloudReading()
        pending = "130"
        try await requireEventually { !model.isReadingInCloud }
        #expect(prompts == 1 && model.currentTable?.rows[1][1] == "130")
        #expect(undo.canUndo)
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(prompts == 2 && model.currentTable?.rows[1][1] == "90")
        #expect(!model.shownTableIsEdited && !undo.canUndo)
        undo.undo()
        #expect(model.currentTable?.rows[1][1] == "90")
    }

    @Test func lateCloudAnswerPreservesHiddenTextAndLocalRereadDiscardsOnlyWithApproval() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        fixture.store.readsInPanel = true
        let gate = Gate()
        defer { gate.open() }
        fixture.service.readingGate = gate
        fixture.service.answer = Self.seed.text
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [Self.first]))
        try await requireEventually { model.phase == .ready && gate.waiting }
        model.textEdited("Local draft")
        model.pane = .table
        gate.open()
        try await requireEventually { model.source == .cloud }
        #expect(!model.edited && model.text == Self.seed.text)
        model.confirmDiscardEdits = { false }
        #expect(!model.load(image: fixture.image, scale: 1, analyze: Self.analysis()))
        model.textEdited("Cloud draft")
        model.updateTableCell(source: .cloud, tableIndex: 0, row: 1, column: 1, value: "120")
        model.readsInCloud = false
        #expect(model.edited && model.text == "Local draft")
        model.readsInCloud = true
        #expect(model.edited && model.text == "Cloud draft")
        model.freshAnalyzer = { Self.analysis() }
        model.rereadOnThisMac()
        #expect(model.source == .cloud && model.shownTableIsEdited && model.text == "Cloud draft")
        model.confirmDiscardEdits = { true }
        model.rereadOnThisMac()
        try await requireEventually { model.text == Self.line.text }
        model.readsInCloud = true
        #expect(model.text == Self.seed.text && !model.edited)
        #expect(model.currentTable == Self.first && !model.shownTableIsEdited)
        #expect(fixture.service.readings.count == 1)
    }

    @Test func serviceChangesCannotRelabelSeededEditedOrPendingReadings() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        let first = try #require(fixture.store.usableModel)
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(), seededCloudReading: Self.seed, seededCloudModel: first)
        try await requireEventually { !model.lines.isEmpty }
        model.textEdited("Keep this cloud draft")
        fixture.store.choose(.ollama)
        var local = try #require(fixture.store.model)
        local.model = "fixture"
        fixture.store.update(local)
        let second = try #require(fixture.store.usableModel)
        #expect(model.panelCloudModel == first && model.cloudModel == second)
        model.retryCloudReading()
        #expect(!model.isReadingInCloud && model.text == "Keep this cloud draft")
        model.readsInCloud = false
        #expect(model.text == Self.line.text && model.cloud == .idle)
        fixture.store.choose(.anthropic)
        model.readsInCloud = true
        #expect(model.edited && model.text == "Keep this cloud draft")
        model.revert()
        fixture.store.choose(nil)
        try await requireEventually { !model.readsInCloud }
        #expect(model.panelCloudModel == nil && model.text == Self.line.text)
        fixture.store.choose(.ollama)
        fixture.store.readsInPanel = true
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(), seededCloudReading: Self.seed, seededCloudModel: first)
        try await requireEventually { model.phase == .ready }
        #expect(fixture.service.readings.isEmpty && model.text == Self.line.text)
        let gate = Gate()
        defer { gate.open() }
        fixture.service.readingGate = gate
        model.readsInCloud = true
        try await requireEventually { gate.waiting }
        fixture.store.choose(.anthropic)
        try await requireEventually { !model.readsInCloud }
        gate.open()
        try await requireEventually { gate.returned }
        #expect(fixture.service.readings == [second] && model.cloud == .idle && model.text == Self.line.text)
    }

    @Test(arguments: [false, true])
    func returningFromHandwritingRestoresVisionPhase(failed: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        model.load(image: fixture.image, scale: 1, analyze: { _ in
            if failed { throw OCRError.timedOut }
            return TextAnalysis(result: .init(lines: [], text: "", duration: .zero), tables: [], codes: [])
        })
        try await requireEventually { model.phase != .loading }
        let original = model.phase
        model.localHandwritingReader = { _ in "Handwriting" }
        model.readHandwritingOnThisMac()
        try await requireEventually { model.source == .handwriting }
        model.showStandardReading()
        #expect(model.source == .device && model.phase == original)
        if failed {
            guard case .failed(_, _, true) = model.phase else { Issue.record("Timeout lost its retry"); return }
        } else {
            #expect(model.phase == .empty)
        }
    }

    @Test func twoPanelsKeepTheirOwnTargetsAndOnlyAnExplicitChoiceRetranslates() async throws {
        let fixture = try Fixture()
        let first = fixture.panel()
        let other = fixture.panel()
        defer { first.unload(); other.unload() }
        let gate = Gate()
        defer { gate.open() }
        fixture.service.translationGate = gate
        first.load(image: fixture.image, scale: 1, analyze: Self.analysis())
        other.load(image: fixture.image, scale: 1, analyze: Self.analysis())
        try await requireEventually { first.phase == .ready && other.phase == .ready }
        first.translates = true
        try await requireEventually { gate.waiting }
        other.translationChoice = "ja"
        gate.open()
        try await requireEventually { first.translation != nil }
        let image = try #require(first.translatedImage)
        #expect(first.translationChoice == "fr" && first.translationLanguage == Locale.Language(identifier: "fr"))
        #expect(first.translation?.choice == "fr" && fixture.service.targets == ["fr"])
        other.translationChoice = ""
        fixture.settings.translationTarget = "de"
        first.copyShown()
        #expect(fixture.board.string(forType: .string) == first.translation?.text)
        #expect(first.translatedImage === image && first.translationChoice == "fr")
        first.translationChoice = "de"
        #expect(first.translatedImage == nil && !first.canCopy)
        try await requireEventually { first.translation?.choice == "de" }
        #expect(fixture.service.targets == ["fr", "de"])
        first.translationChoice = ""
        try await requireEventually { first.translation?.choice == "" }
        #expect(first.translationLanguage == nil)
        let count = fixture.service.targets.count
        fixture.settings.translationModel = nil
        #expect(!first.canCopy && first.translatedImage == nil)
        try await requireEventually { !first.translates }
        #expect(fixture.service.targets.count == count)
    }

    @Test func restoringAnOrientedFullImageDoesNotSendTheUncroppedPage() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        model.freshAnalyzer = { Self.analysis() }
        model.load(image: fixture.image, scale: 2, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }
        model.cropImage(to: CGRect(x: 8, y: 4, width: 120, height: 80))
        model.rotateImage(clockwise: true)
        try await requireEventually { model.phase == .ready && model.isCropped }
        model.translates = true
        try await requireEventually { model.translation != nil }
        #expect(fixture.service.targets == ["fr"])
        fixture.store.readsInPanel = true
        model.restoreFullImage()
        try await requireEventually { model.phase == .ready && !model.isCropped }
        #expect(model.image?.width == 200 && model.image?.height == 400)
        #expect(!model.readsInCloud && !model.translates && fixture.service.readings.isEmpty)
        #expect(fixture.service.targets == ["fr"])
        model.rotateImage(clockwise: false)
        try await requireEventually { model.phase == .ready && model.image?.width == 400 }
        #expect(!model.readsInCloud && !model.translates && fixture.service.readings.isEmpty)
        #expect(fixture.service.targets == ["fr"])
        // Asking for a cloud reading now still works.
        model.readsInCloud = true
        try await requireEventually { model.source == .cloud }
        #expect(fixture.service.readings.count == 1)
    }

    @Test func downloadDoesNotRetryAFailedCloudRequest() async throws {
        let fixture = try Fixture()
        let local = Translator(host: nil, ownsSessions: false) { _, _ in .supported }
        let model = fixture.panel(translator: local)
        defer { model.unload() }
        fixture.service.translationFailure = .noTranslation
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis())
        try await requireEventually { model.phase == .ready }
        model.translates = true
        try await requireEventually { model.translation != nil }
        let source = try #require(model.translation?.outcome.needsDownload.first)
        #expect(fixture.service.targets == ["fr"])
        model.requestDownload(source)
        fixture.service.translationFailure = nil
        model.prepared(model.downloadRequestID, succeeded: true)
        try await requireEventually { model.translation != nil }
        #expect(model.cloudTranslation == nil && fixture.service.targets == ["fr"])
        model.translate()
        try await requireEventually { model.translation != nil }
        #expect(fixture.service.targets == ["fr", "fr"])
    }

    @Test func changingTranslationProviderNeverResendsPendingText() async throws {
        let fixture = try Fixture()
        let choice = try #require(fixture.settings.translationModel)
        fixture.settings.translationModel = nil
        let model = fixture.panel()
        let vision = Gate(), translation = Gate()
        defer { model.unload(); vision.open(); translation.open() }
        let analysis = Self.analysis()
        model.load(image: fixture.image, scale: 1, analyze: { image in
            await vision.wait()
            return try await analysis(image)
        })
        model.translates = true
        try await requireEventually { vision.waiting }
        fixture.settings.translationModel = choice
        vision.open()
        try await requireEventually { model.phase == .ready && !model.translates }
        #expect(fixture.service.targets.isEmpty && model.translation == nil)

        fixture.service.translationGate = translation
        model.translates = true
        try await requireEventually { translation.waiting }
        fixture.settings.translationModel = nil
        try await requireEventually { !model.translates && !model.isTranslating }
        translation.open()
        try await requireEventually { translation.returned }
        #expect(model.translation == nil && model.translatedImage == nil && model.cloudTranslation == nil)
        #expect(fixture.service.targets == ["fr"])
    }

    @Test func retriesRetainMatchingTranslationUntilTheSourceChanges() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        let seed = CloudReading(text: "The clouds will clear tomorrow.", model: "test", isComplete: true)
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(), seededCloudReading: seed)
        model.translates = true
        try await requireEventually { model.canCopy && !model.lines.isEmpty }
        let original = try #require(model.translation)
        fixture.service.failure = .overloaded(nil)
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(model.source == .cloud && model.translation?.sourceText == model.text)
        model.copyShown()
        #expect(fixture.board.string(forType: .string) == original.text)
        fixture.service.failure = nil
        fixture.service.answer = ""
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(model.text == seed.text && model.translation?.text == original.text)
        #expect(fixture.service.targets == ["fr"])

        let gate = Gate()
        defer { gate.open() }
        fixture.service.translationGate = gate
        model.translationChoice = "de"
        try await requireEventually { gate.waiting }
        fixture.service.translationGate = nil
        model.readsInCloud = false
        #expect(model.translation == nil && !model.canCopy)
        try await requireEventually { model.translatedImage != nil }
        gate.open()
        try await requireEventually { gate.returned }
        #expect(model.translation?.units.first?.text == Self.line.text && model.translation?.choice == "de")
        model.copyShown()
        #expect(fixture.board.string(forType: .string) == model.translation?.text)
        #expect(fixture.board.string(forType: .string) != original.text)
    }

    @Test(arguments: [false, true])
    func hiddenTranslationRefreshesAfterRefinementAndFormulaMerge(refinerFirst: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        let refiner = Gate(), elements = Gate()
        defer { model.unload(); refiner.open(); elements.open() }
        let refined = OCRLine(text: "The book is under a chair.", box: Self.line.box.offsetBy(dx: 12, dy: 0), confidence: 1)
        let formula = FormulaMerge.Formula(kind: .display, box: CGRect(x: 10, y: 80, width: 90, height: 24), latex: "x^2")
        let pack = TextRecognitionWindowController.Elements(
            read: { _, _ in
                await elements.wait()
                return .init(formulas: [formula])
            },
            merge: { lines, _, _ in lines + [OCRLine(text: "$$x^2$$", box: formula.box, confidence: 1, math: .display)] }
        )
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(), elements: pack, secondReadingRefiner: { _, _ in
            await refiner.wait()
            return [refined]
        })
        try await requireEventually { refiner.waiting && elements.waiting }
        model.translates = true
        try await requireEventually { model.translatedImage != nil }
        let initial = model.translatedImage
        model.translates = false
        model.translates = true
        #expect(initial === model.translatedImage && fixture.service.targets == ["fr"])
        model.translates = false
        if refinerFirst {
            refiner.open()
            try await requireEventually { model.lines == [refined] }
            model.translates = true
            try await requireEventually { model.translatedImage != nil }
            #expect(model.translation?.units.first?.text == refined.text && model.translatedImage !== initial)
            model.translates = false
        }
        elements.open()
        try await requireEventually { !model.formulas.isEmpty }
        refiner.open()
        try await requireEventually { refiner.returned }
        model.translates = true
        try await requireEventually { model.translatedImage != nil }
        #expect(model.translation?.units.first?.text == (refinerFirst ? refined.text : Self.line.text))
        #expect(model.translation?.units.last?.skip == .formula)
        #expect(model.translatedImage !== initial)
        model.copyShown()
        #expect(fixture.board.string(forType: .string)?.hasSuffix("$$x^2$$") == true)
    }

    @Test func cloudCellEditsDoNotBlockLocalTableRefinementOrSwallowLocalUndo() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        let gate = Gate()
        defer { model.unload(); gate.open() }
        let local = OCRTable(rows: [["before"]], cellBoxes: [[Self.line.box]])
        let after = OCRLine(text: "after", box: Self.line.box, confidence: 1)
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [local]), secondReadingRefiner: { _, _ in
            await gate.wait()
            return [after]
        }, seededCloudReading: Self.seed)
        try await requireEventually { gate.waiting }
        model.updateTableCell(source: .cloud, tableIndex: 0, row: 1, column: 1, value: "140")
        gate.open()
        try await requireEventually { model.lines == [after] }
        model.readsInCloud = false
        #expect(model.copyTable(as: .csv) && fixture.board.string(forType: .string) == "after")
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.updateTableCell(source: .device, tableIndex: 0, row: 0, column: 0, value: "local", undoManager: undo)
        undo.endUndoGrouping()
        model.readsInCloud = true
        #expect(model.currentTable?.rows[1][1] == "140")
        model.confirmDiscardEdits = { true }
        model.retryCloudReading()
        try await requireEventually { !model.isReadingInCloud }
        #expect(undo.canUndo)
        undo.undo()
        model.readsInCloud = false
        #expect(model.currentTable?.rows == [["after"]] && !model.shownTableIsEdited)
    }

    @Test(arguments: [false, true])
    func lateChartCannotMoveAnActiveCellToTheNextTable(editLocal: Bool) async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        let gate = Gate()
        defer { model.unload(); gate.open() }
        let lines = [
            OCRLine(text: "Region Q1", box: CGRect(x: 10, y: 40, width: 200, height: 20), confidence: 1),
            OCRLine(text: "North 100", box: CGRect(x: 10, y: 70, width: 200, height: 20), confidence: 1),
        ]
        let first = OCRTable(rows: [["Region Q1"], ["North 100"]], cellBoxes: [[lines[0].box], [lines[1].box]])
        let chart = TableMerge.Table(kind: .chart, box: CGRect(x: 8, y: 36, width: 210, height: 58),
                                     rows: [["Region", "Q1"], ["North", "100"]], isWhole: true)
        let pack = TextRecognitionWindowController.Elements(
            read: { _, _ in await gate.wait(); return .init(tables: [chart]) },
            merge: { lines, _, _ in lines }
        )
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(lines, tables: [first, Self.second]),
                   elements: pack, seededCloudReading: editLocal ? nil : Self.seed)
        try await requireEventually { gate.waiting && model.visionTables.count == 2 }
        model.pane = .table
        let undo = UndoManager()
        undo.groupsByEvent = false
        var pending = editLocal
        model.commitPendingTableEdit = { [weak model] in
            guard pending else { return }
            pending = false
            undo.beginUndoGrouping()
            model?.updateTableCell(source: .device, tableIndex: 0, row: 1, column: 0, value: "Draft", undoManager: undo)
            undo.endUndoGrouping()
        }
        if !editLocal {
            model.updateTableCell(source: .cloud, tableIndex: 0, row: 1, column: 1, value: "130")
        }
        gate.open()
        try await requireEventually { model.lines.contains(where: \.isTableRow) }
        if editLocal {
            #expect(!pending && model.currentTable?.rows[1][0] == "Draft" && model.tables.last == Self.second)
            model.commitPendingTableEdit?() // Late focus loss is a no-op.
            undo.undo()
            #expect(model.tables == [first, Self.second])
        } else {
            #expect(model.shownTableIsEdited && model.currentTable?.rows[1][1] == "130")
            model.readsInCloud = false
            #expect(model.tables == [Self.second, OCRTable(rows: chart.rows)])
            model.tableIndex = 1
            #expect(model.copyTable(as: .csv) && fixture.board.string(forType: .string) == "Region,Q1\r\nNorth,100")
        }
    }

    @Test func repeatedConfirmationCancelsEveryPreviousReset() throws {
        let table = OCRCopyFeedback<TextRecognitionModel.TableFormat>()
        table.show(.csv)
        let initial = try #require(table.reset)
        table.show(.csv)
        #expect(initial.isCancelled && table.format == .csv)
        let repeated = try #require(table.reset)
        table.show(.tsv)
        #expect(repeated.isCancelled && table.format == .tsv)
        table.show(nil)
        #expect(table.format == nil && table.reset == nil)

        let item = OCRCopyFeedback<String>()
        for format in ["item", "latex", "mathML"] {
            item.show(format)
            let reset = try #require(item.reset)
            item.show(format)
            #expect(reset.isCancelled && item.format == format)
        }
        item.show(nil)
    }

    private final class RejectingPasteboard: OCRPasteboard {
        var items = 0
        var images = 0
        func writeOCRItem(_ item: NSPasteboardItem) -> Bool { items += 1; return false }
        func writeOCRImage(_ image: CGImage, png: Data) -> Bool { images += 1; return false }
    }

    @Test func failedPublicationDoesNotShowSuccessForAnyCopyAction() async throws {
        let fixture = try Fixture()
        let board = RejectingPasteboard()
        let model = fixture.panel(pasteboard: board)
        defer { model.unload() }
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [Self.first]))
        try await requireEventually { model.phase == .ready }
        model.copyText()
        #expect(!model.copied && model.notice != nil)
        #expect(!model.copy("link"))
        #expect(!model.copyFormula("x^2") && !model.copyFormulaAsMathML("x^2"))
        #expect(!model.copyTable(as: .csv))
        model.pane = .table
        model.copyShown()
        #expect(!model.copied && board.items == 6)
        model.translates = true
        try await requireEventually { model.translatedImage != nil }
        model.copyShown()
        model.copyTranslatedImage()
        #expect(!model.copied && board.items == 7 && board.images == 1)
        let lens = TranslationLens(pasteboard: board)
        #expect(!lens.copy("translation") && !lens.copyImage(fixture.image, scale: 1))
        #expect(board.items == 8 && board.images == 2)
    }

    @Test func pictureReplacementResetsOnlyAcceptedCopyFeedbackAndFlushesOneCell() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(tables: [Self.first]))
        try await requireEventually { model.phase == .ready }
        var commits = 0
        model.commitPendingTableEdit = { [weak model] in
            commits += 1
            model?.updateTableCell(source: .device, tableIndex: 0, row: 1, column: 1, value: "130")
        }
        model.pane = .table
        model.copyShown()
        #expect(commits == 1 && model.copied && fixture.board.string(forType: .string)?.contains("130") == true)
        model.commitPendingTableEdit = nil
        model.confirmDiscardEdits = { false }
        #expect(!model.load(image: fixture.image, scale: 1, analyze: Self.analysis()))
        #expect(model.copied)
        model.confirmDiscardEdits = { true }
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis())
        #expect(!model.copied && model.copiedReset == nil)
        try await requireEventually { model.phase == .ready }
        model.copyText()
        #expect(model.copied)
        model.unload()
        #expect(!model.copied && model.copiedReset == nil)
    }

    @Test func mixedFormulaRowsKeepEscapedDollarsPricesAndJoinedUnicodeProse() {
        let prose = "🎟️ €4, "
        let row = #"Tickets $5 to $10, \$x^2$ costs $3. Solve $x^2$ and $y_1$, then $a+\$b$."#
        let lines = [OCRLine(text: prose, box: .zero, confidence: 1), OCRLine(text: row, box: .zero, confidence: 1, math: .inline)]
        let ranges = [NSRange(location: 0, length: prose.utf16.count), NSRange(location: prose.utf16.count, length: row.utf16.count)]
        let formulas = ["x^2", "y_1,", #"a+\$b"#].map { FormulaMerge.Formula(kind: .inline, box: .zero, latex: $0) }
        let text = prose + row
        let result = TextRecognitionModel.formatFormulas(in: text, lines: lines, edited: false, delimiter: .inlineParen,
                                                        lineRanges: ranges, formulas: formulas)
        #expect(result == prose + #"Tickets $5 to $10, \$x^2$ costs $3. Solve \(x^2\) and \(y_1\), then \(a+\$b\)."#)
        #expect(TextRecognitionModel.formatFormulas(in: text, lines: lines, edited: true, delimiter: .inlineParen,
                                                   lineRanges: ranges, formulas: formulas) == text)
    }

    @Test func incompleteCloudAnswerHasItsOwnAnnouncement() {
        let provider = CloudModel.Preset.anthropic.makeModel()
        var complete = Self.seed
        complete.isComplete = true
        let success = TextRecognitionModel.cloudAnnouncement(for: complete, with: provider)
        let partial = TextRecognitionModel.cloudAnnouncement(for: Self.seed, with: provider)
        #expect(success != partial && success.contains(provider.displayName) && partial.contains(provider.displayName))
        complete.text = ""
        let empty = TextRecognitionModel.cloudAnnouncement(for: complete, with: provider)
        complete.isComplete = false
        #expect(empty != partial && TextRecognitionModel.cloudAnnouncement(for: complete, with: provider) == partial)
    }

    @Test func emptyTruncationPreservesLocalTextAndCanBeRetried() async throws {
        let fixture = try Fixture()
        let model = fixture.panel()
        defer { model.unload() }
        let empty = CloudReading(text: "", model: "test", isComplete: false)
        model.load(image: fixture.image, scale: 1, analyze: Self.analysis(), seededCloudReading: empty)
        try await requireEventually { model.phase == .ready }
        #expect(model.source == .device && model.text == Self.line.text)
        model.readsInCloud = false
        model.readsInCloud = true
        guard case .read(let result) = model.cloud else { Issue.record("Empty answer was not cached"); return }
        #expect(!result.reading.isComplete && fixture.service.readings.isEmpty)
        model.retryCloudReading()
        try await requireEventually { model.source == .cloud }
        #expect(fixture.service.readings.count == 1 && model.text == fixture.service.answer)
    }
}
