import AppKit
import CoreGraphics
import Foundation
import OMSDesign
import Observation
import OMSCore
import OMSOCR
import OSLog
import SwiftUI
// The framework predates strict concurrency; its sessions are handed to the view that asked for them.
@preconcurrency import Translation
import UniformTypeIdentifiers

@MainActor
@Observable
final class TextRecognitionModel {
    enum Phase: Equatable {
        case loading
        case ready
        case empty
        /// `canRetry`: reading again may help, as after a timeout; a file that is no image will not.
        case failed(title: String, message: String, canRetry: Bool)
    }

    enum Pane: Hashable {
        case text
        case table
    }

    enum TableFormat {
        case markdown
        case csv
        case tsv
    }

    /// Whose reading the text side shows.
    enum TextSource: Hashable {
        /// Vision's, with the model packs', on this Mac.
        case device
        case handwriting
        /// The cloud model's.
        case cloud
    }

    /// Reading with the cloud model, for the picture shown.
    enum CloudState: Equatable {
        case idle
        /// Sent, and `characters` of the answer have come.
        case reading(characters: Int)
        case read(CloudResult)
        case failed(message: String, canRetry: Bool)
    }

    struct CloudResult: Equatable {
        /// The service asked, independent of the model name returned in the answer.
        let provider: CloudModel
        let reading: CloudReading
        /// The Markdown tables in its text.
        var tables: [OCRTable]
    }

    /// A translation of what was read, for one choice of target.
    struct Translation {
        /// The setting it was made for: a language, or empty for automatic.
        let choice: String
        let outcome: Translator.Outcome
        let units: [TranslationUnit]
        /// Unit by unit, one to a line: translated where it was, as read where not.
        let text: String
        /// The parts of `text` that were translated (UTF-16), in the target language.
        let translated: [NSRange]
        /// The image with the translation drawn over its text; nil when nothing was translated or text-only.
        let image: CGImage?
        /// True when translating Cloud OCR output or manually edited text without bounding-box overlay rendering.
        let isTextOnly: Bool
        /// Snapshot of the text translated when `isTextOnly` is true, so edits invalidate the cache.
        let sourceText: String?
        /// The selected provider when this reading began. `cloudTranslation` says whether it was used.
        let cloudModel: CloudModel?

        var overlayUnavailable: Bool { !isTextOnly && !outcome.translations.isEmpty && image == nil }
    }

    /// What the cloud model made of the last translation it was asked for.
    enum CloudTranslationState: Equatable {
        case translated(CloudModel)
        /// It couldn't, and this Mac translated instead: why, and whether asking again may help.
        case failed(CloudModel, message: String, canRetry: Bool)

        /// How the log names it.
        var logName: String {
            switch self {
            case .translated: "translated"
            case .failed: "failed"
            }
        }
    }

    /// What a found item's button does, named for what the item is.
    struct Action {
        let title: Text
        let symbol: String
        let perform: () -> Void
    }

    @ObservationIgnored var onTextRecognized: (() -> Void)?
    @ObservationIgnored private var reportedReading = false

    private(set) var image: CGImage?
    private(set) var allowsCloud = true
    var notice: String?
    /// Keep the image as it was at the first crop. Only rotate its full bitmap when restoring it.
    private(set) var fullImage: CGImage?
    private var croppedQuarterTurns: Int?
    var isCropped: Bool { croppedQuarterTurns != nil }
    private(set) var scale: CGFloat = 1
    private(set) var phase: Phase = .loading
    private(set) var lines: [OCRLine] = []
    /// Vision's lines (with formulas merged, before VLM `TableMerge` collapses table cells into wide rows) so
    /// in-place translation can still translate table cells individually.
    @ObservationIgnored private(set) var translationLines: [OCRLine] = []
    /// Vision can still be loading, empty or failed while a different reading is ready.
    @ObservationIgnored private var devicePhase: Phase = .loading
    /// The tables Vision read.
    private(set) var visionTables: [OCRTable] = []
    private(set) var codes: [OCRCode] = []
    /// The formulas found by the formula pack for the current image.
    private(set) var formulas: [FormulaMerge.Formula] = []
    private(set) var isCode = false
    /// The text in the editor.
    private(set) var text = ""
    /// Bumped whenever the model, not the person, replaces the text; the editor applies it undoably.
    private(set) var revision = 0
    /// Set to `revision` when a background refinement (L2 / elements) replaces unedited text so the editor keeps scroll and selection.
    private(set) var preserveViewStateRevision = 0
    /// Where each line is in `text`, until the person edits it.
    private(set) var lineRanges: [NSRange] = []
    /// The editor may be unmounted when a different reading arrives. Keep drafts with their reading.
    private var drafts: [TextSource: String] = [:]
    var edited: Bool { drafts[source] != nil }
    private(set) var editorSession = UUID() {
        didSet { editorIsActive = false }
    }
    /// A reading's tables as they were read, kept from its first cell edit so Revert can bring them back.
    private var deviceTablesAsRead: [OCRTable]?
    private var cloudTablesAsRead: [OCRTable]?
    private let deviceTableHistory = TableHistory()
    private let cloudTableHistory = TableHistory()
    /// Flushes any active inline cell edit in `TablePreview` before copying, exporting, or switching context.
    @ObservationIgnored var commitPendingTableEdit: (() -> Void)?
    private(set) var items: [DetectedItem] = []
    /// Bumped when a line is picked on the image: the editor takes focus, so the selection is live and
    /// ⌘C copies it.
    private(set) var focusRequest = 0
    var selection = NSRange(location: 0, length: 0)
    /// Whether the editor draws its selection as active (first responder in the key window). The boxes
    /// on the image follow it, so the two never disagree.
    var editorIsActive = false
    var hoveredLine: Int?
    var hoveredCode: Int?
    var pane: Pane = .text
    var tableIndex = 0
    var copied = false
    /// A window's actual line-break choice, independent of display wrapping and the saved default.
    var joinLines: Bool {
        didSet { if joinLines != oldValue, source == .device, !edited { regenerate() } }
    }
    /// A window's display choice; changing it never rewrites the text or the saved default.
    var wrapsText: Bool

    /// Whether the translation is shown in place of the text as read.
    var translates = false {
        didSet { if translates != oldValue { translatesChanged() } }
    }
    private var targetChoice: String
    private var cachedTranslation: Translation?
    var translation: Translation? {
        guard let cachedTranslation, cachedTranslation.cloudModel == translationCloudModel else { return nil }
        return cachedTranslation
    }
    @ObservationIgnored private var translationProvider: CloudModel?
    private(set) var isTranslating = false
    private(set) var translationFailed = false
    /// What the cloud model made of the last translation, when one was asked; nil when this Mac alone translated.
    private(set) var cloudTranslation: CloudTranslationState?
    /// The languages offered as targets, loaded when first needed.
    private(set) var targets: [Locale.Language] = []
    /// A language to download: the view hands it to the system, which asks the person first.
    var download: TranslationSession.Configuration?
    /// The download asked for last, known apart from any asked for before it, and whoever asked for it from outside the
    /// window, to be told whether its languages came in.
    @ObservationIgnored private var downloadRequest: (id: UUID, finished: [(Bool) -> Void])?

    /// How many formulas and tables the packs found and are reading, once they said; nil when none are being read.
    private(set) var beingRead: TextRecognitionWindowController.Elements.Counts?

    /// The cloud model the toolbar's Read with reads with, read dynamically from `CloudModelStore` so
    /// changes made in Settings apply immediately even while this window is already open.
    var cloudModel: CloudModel? {
        cloudSetup?.store.usableModel
    }
    /// The toolbar and status always describe the request or reading on screen.
    private var activeCloudModel: CloudModel?
    var panelCloudModel: CloudModel? { activeCloudModel ?? cloudModel }
    private var cloudResult: CloudResult?
    /// Progress, failure, or an empty answer from a retry never replaces a usable reading.
    private var cloudAttempt: CloudState?
    var cloud: CloudState {
        if let cloudAttempt { return cloudAttempt }
        if let cloudResult, cloudResult.provider == panelCloudModel { return .read(cloudResult) }
        return .idle
    }
    @ObservationIgnored let cloudSetup: TextRecognitionWindowController.Cloud?
    @ObservationIgnored private var cloudTask: Task<Void, Never>?
    @ObservationIgnored private var cloudRequest: UUID?
    @ObservationIgnored private var providerObservation: Task<Void, Never>?
    /// Returns the delimiter used to format recognized LaTeX formulas when copied.
    @ObservationIgnored var formulaDelimiter: () -> FormulaDelimiter
    /// Optional hook wired by the app to open a newly pasted or dropped image with full coordinator setup.
    @ObservationIgnored var onOpenImage: ((CGImage, CGFloat, String) -> Void)?
    /// Optional hook wired by the app to create a fresh analyzer (without cached lines or screen place) after rotating or cropping.
    @ObservationIgnored var freshAnalyzer: (() -> (@Sendable (CGImage) async throws -> TextAnalysis))?
    /// Optional hook wired by the app to create a fresh L2 refiner (without stale screen coordinates) after rotating or cropping.
    @ObservationIgnored var freshSecondReadingRefiner: (() -> (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])?)?
    @ObservationIgnored var freshElements: (() -> TextRecognitionWindowController.Elements?)?
    var localHandwritingReader: (@Sendable (CGImage) async throws -> String)?
    private(set) var isReadingHandwriting = false
    private var handwritingText: String?
    @ObservationIgnored private var handwritingTask: Task<Void, Never>?
    /// Prompts before replacing edited text when a new image is loaded into this singleton window.
    @ObservationIgnored var confirmDiscardEdits: (@MainActor () -> Bool)?

    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored private let translator: Translator
    @ObservationIgnored let pasteboard: any OCRPasteboard
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var importRevision = 0
    @ObservationIgnored private var analysis: Task<Void, Never>?
    @ObservationIgnored private var secondReadingTask: Task<Void, Never>?
    @ObservationIgnored var copiedReset: Task<Void, Never>?
    @ObservationIgnored private var elements: TextRecognitionWindowController.Elements?
    /// Finds and reads the formulas, tables, and charts, from the time the image is shown, beside Vision's reading.
    @ObservationIgnored private var elementReading: Task<TextRecognitionWindowController.Elements.Found, Never>?
    /// Puts them into the text once both are done.
    @ObservationIgnored private var elementMerge: Task<Void, Never>?
    /// Counts the images loaded, so word from a reading of an earlier one is let go.
    @ObservationIgnored private var generation = 0

    init(
        settings: SettingsStore, translator: Translator, cloud: TextRecognitionWindowController.Cloud? = nil,
        pasteboard: any OCRPasteboard = NSPasteboard.general
    ) {
        self.settings = settings
        targetChoice = settings.translationTarget
        self.translator = translator
        self.pasteboard = pasteboard
        joinLines = !settings.textRecognitionKeepsLineBreaks
        wrapsText = settings.textRecognitionWrapsText
        cloudSetup = cloud
        formulaDelimiter = { settings.formulaDelimiter }
        if cloud != nil {
            providerObservation = Task { [weak self] in
                for await _ in observeValuesUntilNil({ [weak self] in
                    self.map { ($0.cloudModel, $0.translationCloudModel) }
                }) {
                    self?.reconcileProviders()
                }
            }
        }
    }

    isolated deinit {
        providerObservation?.cancel()
        importTask?.cancel()
    }

    @discardableResult
    func load(
        image: CGImage, scale: CGFloat, analyze: @escaping @Sendable (CGImage) async throws -> TextAnalysis,
        elements: TextRecognitionWindowController.Elements? = nil,
        secondReadingRefiner: (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])? = nil,
        seededCloudReading: CloudReading? = nil, seededCloudModel: CloudModel? = nil, allowsCloud: Bool = true,
        recognizedElements: TextRecognitionWindowController.RecognizedElements? = nil
    ) -> Bool {
        loadInternal(
            image: image, scale: scale, analyze: analyze, elements: elements,
            secondReadingRefiner: secondReadingRefiner ?? TextRecognitionWindowController.secondReadingRefiner,
            options: .init(allowsCloud: allowsCloud, seededCloudReading: seededCloudReading,
                           seededCloudModel: seededCloudModel, recognizedElements: recognizedElements)
        )
    }

    private struct LoadOptions {
        var croppedQuarterTurns: Int?
        var allowsCloud: Bool
        var automaticallyReadsCloud = true
        var seededCloudReading: CloudReading?
        var seededCloudModel: CloudModel?
        var recognizedElements: TextRecognitionWindowController.RecognizedElements?
    }

    @discardableResult
    private func loadInternal(
        image: CGImage, scale: CGFloat, analyze: @escaping @Sendable (CGImage) async throws -> TextAnalysis,
        elements: TextRecognitionWindowController.Elements?,
        secondReadingRefiner loadRefiner: (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])?,
        options: LoadOptions
    ) -> Bool {
        cancelImport()
        commitPendingTableEdit?()
        if self.image != nil, !drafts.isEmpty || tableEdited {
            let replacing = generation
            let request = importRevision
            guard mayDiscardEdits(openingImage: true), generation == replacing, importRevision == request else { return false }
        }
        analysis?.cancel()
        self.elements = elements
        allowsCloud = options.allowsCloud
        // Commit orientation together with the pixels, after the user has accepted replacing edits.
        croppedQuarterTurns = options.croppedQuarterTurns
        if !isCropped { fullImage = image }
        self.image = image
        self.scale = max(scale, 1)
        phase = .loading
        clearResults()
        targetChoice = settings.translationTarget
        if translates { translationProvider = translationCloudModel }
        generation += 1
        let generation = generation
        readCloudIfNeeded(options)
        let recognizedElements = options.recognizedElements
        let reading = (recognizedElements == nil ? elements : nil).map { elements in
            Task { [weak self] in
                await elements.read(image) { counts in
                    Task { @MainActor in self?.elementsFound(counts, generation: generation) }
                }
            }
        }
        elementReading = reading
        analysis = Task { [weak self] in
            let probe = LatencyProbe("ocr.analyze")
            do {
                let result = try await analyze(image)
                probe.end()
                guard !Task.isCancelled, let self, self.generation == generation else { return }
                applyDeviceReading(result, recognizedElements: recognizedElements)
                if recognizedElements == nil, let loadRefiner, !result.result.lines.isEmpty {
                    startSecondReading(refiner: loadRefiner, image: image, initialLines: result.result.lines, generation: generation)
                }
                var found = reading
                // A photograph of a page Vision read put straight: its tables and formulas are read on it straightened too.
                if let reading, let elements, let how = result.result.straightening, let picture = await how.drawn(from: image) {
                    guard !Task.isCancelled, self.generation == generation else { return }
                    reading.cancel()
                    let again = Task { [weak self] in
                        await elements.read(picture) { counts in
                            Task { @MainActor in self?.elementsFound(counts, generation: generation) }
                        }.original(through: how)
                    }
                    elementReading = again
                    found = again
                }
                if let found, let elements { putElementsIn(found, with: elements, image: image, generation: generation) }
            } catch {
                guard !Task.isCancelled, let self, self.generation == generation else { return }
                reading?.cancel()
                applyDeviceFailure(error)
            }
        }
        return true
    }

    private func readCloudIfNeeded(_ options: LoadOptions) {
        guard options.allowsCloud, let model = cloudModel else { return }
        if let reading = options.seededCloudReading {
            // A captured picture may have waited on its card while the service changed.
            guard options.seededCloudModel == nil || options.seededCloudModel == model else { return }
            activeCloudModel = model
            acceptCloudReading(reading, with: model)
        } else if options.automaticallyReadsCloud, cloudSetup?.store.readsInPanel == true {
            readsInCloud = true
        }
    }

    private func applyDeviceReading(_ result: TextAnalysis, recognizedElements: TextRecognitionWindowController.RecognizedElements?) {
        let merge = recognizedElements?.tableMerge
        lines = merge?.lines ?? result.result.lines
        translationLines = recognizedElements?.translationLines ?? result.result.lines
        formulas = recognizedElements?.formulas ?? []
        let tables = recognizedElements?.visionTables ?? result.tables
        visionTables = merge.map { TableMerge.tables(tables, after: $0) } ?? tables
        codes = result.codes
        let hasText = lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } || !formulas.isEmpty
        if hasText || !visionTables.isEmpty { reportReading() }
        devicePhase = hasText || !codes.isEmpty || !visionTables.isEmpty ? .ready : .empty
        if source == .device {
            regenerate()
            phase = devicePhase
            refreshTranslation()
        }
        Log.capture.notice("OCR panel read \(self.lines.count, privacy: .public) lines, \(self.visionTables.count, privacy: .public) tables, \(self.codes.count, privacy: .public) codes, \(self.items.count, privacy: .public) links and contacts")
    }

    private func applyDeviceFailure(_ error: any Error) {
        beingRead = nil
        // The details go to the log; the panel says what they mean.
        Log.capture.error("OCR panel failed: \(String(describing: error), privacy: .public)")
        let failure: Phase = .failed(
            title: String(localized: "Couldn’t read this image", bundle: .module),
            message: error as? OCRError == .timedOut
                ? String(localized: "Reading it took too long.", bundle: .module)
                : String(localized: "The text in it couldn’t be recognized.", bundle: .module),
            canRetry: true
        )
        devicePhase = failure
        if source == .device, !isReadingInCloud {
            phase = failure
        }
    }

    private func startSecondReading(
        refiner: @escaping @Sendable (CGImage, [OCRLine]) async -> [OCRLine],
        image: CGImage,
        initialLines: [OCRLine],
        generation: Int
    ) {
        secondReadingTask?.cancel()
        secondReadingTask = Task { [weak self] in
            let refined = await refiner(image, initialLines)
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            guard refined != initialLines else { return }
            self.lines = refined
            self.translationLines = refined
            refineDeviceTables { visionTables.map { $0.filled(from: refined) } }
            if devicePhase == .empty, !refined.isEmpty {
                devicePhase = .ready
                reportReading()
            }
            if !edited, source == .device {
                phase = devicePhase
                regenerate(preservingViewState: true)
                refreshTranslation()
            }
        }
    }

    private func mayDiscardEdits(openingImage: Bool = false) -> Bool {
        if let confirmDiscardEdits { return confirmDiscardEdits() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Replace edited text?", bundle: .module)
        if openingImage {
            alert.informativeText = String(localized: "Opening a new image will replace your edits in Recognized Text.", bundle: .module)
        }
        alert.addButton(withTitle: String(localized: "Replace", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        // Neither is the default, so Return discards nothing; Escape cancels.
        alert.buttons.first?.keyEquivalent = ""
        NSApp?.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    func rereadOnThisMac() {
        guard let image else { return }
        // The cloud model's reading is of this picture, which stays: Read with shows it again and sends nothing.
        var kept = cloudResult
        if let cloudTablesAsRead { kept?.tables = cloudTablesAsRead }
        guard readFresh(image, croppedQuarterTurns: croppedQuarterTurns, automaticallyReadsCloud: false) else { return }
        cloudResult = kept
    }

    /// Stops a handwriting reading still running. The text shown stays.
    func cancelHandwritingReading() {
        handwritingTask?.cancel()
        handwritingTask = nil
        isReadingHandwriting = false
    }

    /// Back from the handwriting reading to the text this Mac read first, without reading the picture again.
    func showStandardReading() {
        guard source == .handwriting, !edited else { return }
        commitPendingTableEdit?()
        handwritingText = nil
        sourceChanged()
    }

    func readHandwritingOnThisMac() {
        guard let image, let localHandwritingReader, !isReadingHandwriting else { return }
        let generation = generation
        isReadingHandwriting = true
        notice = nil
        handwritingTask = Task { [weak self] in
            do {
                let reading = try await localHandwritingReader(image)
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                isReadingHandwriting = false
                handwritingTask = nil
                guard !reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    showNotice(String(localized: "No handwriting found.", bundle: .module))
                    return
                }
                commitPendingTableEdit?()
                guard !edited && drafts[.handwriting] == nil || mayDiscardEdits(),
                      !Task.isCancelled, generation == self.generation else { return }
                drafts[source] = nil
                drafts[.handwriting] = nil
                stopCloudReading()
                activeCloudModel = nil
                handwritingText = reading
                sourceChanged()
                reportReading()
                announce(String(localized: "Handwriting read on this Mac.", bundle: .module))
            } catch {
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                isReadingHandwriting = false
                handwritingTask = nil
                showNotice(String(localized: "Couldn’t read the handwriting on this Mac.", bundle: .module))
            }
        }
    }

    func fail(_ failure: TextRecognitionWindowController.OpenFailure) {
        cancelImport()
        let title: String
        let message: String
        switch failure {
        case .unreadableFile:
            title = String(localized: "Couldn’t open this file", bundle: .module)
            message = String(localized: "It isn’t an image OhMyShot can read.", bundle: .module)
        case .noImageOnClipboard:
            title = String(localized: "No image on the clipboard", bundle: .module)
            message = String(localized: "Copy a picture or an image file, then try again.", bundle: .module)
        }
        if image == nil {
            phase = .failed(title: title, message: message, canRetry: false)
            announce(title)
        } else {
            showNotice("\(title)\n\(message)")
        }
    }

    func showNotice(_ message: String) {
        notice = message
        announce(message)
    }

    func unload() {
        analysis?.cancel()
        elements = nil
        generation += 1
        image = nil
        fullImage = nil
        croppedQuarterTurns = nil
        clearResults()
    }

    // MARK: Image transform, crop, drop & paste

    /// Rotates the current image 90° clockwise or counterclockwise and re-runs OCR cleanly.
    func rotateImage(clockwise: Bool) {
        guard let current = image else { return }
        let change: PictureChange = clockwise ? .rotateRight : .rotateLeft
        guard let rotated = change.apply(to: current) else { return }
        let turns = croppedQuarterTurns.map { ($0 + (clockwise ? 1 : 3)) % 4 }
        guard readFresh(rotated, croppedQuarterTurns: turns) else { return }
        announce(clockwise
            ? String(localized: "Rotated image right", bundle: .module)
            : String(localized: "Rotated image left", bundle: .module))
    }

    /// Crops the current image to `pixelRect` (in top-left pixel coordinates) and re-runs OCR on just that region.
    func cropImage(to pixelRect: CGRect) {
        guard let current = image else { return }
        let bounds = CGRect(x: 0, y: 0, width: current.width, height: current.height)
        let clamped = pixelRect.integral.intersection(bounds)
        guard !clamped.isNull, clamped.width >= 8, clamped.height >= 8,
              let cropped = current.cropping(to: clamped) else { return }
        guard readFresh(cropped, croppedQuarterTurns: croppedQuarterTurns ?? 0) else { return }
        announce(String(localized: "Recognizing selected area", bundle: .module))
    }

    /// Restores the full uncropped image and re-runs OCR on it.
    func restoreFullImage() {
        guard let turns = croppedQuarterTurns, let fullImage else { return }
        let restored: CGImage?
        switch turns {
        case 1: restored = PictureChange.rotateRight.apply(to: fullImage)
        case 2: restored = PictureChange.rotateRight.apply(to: fullImage).flatMap(PictureChange.rotateRight.apply)
        case 3: restored = PictureChange.rotateLeft.apply(to: fullImage)
        default: restored = fullImage
        }
        // Restoring can reveal content outside the selection. Read it on this Mac unless explicitly asked.
        guard let restored, readFresh(restored, croppedQuarterTurns: nil, automaticallyReadsCloud: false) else { return }
        if translates, translationCloudModel != nil { translates = false }
        announce(String(localized: "Restored full image", bundle: .module))
    }

    /// Recognizes an image from `pasteboard` directly in this window. Returns whether the pasteboard held an image.
    @discardableResult
    func pasteImage(from pasteboard: NSPasteboard = .general) -> Bool {
        pasteImage(PasteboardImage.read(pasteboard))
    }

    @discardableResult
    func pasteImage(_ content: PasteboardImage.Content?) -> Bool {
        guard let content else {
            fail(.noImageOnClipboard)
            return false
        }
        let source: String = if case .file(let url) = content {
            url.lastPathComponent
        } else {
            String(localized: "Clipboard", bundle: .module)
        }
        importImage(content, fallbackScale: NSScreen.main?.backingScaleFactor ?? 1, source: source)
        return true
    }

    /// Recognizes a dropped image file directly in this window.
    @discardableResult
    func openDroppedFile(at url: URL) -> Bool {
        guard ImageLoader.canLoad(url) else {
            fail(.unreadableFile)
            return false
        }
        importImage(.file(url), fallbackScale: 1, source: url.lastPathComponent)
        return true
    }

    /// Recognizes dropped image data directly in this window.
    func openDroppedImageData(_ data: Data, source: String) {
        importImage(.data(data), fallbackScale: NSScreen.main?.backingScaleFactor ?? 1, source: source)
    }

    /// Recognizes what was dropped: the file, or else the picture dropped as data. The data wins over a picture file
    /// that can't be read without asking, such as one in another app's container, unless it is the file's icon, as on
    /// the clipboard (`PasteboardImage.readAll`); the file is read all the same when the data doesn't come.
    @discardableResult
    func openDropped(file: NSItemProvider?, picture: NSItemProvider?) -> Task<Void, Never> {
        // Claim the drop synchronously. Providers can still call back after cancellation or window close.
        cancelImport()
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let content = await Self.droppedContent(file: file, picture: picture)
            guard !Task.isCancelled, let self else { return }
            importTask = nil
            switch content {
            case .file(let url): openDroppedFile(at: url)
            case .data(let data): openDroppedImageData(data, source: String(localized: "Dropped Image", bundle: .module))
            case nil: fail(.unreadableFile)
            }
            await importTask?.value
        }
        importTask = task
        return task
    }

    private static func droppedContent(file: NSItemProvider?, picture: NSItemProvider?) async -> PasteboardImage.Content? {
        var url: URL?
        if let file {
            guard let dropped = try? await file.fileURL(), !Task.isCancelled else { return nil }
            let dataBeside = picture.map { !$0.hasItemConformingToTypeIdentifier(UTType.icns.identifier) } ?? false
            guard dataBeside, ImageLoader.canLoad(dropped), !PasteboardImage.canReadWithoutAsking(dropped) else {
                return .file(dropped)
            }
            url = dropped
        }
        if let data = await picture?.pictureData() { return .data(data) }
        return url.map(PasteboardImage.Content.file)
    }

    private func cancelImport() {
        // A modal replacement prompt may run a newer import to completion before it returns.
        importRevision += 1
        importTask?.cancel()
        importTask = nil
    }

    private func importImage(_ content: PasteboardImage.Content, fallbackScale: CGFloat, source: String) {
        cancelImport()
        importTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let loaded = await Self.decodeImage(content, fallbackScale: fallbackScale)
            guard !Task.isCancelled, let self else { return }
            importTask = nil
            guard let loaded else {
                fail(.unreadableFile)
                return
            }
            openIncomingImage(loaded.image, scale: loaded.scale, source: source)
        }
    }

    @discardableResult
    private func readFresh(_ image: CGImage, croppedQuarterTurns: Int?, automaticallyReadsCloud: Bool = true) -> Bool {
        let nextElements = if let freshElements { freshElements() } else { elements }
        let refiner = if let freshSecondReadingRefiner { freshSecondReadingRefiner() } else {
            TextRecognitionWindowController.secondReadingRefiner
        }
        // A transform continues the current reading. In particular, rotating a restored page
        // must not re-enable automatic uploads after Full Image switched to on-device OCR.
        let continueCloud = automaticallyReadsCloud && readsInCloud && activeCloudModel == cloudModel
        return loadInternal(
            image: image, scale: scale, analyze: freshAnalyzer?() ?? makeFreshAnalyzer(), elements: nextElements,
            secondReadingRefiner: refiner,
            options: .init(croppedQuarterTurns: croppedQuarterTurns, allowsCloud: allowsCloud, automaticallyReadsCloud: continueCloud)
        )
    }

    func openIncomingImage(_ image: CGImage, scale: CGFloat, source: String) {
        if let onOpenImage {
            onOpenImage(image, scale, source)
        } else {
            load(image: image, scale: scale, analyze: freshAnalyzer?() ?? makeFreshAnalyzer(), elements: elements)
        }
    }

    private func makeFreshAnalyzer() -> @Sendable (CGImage) async throws -> TextAnalysis {
        var options = VisionPipeline.Options.configured(settings.ocrLanguages)
        options.timeout = .seconds(60)
        options.overallTimeout = .seconds(60)
        let pipeline = VisionPipeline(options: options)
        return { image in try await pipeline.analyze(image) }
    }

    @concurrent private nonisolated static func decodeImage(_ content: PasteboardImage.Content, fallbackScale: CGFloat) async -> ImageLoader.Loaded? {
        switch content {
        case .file(let url): ImageLoader.load(contentsOf: url, fallbackScale: fallbackScale)
        case .data(let data): ImageLoader.load(data: data, fallbackScale: fallbackScale)
        }
    }

    private func clearResults() {
        cancelImport()
        cancelHandwritingReading()
        handwritingText = nil
        notice = nil
        copiedReset?.cancel()
        copiedReset = nil
        copied = false
        reportedReading = false
        secondReadingTask?.cancel()
        secondReadingTask = nil
        clearTranslation()
        lines = []
        translationLines = []
        devicePhase = .loading
        visionTables = []
        codes = []
        formulas = []
        pane = .text
        tableIndex = 0
        hoveredLine = nil
        hoveredCode = nil
        // Cancelled, the reading ends its run of the text reader.
        elementReading?.cancel()
        elementReading = nil
        elementMerge?.cancel()
        elementMerge = nil
        beingRead = nil
        stopCloudReading()
        cloudResult = nil
        activeCloudModel = nil
        deviceTableHistory.invalidate()
        cloudTableHistory.invalidate()
        deviceTablesAsRead = nil
        cloudTablesAsRead = nil
        drafts.removeAll()
        editorSession = UUID()
        replaceText(with: TextAssembler.Assembly())
    }

    /// Line count appropriate for VoiceOver on the image pane: cloud readings have no Vision line boxes.
    var displayedLineCount: Int {
        if source != .device {
            return text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        }
        return lines.count
    }

    /// The text again from what was read, in the current line-break style; the cloud model's text as it gave it while
    /// that is shown. Undoable in the editor.
    func regenerate(preservingViewState: Bool = false) {
        if let draft = drafts[source] {
            replaceText(with: TextAssembler.Assembly(text: draft), preservingViewState: preservingViewState)
        } else if source == .cloud, let result = cloudResult {
            replaceText(with: TextAssembler.Assembly(text: result.reading.text), preservingViewState: preservingViewState)
        } else if source == .handwriting, let handwritingText {
            replaceText(with: TextAssembler.Assembly(text: handwritingText), preservingViewState: preservingViewState)
        } else {
            replaceText(with: TextAssembler.assembly(lines, options: .init(joinsWrappedLines: joinLines)), preservingViewState: preservingViewState)
        }
    }

    /// Drops the person's edits: the text as read, linked to the image again. Undoable in the editor.
    func revert() {
        drafts[source] = nil
        regenerate()
        refreshTranslation()
    }

    private func replaceText(with assembly: TextAssembler.Assembly, preservingViewState: Bool = false) {
        text = assembly.text
        lineRanges = assembly.lineRanges
        isCode = assembly.isCode
        if preservingViewState {
            let length = (assembly.text as NSString).length
            let location = min(selection.location, length)
            selection = NSRange(location: location, length: min(selection.length, length - location))
        } else {
            selection = NSRange(location: 0, length: 0)
        }
        items = TextDetector.items(in: text)
        revision += 1
        if preservingViewState {
            preserveViewStateRevision = revision
        }
    }

    /// The person typed: the text no longer lines up with the image, so lines stop selecting text.
    func textEdited(_ newText: String) {
        text = newText
        drafts[source] = newText
        items = TextDetector.items(in: newText)
        if translates { translates = false }
        clearTranslation()
    }

    /// Lines the text selection touches; none once the text was edited.
    var selectedLines: Set<Int> {
        guard !edited, selection.length > 0 else { return [] }
        return Set(lineRanges.indices.filter { NSIntersectionRange(lineRanges[$0], selection).length > 0 })
    }

    func selectLine(_ index: Int) {
        guard !edited, lineRanges.indices.contains(index) else { return }
        selection = lineRanges[index]
        focusRequest += 1
    }

    /// A late chart can reorder tables. Flush the visible cell while its original index is valid,
    /// then keep a local edit and its undo history intact. Cloud edits are independent.
    private func refineDeviceTables(_ update: () -> [OCRTable]) {
        guard deviceTablesAsRead == nil else { return }
        let refined = update()
        guard refined != visionTables else { return }
        if source != .cloud { commitPendingTableEdit?() }
        guard deviceTablesAsRead == nil else { return }
        deviceTableHistory.invalidate()
        visionTables = refined
        if source != .cloud, !refined.indices.contains(tableIndex) { tableIndex = 0 }
    }

    /// A separate target for each reading lets a cloud retry retire just its own Undo and Redo.
    private final class TableHistory {
        var id = UUID()
        let managers = NSHashTable<UndoManager>.weakObjects()

        func invalidate() {
            id = UUID()
            for manager in managers.allObjects { manager.removeAllActions(withTarget: self) }
            managers.removeAllObjects()
        }
    }

    private func history(for source: TextSource) -> TableHistory {
        source == .cloud ? cloudTableHistory : deviceTableHistory
    }

    func tableRevision(for source: TextSource) -> UUID { history(for: source).id }

    private func tables(for source: TextSource) -> [OCRTable] {
        source == .cloud ? cloudResult?.tables ?? [] : visionTables
    }

    var tables: [OCRTable] { tables(for: source) }

    var selectedTableIndex: Int { tables.indices.contains(tableIndex) ? tableIndex : 0 }

    var currentTable: OCRTable? {
        tables.isEmpty ? nil : tables[selectedTableIndex]
    }

    /// Updates a single cell in a specific reading source and table index, optionally registering Undo.
    func updateTableCell(
        source targetSource: TextSource,
        tableIndex targetIndex: Int?,
        row: Int,
        column: Int,
        value: String,
        undoManager: UndoManager? = nil
    ) {
        let tables = tables(for: targetSource)
        let index = targetIndex ?? (tables.indices.contains(tableIndex) ? tableIndex : 0)
        guard tables.indices.contains(index), tables[index].rows.indices.contains(row), column >= 0 else { return }
        var table = tables[index]
        let count = table.rows[row].count
        guard value != (column < count ? table.rows[row][column] : "") else { return }
        if column >= count {
            guard table.rows.contains(where: { $0.indices.contains(column) }) else { return }
            table.rows[row].append(contentsOf: repeatElement("", count: column - count + 1))
        }
        table.rows[row][column] = value
        setTable(table, at: index, source: targetSource, undoManager: undoManager)
    }

    private var originalTable: OCRTable? {
        let original = source == .cloud ? cloudTablesAsRead : deviceTablesAsRead
        guard let original, original.indices.contains(selectedTableIndex) else { return nil }
        return original[selectedTableIndex]
    }

    var shownTableIsEdited: Bool {
        guard let originalTable else { return false }
        return originalTable != currentTable
    }

    private var cloudTablesEdited: Bool {
        if let cloudTablesAsRead { return cloudTablesAsRead != cloudResult?.tables }
        return false
    }

    /// Replacing a picture also replaces edits to tables that aren't selected.
    var tableEdited: Bool {
        if let deviceTablesAsRead, deviceTablesAsRead != visionTables { return true }
        return cloudTablesEdited
    }

    func revertTables(undoManager: UndoManager? = nil) {
        commitPendingTableEdit?()
        guard let originalTable else { return }
        setTable(originalTable, at: selectedTableIndex, source: source, undoManager: undoManager)
    }

    private func setTable(_ table: OCRTable, at index: Int, source: TextSource, undoManager: UndoManager?) {
        let tables = tables(for: source)
        guard tables.indices.contains(index), tables[index] != table else { return }
        let previous = tables[index]
        if source == .cloud {
            if cloudTablesAsRead == nil { cloudTablesAsRead = tables }
            cloudResult?.tables[index] = table
        } else {
            if deviceTablesAsRead == nil { deviceTablesAsRead = tables }
            visionTables[index] = table
        }
        guard let undoManager else { return }
        let history = history(for: source)
        let revision = history.id
        history.managers.add(undoManager)
        undoManager.registerUndo(withTarget: history) { [weak self, weak undoManager] target in
            guard revision == target.id else { return }
            self?.setTable(previous, at: index, source: source, undoManager: undoManager)
        }
    }

    /// The panes the toolbar offers; none when there is only one.
    var panes: [Pane] {
        guard !translates, phase == .ready, !tables.isEmpty else { return [] }
        return [.text, .table]
    }

    // MARK: Formulas, tables, and charts

    /// The text reader said how many formulas and tables it found: while it reads them, the panel says so.
    private func elementsFound(_ counts: TextRecognitionWindowController.Elements.Counts, generation: Int) {
        guard generation == self.generation, elementReading != nil else { return }
        beingRead = counts.formulas + counts.tables > 0 ? counts : nil
    }

    /// Once Vision's reading is shown and the formulas, tables, and charts are read, puts them into the lines, and the
    /// text: formulas as LaTeX (`FormulaMerge`), tables and charts a row a line in place of Vision's lines and tables there
    /// where they bear themselves out (`TableMerge`). Text the person edited meanwhile stays as it is; Revert brings the
    /// text with them.
    private func putElementsIn(
        _ reading: Task<TextRecognitionWindowController.Elements.Found, Never>, with elements: TextRecognitionWindowController.Elements, image: CGImage,
        generation: Int
    ) {
        elementMerge = Task { [weak self] in
            let probe = LatencyProbe("ocr.panel-formulas")
            let started = ContinuousClock.now
            let found = await reading.value
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            guard !found.formulas.isEmpty || !found.tables.isEmpty else {
                elementReading = nil
                beingRead = nil
                return
            }
            // Stop any still-running L2 refinement before merging elements so it cannot race with `elements.merge`.
            secondReadingTask?.cancel()
            secondReadingTask = nil
            let baseLines = lines
            let withFormulas = found.formulas.isEmpty ? baseLines : await elements.merge(baseLines, found.formulas, image)
            probe.end()
            guard !Task.isCancelled, self.generation == generation else { return }
            let previousInput = deviceTranslationLines
            translationLines = withFormulas
            var merged = withFormulas
            var taken = 0
            if !found.tables.isEmpty {
                let tables = TableMerge.merged(merged, with: found.tables, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                merged = tables.lines
                refineDeviceTables { TableMerge.tables(visionTables, after: tables) }
                taken = tables.taken.count
                if tables.cutRows > 0 {
                    Log.capture.notice("OCR panel left \(tables.cutRows, privacy: .public) table rows the picture's edge cut as Vision read them")
                }
                for (index, refusal) in tables.refused {
                    Log.capture.notice("OCR panel kept Vision's reading of \(found.tables[index].kind.rawValue, privacy: .public) \(index, privacy: .public): \(refusal.rawValue, privacy: .public)")
                }
            }
            elementReading = nil
            beingRead = nil
            formulas = found.formulas
            Log.capture.notice("OCR panel put \(found.formulas.count, privacy: .public) formulas and \(taken, privacy: .public) of \(found.tables.count, privacy: .public) tables into its text, \(String(describing: ContinuousClock.now - started), privacy: .public) after Vision's reading")
            lines = merged
            if !lines.isEmpty || !visionTables.isEmpty {
                reportReading()
                if devicePhase == .empty { devicePhase = .ready }
            }
            if !edited, source == .device {
                phase = devicePhase
                regenerate(preservingViewState: true)
                if previousInput != deviceTranslationLines { refreshTranslation() }
            }
            switch (found.formulas.isEmpty, taken == 0) {
            case (false, true): announce(String(localized: "Formulas read", bundle: .module))
            case (true, false): announce(String(localized: "Tables read", bundle: .module))
            case (false, false): announce(String(localized: "Formulas and tables read", bundle: .module))
            case (true, true): break
            }
        }
    }

    // MARK: Cloud model

    var source: TextSource {
        if let cloudResult, cloudResult.provider == activeCloudModel, !cloudResult.reading.text.isEmpty { return .cloud }
        return handwritingText == nil ? .device : .handwriting
    }

    var readsInCloud: Bool {
        get { activeCloudModel != nil }
        set { setReadsInCloud(newValue) }
    }

    var isReadingInCloud: Bool { cloudRequest != nil }

    private var cloudHasEdits: Bool { drafts[.cloud] != nil || cloudTablesEdited }

    /// Changing services never sends this picture or text to the replacement. A visible edited
    /// answer stays under its original service's name until the person switches away.
    private func reconcileProviders() {
        if (translates || cachedTranslation != nil || translationFailed), translationProvider != translationCloudModel {
            translates = false
            clearTranslation()
        }
        guard let activeCloudModel, activeCloudModel != cloudModel else { return }
        commitPendingTableEdit?()
        if source == .cloud, cloudHasEdits {
            stopCloudReading()
            return
        }
        if source == .cloud { translates = false }
        setReadsInCloud(false)
    }

    private func setReadsInCloud(_ on: Bool) {
        guard on != readsInCloud else { return }
        guard !on || cloudModel != nil else { return }
        commitPendingTableEdit?()
        let before = source
        activeCloudModel = on ? cloudModel : nil
        if on {
            cancelHandwritingReading()
            if cloudResult?.provider != activeCloudModel { startCloudReading() }
        } else {
            stopCloudReading()
        }
        if source != before {
            sourceChanged()
        } else {
            restoreDevicePhaseIfNeeded()
        }
    }

    /// Re-reading keeps the last good text, tables, drafts and translation available until accepted.
    func retryCloudReading() {
        guard readsInCloud, activeCloudModel == cloudModel else { return }
        commitPendingTableEdit?()
        startCloudReading()
    }

    private func stopCloudReading() {
        cloudTask?.cancel()
        cloudTask = nil
        cloudRequest = nil
        cloudAttempt = nil
    }

    func cancelCloudReading() {
        if source == .cloud {
            stopCloudReading()
        } else {
            readsInCloud = false
        }
    }

    private func startCloudReading() {
        guard let setup = cloudSetup, let model = activeCloudModel, model == cloudModel, let image else { return }
        stopCloudReading()
        let request = UUID()
        cloudRequest = request
        cloudAttempt = .reading(characters: 0)
        cloudTask = Task { [weak self] in
            guard !Task.isCancelled, self?.cloudModel == model else { return }
            let probe = LatencyProbe("ocr.cloud")
            do {
                let reading = try await setup.read(image, model) { characters in
                    Task { @MainActor in
                        guard let self, self.cloudRequest == request, self.cloudModel == model else { return }
                        self.cloudAttempt = .reading(characters: characters)
                    }
                }
                probe.end()
                guard !Task.isCancelled, let self, cloudRequest == request, cloudModel == model else { return }
                commitPendingTableEdit?()
                if !reading.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, cloudHasEdits, !mayDiscardEdits() {
                    guard cloudRequest == request else { return }
                    cancelCloudReading()
                    return
                }
                // A modal confirmation can run the event loop, including replacement and cancellation.
                guard !Task.isCancelled, cloudRequest == request, cloudModel == model else { return }
                cloudTask = nil
                cloudRequest = nil
                acceptCloudReading(reading, with: model)
            } catch {
                guard !Task.isCancelled, let self, cloudRequest == request, cloudModel == model else { return }
                if error is CancellationError {
                    cancelCloudReading()
                    return
                }
                cloudTask = nil
                cloudRequest = nil
                cloudAttempt = .failed(message: error.localizedDescription, canRetry: (error as? CloudReadingError)?.isWorthRetrying ?? true)
                restoreDevicePhaseIfNeeded()
                announce(String(localized: "Couldn’t read with \(model.displayName)", bundle: .module))
            }
        }
    }

    private func restoreDevicePhaseIfNeeded() {
        if source == .device, !isReadingInCloud, phase == .loading { phase = devicePhase }
    }

    private func acceptCloudReading(_ reading: CloudReading, with model: CloudModel) {
        guard !reading.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            var empty = reading
            empty.text = ""
            let result = CloudResult(provider: model, reading: empty, tables: [])
            if cloudResult == nil || cloudResult?.reading.text.isEmpty == true {
                cloudResult = result
                cloudAttempt = nil
            } else {
                cloudAttempt = .read(result)
            }
            restoreDevicePhaseIfNeeded()
            announce(Self.cloudAnnouncement(for: empty, with: model))
            return
        }
        cloudAttempt = nil
        cloudTableHistory.invalidate()
        cloudTablesAsRead = nil
        drafts[.cloud] = nil
        cloudResult = CloudResult(provider: model, reading: reading, tables: MarkdownTables.tables(in: reading.text))
        Log.capture.notice("OCR panel read with a cloud model: \(reading.text.count, privacy: .public) characters, \(self.tables.count, privacy: .public) tables, complete \(reading.isComplete, privacy: .public)")
        sourceChanged()
        reportReading()
        announce(Self.cloudAnnouncement(for: reading, with: model))
    }

    static func cloudAnnouncement(for reading: CloudReading, with model: CloudModel) -> String {
        if !reading.isComplete {
            return String(localized: "\(model.displayName) stopped before the end of the text", bundle: .module)
        }
        return reading.text.isEmpty
            ? String(localized: "\(model.displayName) found no text", bundle: .module)
            : String(localized: "Read by \(model.displayName)", bundle: .module)
    }

    /// Device, cloud, and model-pack results for one image are one recognition.
    private func reportReading() {
        guard !reportedReading else { return }
        reportedReading = true
        onTextRecognized?()
    }

    /// Start a separate editor session and recover any draft belonging to this reading.
    private func sourceChanged() {
        Log.capture.notice("OCR panel shows the text read \(self.source == .cloud ? "by the cloud model" : "on this Mac", privacy: .public)")
        tableIndex = 0
        if tables.isEmpty { pane = .text }
        hoveredLine = nil
        editorSession = UUID()
        regenerate()
        let nextPhase: Phase = source == .device && !edited ? devicePhase : .ready
        if phase != nextPhase { phase = nextPhase }
        refreshTranslation()
    }

    // MARK: Translation

    /// Each image starts with the saved target. Another panel changing the default never relabels
    /// this panel's translation or starts a paid translation here.
    var translationChoice: String {
        get { targetChoice }
        set {
            guard newValue != targetChoice else { return }
            targetChoice = newValue
            settings.translationTarget = newValue
            refreshTranslation()
        }
    }

    var translationLanguage: Locale.Language? {
        targetChoice.isEmpty ? nil : Locale.Language(identifier: targetChoice)
    }

    /// The cloud model what was read is translated with: the one Settings › Text › Cloud translation chose, while it is
    /// set up as it was chosen and the window may send to the cloud (not opened by automation); nil for this Mac.
    var translationCloudModel: CloudModel? {
        guard allowsCloud, let setup = cloudSetup, setup.translate != nil else { return nil }
        return setup.store.model(chosen: settings.translationModel)
    }

    /// The cloud model what was read is translated with (`translationCloudModel`), and how.
    private var translationCloud: (model: CloudModel, translate: Translator.Cloud)? {
        guard let model = translationCloudModel, let translate = cloudSetup?.translate else { return nil }
        return (model, { texts, source, target in try await translate(texts, source, target, model) })
    }

    /// Whether the translation shown no longer answers what is asked: there is none, it failed or the cloud model
    /// couldn't make it (its key may have been put right since), or the target, the text, how it is read, or the cloud
    /// model to translate with changed since it was made.
    private var translationIsOutdated: Bool {
        guard let translation, !translationFailed else { return true }
        if case .failed = cloudTranslation { return true }
        let wantsTextOnly = source != .device || edited
        return translation.choice != targetChoice
            || translation.isTextOnly != wantsTextOnly
            || (wantsTextOnly && translation.sourceText != text)
    }

    func loadTranslationTargets() async {
        guard targets.isEmpty else { return }
        let available = await Translator.targets()
        if !Task.isCancelled { targets = available }
    }

    private func translatesChanged() {
        commitPendingTableEdit?()
        if translates {
            // Turned off and on again, the same translation is shown again when source and target are unchanged.
            if translationIsOutdated { translate() }
        } else {
            // A download asked for and not finished is dropped with the view that hands it to the
            // system, so turning translation on again never brings back the system's sheet unasked.
            download = nil
            finishDownload(false)
            if isTranslating {
                translationTask?.cancel()
                isTranslating = false
            }
        }
    }

    /// Splits text into paragraph-level units with `.zero` boxes for text-only translation (Cloud OCR / edited text).
    static func textOnlyUnits(from text: String) -> [TranslationUnit] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var paragraphs: [String] = []
        var current: [String] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            if rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current.joined(separator: "\n"))
                    current = []
                }
            } else {
                current.append(rawLine)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current.joined(separator: "\n"))
        }
        return paragraphs.enumerated().map { index, paragraph in
            TranslationUnit(lines: [index], text: paragraph, box: .zero)
        }
    }

    private var deviceTranslationLines: [OCRLine] { translationLines.isEmpty ? lines : translationLines }

    private func clearTranslation() {
        // A late system completion must never retranslate a replacement image, target or source.
        download = nil
        finishDownload(false)
        translationTask?.cancel()
        translationTask = nil
        cachedTranslation = nil
        translationProvider = nil
        isTranslating = false
        translationFailed = false
        cloudTranslation = nil
    }

    private func refreshTranslation(afterDownload: Bool = false) {
        // The reading may finish before the Settings observer has run.
        if translates, translationProvider != translationCloudModel { translates = false }
        clearTranslation()
        if translates { translate(afterDownload: afterDownload) }
    }

    /// Translates what was read, unit by unit. For unedited on-device readings, also draws the translation
    /// over the image; for Cloud OCR or manually edited text, runs text-only paragraph translation.
    func translate() {
        translate(afterDownload: false)
    }

    private func translate(afterDownload: Bool) {
        translationProvider = translationCloudModel
        guard let image, phase == .ready else { return }
        translationTask?.cancel()
        let textOnly = source != .device || edited
        let snapshotText = text
        let lines = deviceTranslationLines
        let scale = scale
        // The choice as kept, so turning translation off and on again finds the same one; and as a language.
        let choice = targetChoice
        let target = translationLanguage
        let translator = translator
        // Asked of the cloud model Settings chose, if any; when it can't, this Mac translates and the window says why.
        let cloud = translationCloud
        cachedTranslation = nil
        isTranslating = true
        translationFailed = false
        cloudTranslation = nil
        translationTask = Task { [weak self] in
            guard !Task.isCancelled, self?.translationCloudModel == cloud?.model else { return }
            let probe = LatencyProbe("ocr.translate")
            var cloudState: CloudTranslationState?
            do {
                let units = textOnly ? Self.textOnlyUnits(from: snapshotText) : TranslationUnits.group(lines, image: image)
                // Download resumed a local fallback. Only an explicit retry should contact the failed service again.
                let outcome = try await Self.outcome(of: units, to: target, with: translator,
                                                     cloud: afterDownload ? nil : cloud, state: &cloudState)
                guard !Task.isCancelled, self?.translationCloudModel == cloud?.model else { return }
                let rendering: TranslationOverlay.Rendering? = (textOnly || outcome.translations.isEmpty) ? nil : await TranslationOverlay.render(
                    image, lines: lines, units: units, translations: outcome.translations, language: outcome.target, scale: scale
                )
                probe.end()
                guard !Task.isCancelled, let self, translationCloudModel == cloud?.model else { return }
                let (text, translated) = Translator.text(of: units, outcome)
                cachedTranslation = Translation(
                    choice: choice, outcome: outcome, units: units, text: text, translated: translated,
                    image: rendering?.image, isTextOnly: textOnly, sourceText: textOnly ? snapshotText : nil, cloudModel: cloud?.model
                )
                cloudTranslation = cloudState
                isTranslating = false
                Log.capture.notice("OCR panel translated \(outcome.translations.count, privacy: .public) of \(units.count, privacy: .public) units into \(outcome.target.minimalIdentifier, privacy: .public) (textOnly: \(textOnly, privacy: .public), cloud: \(cloudState?.logName ?? "none", privacy: .public)); \(outcome.inTarget.count, privacy: .public) already in it, \(outcome.needsDownload.count, privacy: .public) languages to download, \(rendering?.truncated.count ?? 0, privacy: .public) shortened")
                if cachedTranslation?.overlayUnavailable == true {
                    announce(TranslationProblem.rendering.message)
                } else if let source = outcome.needsDownload.first {
                    announce(TranslationLanguagePair(source: source, target: outcome.target).title)
                } else {
                    announceTranslation(outcome, cloud: cloudState)
                }
            } catch {
                guard !Task.isCancelled, self?.translationCloudModel == cloud?.model else { return }
                Log.capture.error("OCR panel translation failed: \(String(describing: error), privacy: .public)")
                self?.cloudTranslation = cloudState
                self?.isTranslating = false
                self?.translationFailed = true
                self?.announce(TranslationProblem.translation.message)
            }
        }
    }

    /// Translates `units` with `cloud`'s model when there is one, else on this Mac; when the model can't, this Mac
    /// translates in its place. `state`: what the model made of it.
    private static func outcome(
        of units: [TranslationUnit], to target: Locale.Language?, with translator: Translator,
        cloud: (model: CloudModel, translate: Translator.Cloud)?, state: inout CloudTranslationState?
    ) async throws -> Translator.Outcome {
        if let cloud {
            do {
                let outcome = try await translator.translate(units, to: target, with: cloud.translate)
                state = .translated(cloud.model)
                return outcome
            } catch let error where !(error is CancellationError) && !Task.isCancelled {
                Log.capture.error("OCR panel couldn't translate with the cloud model, translating on this Mac: \((error as? CloudReadingError)?.logDescription ?? String(describing: type(of: error)), privacy: .public)")
                state = .failed(cloud.model, message: error.localizedDescription, canRetry: (error as? CloudReadingError)?.isWorthRetrying ?? true)
            }
        }
        return try await translator.translate(units, to: target)
    }

    /// Tells VoiceOver what a translation came to: the language it is in, and, when the cloud model couldn't translate,
    /// that this Mac did in its place.
    private func announceTranslation(_ outcome: Translator.Outcome, cloud: CloudTranslationState?) {
        let into = Translator.name(of: outcome.target)
        if case .failed(let model, _, _) = cloud {
            announce(outcome.translations.isEmpty
                ? String(localized: "Couldn’t translate with \(model.displayName)", bundle: .module)
                : String(localized: "Couldn’t translate with \(model.displayName). Translated into \(into) on this Mac.", bundle: .module))
        } else if !outcome.translations.isEmpty {
            announce(String(localized: "Translated into \(into)", bundle: .module))
        }
    }

    /// Asks the system to download `language` for `target`, the current target when nil. It shows its own sheet first.
    /// `finished`: told whether the languages came in; a download of other languages asked for over it, or the download
    /// dropped, didn't. The same languages asked for again while they download stay one download, which the view doesn't
    /// start again: the session already preparing them tells everyone who asked.
    func requestDownload(_ language: Locale.Language, into target: Locale.Language? = nil, then finished: ((Bool) -> Void)? = nil) {
        let configuration = TranslationSession.Configuration(source: language, target: target ?? translation?.outcome.target)
        let finished = finished.map { [$0] } ?? []
        if let request = downloadRequest, download == configuration {
            downloadRequest = (request.id, request.finished + finished)
            return
        }
        finishDownload(false)
        downloadRequest = (UUID(), finished)
        download = configuration
    }

    /// The download asked for last, as a session preparing one tells it apart from a download asked for over it.
    var downloadRequestID: UUID? { downloadRequest?.id }

    /// The session the system made for a download: once the language is in, translates again. Declined
    /// or failed, the Download button stays.
    func prepare(_ session: TranslationSession, request: UUID?) async {
        guard let request, request == downloadRequestID, !Task.isCancelled else { return }
        let succeeded = await TranslationLanguageDownload.prepare(session)
        prepared(request, succeeded: succeeded)
    }

    /// The download `request` came in, or didn't. Only the download asked for last is let go, whoever asked for it told,
    /// and, once in, the text translated again: one asked for over `request` while the system prepared it is left to its
    /// own session.
    func prepared(_ request: UUID?, succeeded: Bool) {
        guard let request, request == downloadRequestID else { return }
        download = nil
        finishDownload(succeeded)
        if succeeded, translates { refreshTranslation(afterDownload: true) }
    }

    /// Tells whoever asked for the download asked for last whether its languages came in, once, and lets it go.
    private func finishDownload(_ succeeded: Bool) {
        let finished = downloadRequest?.finished ?? []
        downloadRequest = nil
        for tell in finished { tell(succeeded) }
    }

    /// "English → Chinese, Simplified", and "· Claude" after it when the cloud model translated it.
    var translationSummary: String? {
        guard let outcome = translation?.outcome, !outcome.sources.isEmpty else { return nil }
        let sources = ListFormatter.localizedString(byJoining: outcome.sources.map { Translator.name(of: $0) })
        let summary = "\(sources) → \(Translator.name(of: outcome.target))"
        guard case .translated(let model) = cloudTranslation else { return summary }
        return "\(summary) · \(model.displayName)"
    }

    /// The same for VoiceOver, which reads the arrow as "right arrow".
    var spokenTranslationSummary: String? {
        guard let outcome = translation?.outcome, !outcome.sources.isEmpty else { return nil }
        let sources = ListFormatter.localizedString(byJoining: outcome.sources.map { Translator.name(of: $0) })
        if case .translated(let model) = cloudTranslation {
            return String(localized: "Translated from \(sources) to \(Translator.name(of: outcome.target)) by \(model.displayName)", bundle: .module)
        }
        return String(localized: "Translated from \(sources) to \(Translator.name(of: outcome.target))", bundle: .module)
    }

    // MARK: Found items

    func action(for item: DetectedItem) -> Action? {
        switch item.kind {
        case .link:
            item.url.map { url in Action(title: Text("Open Link", bundle: .module), symbol: "arrow.up.forward.app") { NSWorkspace.shared.open(url) } }
        case .email:
            item.url.map { url in Action(title: Text("New Email", bundle: .module), symbol: "envelope") { NSWorkspace.shared.open(url) } }
        case .phone:
            item.url.map { url in Action(title: Text("Call", bundle: .module), symbol: "phone.arrow.up.right") { NSWorkspace.shared.open(url) } }
        case .address:
            item.url.map { url in Action(title: Text("Show in Maps", bundle: .module), symbol: "map") { NSWorkspace.shared.open(url) } }
        case .date:
            item.date == nil ? nil : Action(title: Text("Add to Calendar", bundle: .module), symbol: "calendar.badge.plus") { [weak self] in
                self?.addToCalendar(item)
            }
        }
    }

    /// Action for a recognized QR/barcode based on its structured payload (`FoundCode.structured`).
    /// Only allowlisted safe schemes (`http`, `https`, `mailto`, `tel`) are opened.
    func action(for code: OCRCode) -> Action? {
        let found = FoundCode(payload: code.payload, isMatrix: code.kind.isMatrix, box: code.box)
        switch found.structured {
        case .web(let url):
            return Action(title: Text("Open Link", bundle: .module), symbol: "arrow.up.forward.app") { NSWorkspace.shared.open(url) }
        case .mailto(_, _, let url):
            return Action(title: Text("New Email", bundle: .module), symbol: "envelope") { NSWorkspace.shared.open(url) }
        case .phone(_, let url):
            return Action(title: Text("Call", bundle: .module), symbol: "phone.arrow.up.right") { NSWorkspace.shared.open(url) }
        case .wifi(_, let password?, _, _) where !password.isEmpty:
            return Action(title: Text("Copy Password", bundle: .module), symbol: "key") { [weak self] in
                self?.copy(password)
            }
        case .wifi, .contact, nil:
            return nil
        }
    }

    /// Opens a one-event calendar file (`CalendarEvent`), which Calendar offers to add; no calendar access is needed.
    func addToCalendar(_ item: DetectedItem) {
        guard let event = CalendarEvent(for: item, in: text) else { return }
        let file = FileManager.default.temporaryDirectory.appending(path: "OhMyShot-\(UUID().uuidString).ics")
        do {
            try event.iCalendar().write(to: file, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(file)
        } catch {
            Log.capture.error("Could not write the calendar event: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// Copying changes nothing on screen but a symbol; VoiceOver hears it.
    func announce(_ message: String) {
        guard let window = NSApp?.keyWindow ?? NSApp?.mainWindow else { return }
        VoiceOver.announce(message, from: window)
    }
}

public extension TextRecognitionWindowController {
    /// Optional async L2 refinement run after Vision returns, so the panel shows Vision immediately and
    /// swaps in L2's refined lines without blocking initial display.
    @MainActor static var secondReadingRefiner: (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])?
    /// Optional pin action wired by the app to float a rendered translated image.
    @MainActor static var onPinImage: ((CGImage, CGFloat) -> Void)?
    @available(*, deprecated, message: "Pass seededCloudReading to show(image:…) instead. Unscoped readings are ignored.")
    @MainActor static func seedNextCloudReading(_ reading: CloudReading?) {}
}
