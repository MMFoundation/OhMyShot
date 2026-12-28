import AppKit
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSOCR
import OMSUI
import OSLog

nonisolated enum FormulaPackIssue: Sendable {
    case missing, disabled, repair

    static func unavailable(enabled: Bool, needsRepair: Bool) -> Self {
        if !enabled { return .disabled }
        return needsRepair ? .repair : .missing
    }

    var message: LocalizedStringResource {
        switch self {
        case .missing: "Reading formulas needs the Math Formulas model pack. Download it in OhMyShot’s Settings › Text & Translation › Model packs."
        case .disabled: "Enable the Math Formulas model pack in OhMyShot’s Settings › Text & Translation › Model packs."
        case .repair: "Repair the Math Formulas model pack in OhMyShot’s Settings › Text & Translation › Model packs."
        }
    }
}

private enum TextSelection {
    case region(CGRect, NSEvent.ModifierFlags, CapturedFrame?)
    case windows([WindowTarget], NSEvent.ModifierFlags)
    case cancelled

    init(_ outcome: OverlayController.Outcome) {
        switch outcome {
        case .region(let area, _, let modifiers, let frozen): self = .region(area, modifiers, frozen)
        case .window(let target, let modifiers): self = .windows([target], modifiers)
        case .windows(let targets, let modifiers): self = .windows(targets, modifiers)
        case .annotated, .color, .record, .scroll, .allInOne, .allInOneWindows, .allInOneWindowSnapshots, .cancelled:
            self = .cancelled
        }
    }
}

/// Capture Text: drag over text, or pick a window, and the text goes to the clipboard, any formula in it as LaTeX while
/// the formula pack is installed. The selection stays highlighted while the text is read and fades once it is copied, or
/// goes at once while Settings keep it still; a card with the text is optional. Unlike a screenshot there is no shutter
/// sound and nothing goes to the history.
///
/// Also opens the OCR panel, for a closer look at an image's text: Option held when the drag ends, a
/// capture's Recognize Text, an image file, the clipboard, or an image dropped on the menu bar icon. And Capture
/// Formula: the same, for a formula, whose LaTeX goes to the clipboard.
final class TextCaptureCoordinator {
    let settings: SettingsStore
    let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let overlay: OverlayController
    /// A process's first reading after its compiled models are gone (a cache cleaner, a macOS update, a fresh install)
    /// compiles them on the Neural Engine first: about 18 s for each of the two passes, one after the other, so about
    /// 37 s in all, and longer while other apps compile. The highlight stays on meanwhile, and Escape stops the reading
    /// (Docs/ocr.md › Escape stops a reading); at 30 s nearly every such reading failed and copied nothing.
    var pipeline: VisionPipeline {
        var options = VisionPipeline.Options.configured(settings.ocrLanguages)
        options.timeout = .seconds(60)
        options.overallTimeout = .seconds(60)
        return VisionPipeline(options: options)
    }
    /// Shared by the panel and Translate Area: a language pair's first translation loads its model.
    let translator = Translator(host: SystemTranslationHost.shared.sessionHost)
    let highlight = TextSelectionHighlight()
    private let lens = TranslationLens()
    /// Translate Text's result.
    private let card = TranslationCard()
    private let languageDownload = TranslationLanguageDownload()
    /// What a shortcut that can't run says by the pointer.
    private lazy var notice = CopiedHUD()
    private let selection = TextSelectionSession()
    enum Purpose { case capture, translateText, translateArea }
    private var purpose: Purpose = .capture
    private var activeRequest: UUID?
    private var selectingRequest: UUID?
    var hud: TextResultHUD { selection.resultCard }
    private var warmup: Task<Void, Never>?
    private var formulaWarmup: Task<Void, Never>?
    private var translatorRelease: Task<Void, Never>?
    private var lensOpen = false
    /// How long loaded on-device Translation sessions stay warm after the last panel or Translation Lens closes,
    /// avoiding ~0.8 s model reloads between consecutive translations while still returning to zero idle memory.
    private static let translatorIdleTimeout: Duration = .seconds(60)
    var panel: TextRecognitionWindowController?
    /// Additional OCR panel windows opened for multi-image Share hand-overs so images never clobber one another.
    var extraPanels: [TextRecognitionWindowController] = []
    var readingState = ReadingState()
    /// The text reader and the model packs installed for it, asked as each reading starts (as each panel opens): the
    /// pack the OCR panel reads with beside Vision (L2 beside L1, Docs/ocr.md › L2 beside L1), the formula pack (Capture
    /// Formula, and the formulas among text; Docs/ocr.md › The formula pack), and the VLM pack (the tables and charts
    /// among text; Docs/ocr.md › Formulas among text, › The VLM pack). Nil while the reader isn't in the app.
    var readers: (() -> TextReaderPacks.Installed?)?
    /// How long Capture Text lets the VLM read tables and charts before it copies Vision's reading of what is left: a
    /// table takes 0.2–1.2 s once the model's files are in memory, the first after a restart about 7 s
    /// (Docs/ocr.md › The VLM pack).
    nonisolated static let tableWait: Double = 10
    /// The same in the OCR panel, which shows Vision's reading meanwhile.
    nonisolated static let panelTableWait: Double = 60
    /// The cloud model the panel's Read with sends a picture to, and how; asked as each panel window opens.
    var cloud: (() -> TextRecognitionWindowController.Cloud?)?
    /// The cloud model Capture Text reads with while Settings says so, and how (joining lines or not); nil otherwise.
    /// Asked at each capture.
    var captureTextCloud: (() -> (model: CloudModel, read: @Sendable (CGImage, _ joinsLines: Bool) async throws -> CloudReading)?)?
    /// The cloud model Translate Area translates with while Settings › Text › Cloud translation chose one that is set
    /// up, and how; nil for this Mac. Asked at each translation.
    var cloudTranslation: (() -> (model: CloudModel, translate: Translator.Cloud)?)?
    var liveTranslationIsActive: (() -> Bool)?
    /// How long Capture Text waits for the cloud model before it copies this Mac's reading instead.
    nonisolated static let cloudWait: Duration = .seconds(60)
    /// The cloud model's reading Capture Text waits for, cancelled when another Capture Text starts.
    var waitingForCloud: Task<CloudReading, any Error>?
    private let resultSetting: Task<Void, Never>
    /// Cached translation target languages for `TranslationLens`'s quick language switcher.
    private var cachedTranslationTargets: [Locale.Language] = []
    /// Active in-place re-translation triggered from `TranslationLens`'s quick language switcher.
    private var lensRetranslation: Task<Void, Never>?
    /// Monotonic counter so stale `TranslationLens` re-translations never replace a newer lens.
    private var lensGeneration: UInt = 0

    /// Optional hook wired by CompositionRoot to pin a rendered translated image from TranslationLens or the panel.
    var onPinImage: ((CGImage, CGFloat) -> Void)? {
        didSet {
            lens.onPinImage = onPinImage
            TextRecognitionWindowController.onPinImage = onPinImage
        }
    }

    /// The image read by Capture Text or Capture Formula, with any already-computed OCR / Cloud reading so
    /// Open in Panel reuses them without redundant re-OCR or duplicate cloud requests. Owned only by the
    /// active result card's `onOpenInPanel` closure so it is released as soon as the card closes or is disabled.
    struct CapturedSnapshot {
        let image: CGImage
        let scale: CGFloat
        let source: String
        let place: AppTextPlace?
        let allowsCloud: Bool
        var cachedLines: [OCRLine]?
        var cachedAnalysis: TextAnalysis?
        var cachedCloud: CloudReading?
        var cachedCloudModel: CloudModel?
        var recognizedElements: TextRecognitionWindowController.RecognizedElements?
        var secondReadingDone: Bool = false
    }

    struct Recognition {
        let lines: [OCRLine]
        let selection: CGRect
        var joined: Bool
        let copiesToClipboard: Bool
        let note: String?

        var text: String {
            TextAssembler.assemble(lines, options: .init(joinsWrappedLines: joined))
        }
    }

    init(settings: SettingsStore, displays: DisplayTopology, capturer: ScreenCapturer, overlay: OverlayController) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.overlay = overlay
        resultSetting = Task { [weak hud = selection.resultCard] in
            for await shows in observeValues({ settings.showTextResult }) where !shows {
                hud?.setPanelAction(nil, showsResult: false)
            }
        }
        hud.onToggleJoin = { [weak self] in self?.toggleJoin() }
        hud.onCopy = { [weak self] in self?.copyUncopied() }
        highlight.onCancel = { [weak self] in self?.cancelInteractiveCapture() }
        highlight.animates = { settings.animatesTextSelection }
        lens.onClose = { [weak self] in
            guard let self else { return }
            self.lensOpen = false
            self.invalidateLensTranslation()
            self.scheduleTranslatorRelease()
        }
        card.onClose = { [weak self] in
            self?.languageDownload.cancel()
            self?.scheduleTranslatorRelease()
        }
    }

    deinit {
        resultSetting.cancel()
        translatorRelease?.cancel()
        formulaWarmup?.cancel()
    }

    func cancelTranslatorRelease() {
        translatorRelease?.cancel()
        translatorRelease = nil
    }

    func scheduleTranslatorRelease() {
        guard !usesTranslator else { return }
        translatorRelease?.cancel()
        translatorRelease = Task { [weak self] in
            do { try await Task.sleep(for: Self.translatorIdleTimeout) } catch { return }
            guard let self, !self.usesTranslator else { return }
            self.translatorRelease = nil
            await self.translator.releaseSessions()
        }
    }

    private var usesTranslator: Bool {
        purpose != .capture || lensOpen || card.isOpen || panel != nil || !extraPanels.isEmpty || liveTranslationIsActive?() == true
    }

    /// Releases idle on-device Translation sessions immediately (e.g. on system sleep, memory pressure, or quit).
    func releaseIdleModels(force: Bool = false) {
        cancelTranslatorRelease()
        guard force || !usesTranslator else { return }
        Task { [translator] in
            await translator.releaseSessions()
        }
    }

    /// Cancels an active text/formula selection overlay or in-flight reading (e.g. when a Shortcuts intent is cancelled).
    func cancelInteractiveCapture(requestID: UUID) {
        guard activeRequest == requestID else { return }
        cancelInteractiveCapture()
    }

    func cancelInteractiveCapture() {
        let cancelOverlay = selectingRequest != nil && selectingRequest == activeRequest && overlay.isActive
        finishRequest()
        selection.cancel()
        waitingForCloud?.cancel()
        waitingForCloud = nil
        warmup?.cancel()
        warmup = nil
        formulaWarmup?.cancel()
        formulaWarmup = nil
        highlight.cancel()
        if cancelOverlay { overlay.cancel() }
    }

    private func beginRequest(_ id: UUID, selecting: Bool, purpose: Purpose = .capture) {
        cancelInteractiveCapture()
        activeRequest = id
        selectingRequest = selecting ? id : nil
        self.purpose = purpose
        if purpose != .capture { cancelTranslatorRelease() }
        // Retire even a pinned lens before a direct URL or All-In-One capture can suspend.
        if purpose == .translateArea { closeLens() }
    }

    private func finishRequest() {
        activeRequest = nil
        selectingRequest = nil
        guard purpose != .capture else { return }
        purpose = .capture
        scheduleTranslatorRelease()
    }

    func runReading(
        continuing requestID: UUID? = nil, purpose: Purpose = .capture, done: ((String?) -> Void)? = nil,
        _ operation: @escaping @MainActor () async -> Void
    ) async {
        let id = requestID ?? UUID()
        guard !Task.isCancelled else {
            if let requestID { cancelInteractiveCapture(requestID: requestID) }
            done?(nil)
            return
        }
        guard requestID == nil || activeRequest == id else { done?(nil); return }
        if requestID == nil { beginRequest(id, selecting: false, purpose: purpose) }
        await withTaskCancellationHandler {
            guard !Task.isCancelled, activeRequest == id else { done?(nil); return }
            await selection.run { [self] in
                guard !Task.isCancelled, activeRequest == id else { done?(nil); return }
                await operation()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelInteractiveCapture(requestID: id) }
        }
        guard activeRequest == id else { return }
        if Task.isCancelled { cancelInteractiveCapture(requestID: id) } else { finishRequest() }
    }

    var onTextRecognized: (() -> Void)?

    private func captureFailed() {
        clearResultCard()
        highlight.finish(copied: nil, announces: true, announcement: String(localized: "The capture failed."))
    }

    func clearResultCard() {
        readingState = ReadingState()
        hud.dismiss()
    }

    /// Shows a result card by `selection`. The Close text card choice applies to a card the user asked for (Show the
    /// copied text); one shown only to say something (a note, or text left off the clipboard) keeps its own time.
    func presentCard(_ state: TextResultHUD.State, near selection: CGRect, note: String? = nil, openInPanel: (() -> Void)? = nil) {
        if state == .empty || state == .noFormula { readingState = ReadingState() }
        hud.setPanelAction(openInPanel, showsResult: settings.showTextResult)
        hud.show(state, near: selection, position: settings.textResultPosition,
                 closeAfter: settings.showTextResult ? settings.textResultCloseAfter : nil, note: note,
                 canOpenInPanel: openInPanel != nil)
    }

    func openInPanel(for snapshot: CapturedSnapshot) -> (() -> Void)? {
        guard settings.showTextResult else { return nil }
        return { [weak self] in self?.openPanel(snapshot) }
    }

    /// Shows the overlay for text. `joinLines` joins the lines of each paragraph. `opensInWindow` overrides
    /// `settings.captureTextOpensInWindow` when non-nil; holding Option while selecting reverses whichever mode is
    /// active. `done` is told the text copied, or nil when none was: cancelled, nothing readable, or opened in the
    /// OCR panel instead. `allowsCloud` false keeps the reading on this Mac, for the URL API and Shortcuts.
    func captureText(
        joinLines: Bool, opensInWindow: Bool? = nil, allowsCloud: Bool = true, requestID: UUID = UUID(),
        done: ((String?) -> Void)? = nil
    ) {
        guard !overlay.isActive else { done?(nil); return }
        beginRequest(requestID, selecting: true)
        let defaultOpensInWindow = opensInWindow ?? settings.captureTextOpensInWindow
        // The model loads while the person selects, which hides its first-use cost.
        let pipeline = pipeline
        warmup = Task {
            let probe = LatencyProbe("ocr.prewarm")
            guard await pipeline.prewarm(), !Task.isCancelled else { probe.discard(); return }
            probe.end()
        }
        overlay.freezesScreen = settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            // The highlight appears in the same turn the overlay closes, so no frame goes by without
            // the selection.
            guard let self, activeRequest == requestID else { done?(nil); return }
            selectingRequest = nil
            warmup?.cancel()
            warmup = nil
            switch TextSelection(outcome) {
            case .region(let rect, let modifiers, let frozen):
                if defaultOpensInWindow != modifiers.contains(.option) {
                    finishRequest()
                    done?(nil)
                    Task { await self.openPanel(region: rect, frozen: frozen, allowsCloud: allowsCloud) }
                } else {
                    highlight.show(rect)
                    Task { await self.recognize(region: rect, frozen: frozen, joinLines: joinLines, allowsCloud: allowsCloud, requestID: requestID, done: done) }
                }
            case .windows(let targets, let modifiers):
                if defaultOpensInWindow != modifiers.contains(.option) {
                    finishRequest()
                    done?(nil)
                    Task { await self.openPanel(windows: targets, allowsCloud: allowsCloud) }
                } else if let union = targets.combinedFrame {
                    highlight.show(union)
                    Task { await self.recognize(windows: targets, joinLines: joinLines, allowsCloud: allowsCloud, requestID: requestID, done: done) }
                } else {
                    finishRequest()
                    done?(nil)
                }
            case .cancelled:
                finishRequest()
                done?(nil)
            }
        }
    }

    /// Reads a region of a display, as the overlay does after a drag. Also used by scripted checks.
    /// - Parameters:
    ///   - frozen: the region as the overlay held it still; nil captures it now.
    ///   - windows: selected windows whose app supplies accessible text when they share an owner.
    ///   - copiesToClipboard: false leaves the clipboard alone, so scripted checks never replace what
    ///     the user copied.
    ///   - allowsCloud: true for a person's own drag: it reads with the cloud model while Settings says Capture Text
    ///     does. The URL API never sends a capture to one.
    ///   - done: told the text copied, or nil when there was none (also when Escape stopped the reading).
    func recognize(
        region rect: CGRect, frozen: CapturedFrame? = nil, windows: [WindowTarget] = [],
        joinLines: Bool, copiesToClipboard: Bool = true, allowsCloud: Bool = false,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        await runReading(continuing: requestID, done: done) { [self] in
            if requestID == nil { highlight.show(rect) }
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                let place = windows.isEmpty ? Self.place(of: frame) : Self.place(of: frame, windows: windows)
                await recognize(
                    frame.image, selection: rect, place: place, joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                    allowsCloud: allowsCloud, capturedScale: Self.scale(of: frame), done: done
                )
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Text failed to capture: \(error.localizedDescription, privacy: .public)")
                captureFailed()
                done?(nil)
            }
        }
    }

    /// Reads the windows picked, each captured on its own: with several, nothing between or around them is read, or
    /// sent to a cloud model.
    func recognize(
        windows targets: [WindowTarget], joinLines: Bool? = nil, copiesToClipboard: Bool = true, allowsCloud: Bool,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        guard let area = targets.combinedFrame else { done?(nil); return }
        let joinLines = joinLines ?? !settings.textRecognitionKeepsLineBreaks
        await runReading(continuing: requestID, done: done) { [self] in
            if requestID == nil { highlight.show(area) }
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await recognize(
                    frame.image, selection: area, place: Self.place(of: frame, windows: targets), joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                    allowsCloud: allowsCloud, done: done
                )
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Text failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                captureFailed()
                done?(nil)
            }
        }
    }

    #if DEBUG
    /// How long Vision's reading takes longer than it does, as when the Neural Engine compiles its models first: a
    /// reading to stop with Escape. For scripted checks.
    var debugStall: Duration?

    /// Whether the highlight takes Escape now, and a press of it as its hot key delivers one. For scripted checks.
    var takesEscape: Bool { highlight.takesEscape }
    @discardableResult
    func pressEscape() -> Bool { highlight.simulateEscape() }

    /// Where a window is on screen, for asking its app for its text (the scale taken from the window's display). For
    /// scripted checks.
    func place(ofWindow target: WindowTarget) -> AppTextPlace? {
        let scale = displays.layout.display(at: CGPoint(x: target.frame.midX, y: target.frame.midY))?.pixelsPerPoint ?? 2
        guard let owner = WindowCatalog.owner(of: target.id), owner != ProcessInfo.processInfo.processIdentifier else { return nil }
        return AppTextPlace(frame: target.frame, scale: scale, pid: owner)
    }

    /// Capture Text over one window, as when it is picked, without touching the clipboard. For scripted checks.
    func previewRecognition(ofWindow target: WindowTarget, joinLines: Bool, done: @escaping (String?) -> Void) async {
        await runReading(done: done) { [self] in
            do {
                let frame = try await capturer.captureWindow(target, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await recognize(
                    frame.image, selection: target.frame, place: Self.place(of: frame, window: target), joinLines: joinLines, copiesToClipboard: false,
                    done: done
                )
            } catch {
                done(nil)
            }
        }
    }
    #endif

    /// Where a picture of the screen was, for asking the apps there for their text; a window's own app for a window.
    /// Nil for a window of OhMyShot's own (Settings, History, an editor): it isn't asked about its own text.
    private static func place(of frame: CapturedFrame, window: WindowTarget? = nil) -> AppTextPlace? {
        let owner = window?.pid ?? window.flatMap { WindowCatalog.owner(of: $0.id) }
        if window != nil, owner == nil || owner == ProcessInfo.processInfo.processIdentifier { return nil }
        return AppTextPlace(frame: frame.frame, scale: scale(of: frame), pid: owner)
    }

    /// Picked windows' place: their app's, when they all belong to one. Windows of several apps ask no app for its text,
    /// since the app in front at a line could be one whose window wasn't picked.
    private static func place(of frame: CapturedFrame, windows targets: [WindowTarget]) -> AppTextPlace? {
        guard let first = targets.first else { return nil }
        let owner = first.pid ?? WindowCatalog.owner(of: first.id)
        guard targets.dropFirst().allSatisfy({ ($0.pid ?? WindowCatalog.owner(of: $0.id)) == owner }) else { return nil }
        return place(of: frame, window: first)
    }

    // MARK: Capture Formula

    private func formulaReader() -> (TextReaderPacks.Installed, URL)? {
        let enabled = settings.isModelPackEnabled(ModelPackCatalog.ppFormulaNetPlusL.id)
        let reader = enabled ? readers?() : nil
        guard let reader, let pack = reader.formula else {
            let issue = FormulaPackIssue.unavailable(enabled: enabled, needsRepair: reader?.formulaNeedsRepair == true)
            Log.capture.error("Capture Formula unavailable: \(String(describing: issue), privacy: .public)")
            clearResultCard()
            notice.show(String(localized: issue.message), near: NSEvent.mouseLocation)
            return nil
        }
        return (reader, pack)
    }

    /// Capture Formula uses the chosen delimiters for the clipboard and card. `done` gets raw LaTeX or nil.
    /// Hold Option when finishing the selection to open it in the OCR panel. A notice explains how to get
    /// an unavailable pack ready. Scripted checks can skip copying and override whether the screen freezes.
    func captureFormula(
        copiesToClipboard: Bool = true, freezes: Bool? = nil, allowsCloud: Bool = true, requestID: UUID = UUID(),
        done: ((String?) -> Void)? = nil
    ) {
        guard !overlay.isActive else { done?(nil); return }
        guard let (reader, formulaPack) = formulaReader() else { done?(nil); return }
        beginRequest(requestID, selecting: true)
        // Load the formula pack into the warm helper while the person drags, hiding model-load latency on the first
        // capture or after idle eviction.
        if !TextReaderTool.hasWarmWorker(forFormula: formulaPack, helper: reader.helper) {
            formulaWarmup = Task {
                try? await TextReaderTool.prewarm(formula: formulaPack, helper: reader.helper)
            }
        }
        overlay.freezesScreen = freezes ?? settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            guard let self, activeRequest == requestID else { done?(nil); return }
            selectingRequest = nil
            switch TextSelection(outcome) {
            case .region(let rect, let modifiers, let frozen) where modifiers.contains(.option):
                finishRequest()
                done?(nil)
                Task { await self.openPanel(region: rect, frozen: frozen, allowsCloud: allowsCloud) }
            case .region(let rect, _, let frozen):
                highlight.show(rect)
                Task {
                    await self.readFormula(region: rect, frozen: frozen, copiesToClipboard: copiesToClipboard,
                                           allowsCloud: allowsCloud, requestID: requestID, done: done)
                }
            case .windows(let targets, let modifiers):
                if let union = targets.combinedFrame {
                    if modifiers.contains(.option) {
                        finishRequest()
                        done?(nil)
                        Task { await self.openPanel(windows: targets, allowsCloud: allowsCloud) }
                    } else {
                        highlight.show(union)
                        Task {
                            await self.readFormula(windows: targets, copiesToClipboard: copiesToClipboard,
                                                   allowsCloud: allowsCloud, requestID: requestID, done: done)
                        }
                    }
                } else {
                    formulaWarmup?.cancel()
                    formulaWarmup = nil
                    finishRequest()
                    done?(nil)
                }
            case .cancelled:
                formulaWarmup?.cancel()
                formulaWarmup = nil
                finishRequest()
                done?(nil)
            }
        }
    }

    /// Reads the formula in a region of a display, as the overlay does after a drag; from the frozen frame, at its
    /// pixels (a formula drawn at 2x reads better than at 1x: Docs/ocr.md › L3 spike). Also the URL API's
    /// `capture-formula` with an area. `copiesToClipboard` false leaves the clipboard alone, for scripted checks.
    func readFormula(
        region rect: CGRect, frozen: CapturedFrame? = nil, copiesToClipboard: Bool = true, allowsCloud: Bool = false,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        await runReading(continuing: requestID, done: done) { [self] in
            if requestID == nil {
                guard formulaReader() != nil else { done?(nil); return }
                highlight.show(rect)
            }
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                await readFormula(frame.image, selection: rect, copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud, done: done)
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Formula failed to capture: \(error.localizedDescription, privacy: .public)")
                captureFailed()
                done?(nil)
            }
        }
    }

    private func readFormula(
        windows targets: [WindowTarget], copiesToClipboard: Bool, allowsCloud: Bool, requestID: UUID,
        done: ((String?) -> Void)?
    ) async {
        guard let area = targets.combinedFrame else { done?(nil); return }
        await runReading(continuing: requestID, done: done) { [self] in
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await readFormula(frame.image, selection: area, copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud, done: done)
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Formula failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                captureFailed()
                done?(nil)
            }
        }
    }

    /// The URL API's `capture-formula` with a file: its LaTeX goes to the clipboard, the card (when it is on) by the
    /// pointer.
    func readFormula(fileAt url: URL, copiesToClipboard: Bool = true, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            guard formulaReader() != nil else { done?(nil); return }
            let loaded = await Self.load(.file(url), fallbackScale: 1)
            guard !Task.isCancelled else { done?(nil); return }
            guard let loaded else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to read its formula")
                clearResultCard()
                highlight.finish(copied: nil, announces: true, announcement: String(localized: "The image couldn’t be read."))
                done?(nil)
                return
            }
            await readFormula(loaded.image, selection: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                              copiesToClipboard: copiesToClipboard, allowsCloud: false, done: done)
        }
    }

    private func readFormula(
        _ image: CGImage, selection: CGRect, copiesToClipboard: Bool, allowsCloud: Bool, done: ((String?) -> Void)?
    ) async {
        guard !Task.isCancelled else { done?(nil); return }
        let capturedScale = selection.width > 0 ? CGFloat(image.width) / selection.width : 1
        let snapshot = CapturedSnapshot(
            image: image, scale: capturedScale, source: String(localized: "Screen Area"), place: nil, allowsCloud: allowsCloud
        )
        var showsCard: Bool { settings.showTextResult }
        let probe = LatencyProbe("ocr.formula")
        defer { probe.discard() }
        let started = ContinuousClock.now
        // If selection prewarming is almost finished, let it park its warm worker so this reading reuses it instead of
        // spawning a competing cold helper.
        if let pendingWarmup = formulaWarmup {
            formulaWarmup = nil
            _ = await withTaskCancellationHandler {
                await Self.first(pendingWarmup, within: .seconds(2))
            } onCancel: {
                pendingWarmup.cancel()
            }
            guard !Task.isCancelled else { done?(nil); return }
        }
        // The user can disable or remove a pack between picking the area and the end of prewarming.
        guard let (reader, pack) = formulaReader() else {
            highlight.hide()
            done?(nil)
            return
        }
        let formula = await Self.formula(in: image, pack: pack, helper: reader.helper, onInvalidPack: reader.onInvalidPack)
        // Escape stopped it: the highlight has gone, and nothing is said.
        guard !Task.isCancelled else { done?(nil); return }
        if formula != nil { probe.end() }
        guard let formula, formula.isFormula else {
            Log.capture.notice("Capture Formula found no formula (\(formula?.ended.rawValue ?? "failed", privacy: .public)) in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            highlight.finish(copied: nil, announces: !showsCard, formula: true)
            if showsCard { presentCard(.noFormula, near: selection, openInPanel: openInPanel(for: snapshot)) }
            else { clearResultCard() }
            done?(nil)
            return
        }
        onTextRecognized?()
        let formatted = settings.formulaDelimiter.wrap(formula.latex)
        let result = ReadingResult(text: formatted, selection: selection, note: nil, formula: true)
        finishReading(result, snapshot: snapshot, copiesToClipboard: copiesToClipboard, showsCard: showsCard)
        Log.capture.notice("Capture Formula read \(formatted.count, privacy: .public) characters of LaTeX in \(String(describing: ContinuousClock.now - started), privacy: .public)")
        done?(formula.latex)
    }

    /// Warms both of Capture Text's models again, as its first reading would, for `TextModelWarmup`.
    func warmModelsAgain() async -> Bool {
        await VisionPipeline.forgetWarmups()
        return await pipeline.prewarm(using: VisionWarmupWorker.warm)
    }

    // MARK: Translate Area

    /// Translate Area: drag over text, or pick a window, and its translation covers it where it is.
    /// Option held when the drag ends opens the OCR panel, translated, instead.
    func translateArea(allowsCloud: Bool = true) {
        guard !overlay.isActive else { return }
        let requestID = UUID()
        beginRequest(requestID, selecting: true, purpose: .translateArea)
        let pipeline = pipeline
        warmup = Task { await pipeline.prewarm() }
        overlay.freezesScreen = settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            guard let self, activeRequest == requestID else { return }
            selectingRequest = nil
            warmup?.cancel()
            warmup = nil
            switch TextSelection(outcome) {
            case .region(let rect, let modifiers, let frozen):
                highlight.show(rect)
                Task {
                    await self.translate(region: rect, frozen: frozen, inPanel: modifiers.contains(.option),
                                         allowsCloud: allowsCloud, requestID: requestID)
                }
            case .windows(let targets, let modifiers):
                if let union = targets.combinedFrame {
                    highlight.show(union)
                    Task {
                        await self.translate(windows: targets, inPanel: modifiers.contains(.option), allowsCloud: allowsCloud, requestID: requestID)
                    }
                } else {
                    finishRequest()
                }
            case .cancelled:
                finishRequest()
            }
        }
    }

    /// CopiedHUD shows and announces the same message, including when text cards are off.
    private func translationProblem(_ problem: TranslationProblem, error: (any Error)? = nil) {
        highlight.hide()
        guard !(error is CancellationError) else { return }
        notice.show(problem.message, near: NSEvent.mouseLocation, duration: .seconds(3))
    }

    func translate(
        region rect: CGRect, frozen: CapturedFrame? = nil, inPanel: Bool = false, allowsCloud: Bool = false, requestID: UUID? = nil
    ) async {
        await runReading(continuing: requestID, purpose: .translateArea) { [self] in
            if requestID == nil { highlight.show(rect) }
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                await translateImage(frame.image, scale: Self.scale(of: frame), over: rect, source: String(localized: "Screen Area"),
                                     inPanel: inPanel, allowsCloud: allowsCloud)
            } catch {
                guard !Task.isCancelled else { return }
                Log.capture.error("Translate Area failed to capture: \(error.localizedDescription, privacy: .public)")
                translationProblem(.capture, error: error)
            }
        }
    }

    func translate(windows targets: [WindowTarget], inPanel: Bool = false, allowsCloud: Bool = false, requestID: UUID? = nil) async {
        guard let area = targets.combinedFrame else { return }
        await runReading(continuing: requestID, purpose: .translateArea) { [self] in
            if requestID == nil { highlight.show(area) }
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await translateImage(frame.image, scale: Self.scale(of: frame), over: area, source: targets.ownerNames,
                                     inPanel: inPanel, allowsCloud: allowsCloud)
            } catch {
                guard !Task.isCancelled else { return }
                Log.capture.error("Translate Area failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                translationProblem(.capture, error: error)
            }
        }
    }

    /// Reads `image`, translates it, and lays the translation over `frame`. When nothing could be
    /// translated (a language still to download, text already in the target, code), the area opens in
    /// the OCR panel, translated, which says why and offers a download or another language: a beep alone
    /// said nothing anyone could act on.
    private func translateImage(_ image: CGImage, scale: CGFloat, over frame: CGRect, source: String, inPanel: Bool, allowsCloud: Bool) async {
        let place = AppTextPlace(frame: frame, scale: scale)
        if inPanel {
            highlight.hide()
            openPanel(image: image, scale: scale, source: source, translating: true, place: place, allowsCloud: allowsCloud)
            return
        }
        let probe = LatencyProbe("ocr.translate-area")
        defer { probe.discard() }
        do {
            async let targetOptionsTask = availableTranslationTargets()
            let lines = try await pipeline.recognize(image).lines
            try Task.checkCancellation()
            let units = TranslationUnits.group(lines, image: image)
            guard !units.isEmpty else { return translationProblem(.empty) }
            let targetOptions = await targetOptionsTask
            try Task.checkCancellation()
            await presentTranslation(
                image: image, lines: lines, units: units, scale: scale, over: frame,
                source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud, probe: probe, isInitial: true
            )
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Translate Area failed: \(String(describing: error), privacy: .public)")
            translationProblem(.recognition, error: error)
        }
    }

    private func presentTranslation(
        image: CGImage, lines: [OCRLine], units: [TranslationUnit], scale: CGFloat, over frame: CGRect,
        source: String, place: AppTextPlace, targetOptions: [(id: String, name: String)], allowsCloud: Bool,
        probe: LatencyProbe?, isInitial: Bool, overrideTargetIdentifier: String? = nil
    ) async {
        let generation = lensGeneration
        // Initial reads are owned and cancelled by runReading. Only a language switch belongs to an existing lens.
        var canPresent: Bool { isInitial || (lensGeneration == generation && lens.onOpenInPanel != nil) }
        let targetIdentifier = overrideTargetIdentifier ?? settings.translationTarget
        let target: Locale.Language? = targetIdentifier.isEmpty ? nil : Locale.Language(identifier: targetIdentifier)
        // A change of language that fails opens the area in the panel, in that language, which says why and offers
        // Try Again or the download: a beep under a lens still in the old language said nothing.
        func openPanelInstead() {
            if let overrideTargetIdentifier { settings.translationTarget = overrideTargetIdentifier }
            if isInitial { highlight.hide() } else { closeLens() }
            openPanel(image: image, scale: scale, source: source, translating: true, place: place, cachedLines: lines, allowsCloud: allowsCloud)
        }
        do {
            // With the cloud model Settings chose, if any; when it can't, this Mac translates and the lens says so.
            let (outcome, translatedBy, failedWith) = try await translation(of: units, to: target, allowsCloud: allowsCloud)
            // Escape stopped it (the highlight has gone): nothing is laid over the area, nor the panel opened.
            try Task.checkCancellation()
            guard canPresent else { return }
            guard !outcome.translations.isEmpty else {
                let skipped = Dictionary(grouping: units.compactMap(\.skip), by: { "\($0)" }).map { "\($1.count) \($0)" }.sorted().joined(separator: ", ")
                Log.capture.notice("Translate Area translated nothing into \(outcome.target.minimalIdentifier, privacy: .public): \(units.count, privacy: .public) units, skipped \(skipped, privacy: .public), \(outcome.inTarget.count, privacy: .public) already in it, to download \(outcome.needsDownload.map(\.minimalIdentifier), privacy: .public); opening the panel")
                openPanelInstead()
                return
            }
            let rendering = await TranslationOverlay.render(
                image, lines: lines, units: units, translations: outcome.translations, language: outcome.target, scale: scale
            )
            try Task.checkCancellation()
            guard canPresent else { return }
            if let overrideTargetIdentifier {
                settings.translationTarget = overrideTargetIdentifier
            }
            probe?.end()
            if isInitial { onTextRecognized?() }
            let (text, translated) = Translator.text(of: units, outcome)
            guard let rendering else {
                // Reopening the image in the OCR panel would automatically submit it again.
                // Give the card the finished text, even after a target switch or a partial result.
                if isInitial { highlight.hide() } else { closeLens() }
                var result = TranslationCard.Result(outcome: outcome, text: text, translatedBy: translatedBy, failedWith: failedWith)
                result.overlayUnavailable = true
                showCard(
                    TranslationUnits.text(of: units), readAs: units, area: frame,
                    languages: targetOptions.map { Locale.Language(identifier: $0.id) }, near: NSEvent.mouseLocation,
                    completed: result, target: targetIdentifier, allowsCloud: allowsCloud
                )
                return
            }
            // The choice on this image (including Automatic) may differ from Settings by now.
            let displayedTarget = target.map(Translator.identifier(of:)) ?? ""
            let options = resolvedTargetOptions(base: targetOptions, current: displayedTarget)
            lens.saveDirectory = settings.exportDirectory
            lensOpen = true
            lens.show(
                rendering.image, original: image, scale: scale, over: frame, text: text, translated: translated,
                language: Translator.identifier(of: outcome.target), summary: Self.lensSummary(of: outcome, translatedBy: translatedBy),
                shortened: !rendering.truncated.isEmpty, needsDownload: !outcome.needsDownload.isEmpty, cloudFailure: failedWith,
                targetLanguage: target,
                availableTargetLanguages: options,
                preservePinned: !isInitial,
                onChangeTargetLanguage: { [weak self] identifier in
                    self?.changeLensTargetLanguage(
                        to: identifier, from: displayedTarget, image: image, lines: lines, units: units,
                        scale: scale, over: frame, source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud
                    )
                }
            )
            lens.onOpenInPanel = { [weak self] in
                self?.openPanel(image: image, scale: scale, source: source, translating: true, place: place, cachedLines: lines, allowsCloud: allowsCloud)
            }
            if isInitial { highlight.hide() }
            Log.capture.notice("Translate Area translated \(outcome.translations.count, privacy: .public) of \(units.count, privacy: .public) units into \(outcome.target.minimalIdentifier, privacy: .public) (cloud: \(translatedBy != nil ? "translated" : failedWith != nil ? "failed" : "none", privacy: .public)), \(rendering.truncated.count, privacy: .public) shortened")
        } catch {
            guard !Task.isCancelled, canPresent else { return }
            Log.capture.error("Translate Area failed: \(String(describing: error), privacy: .public)")
            if !isInitial { lens.setTranslating(false) }
            translationProblem(.translation, error: error)
        }
    }

    /// Translates `units` with the cloud model Settings chose, when there is one and the area may go to the cloud, else
    /// on this Mac; when the model can't, this Mac translates in its place. `translatedBy`: the model's name when it
    /// translated; `failedWith`: its name when it couldn't.
    /// `source`: the language the text is in, when the person said (the Translation Card's menu); else it is detected.
    private func translation(
        of units: [TranslationUnit], to target: Locale.Language?, from source: Locale.Language? = nil, allowsCloud: Bool
    ) async throws -> (outcome: Translator.Outcome, translatedBy: String?, failedWith: String?) {
        if allowsCloud, let cloud = cloudTranslation?() {
            do {
                return (try await translator.translate(units, to: target, from: source, with: cloud.translate), cloud.model.displayName, nil)
            } catch let error where !(error is CancellationError) && !Task.isCancelled {
                Log.capture.error("Translate Area couldn't translate with the cloud model, translating on this Mac: \((error as? CloudReadingError)?.logDescription ?? String(describing: type(of: error)), privacy: .public)")
                return (try await translator.translate(units, to: target, from: source), nil, cloud.model.displayName)
            }
        }
        return (try await translator.translate(units, to: target, from: source), nil, nil)
    }

    /// The lens's summary: "English → Chinese, Simplified", and "· Claude" after it when the cloud model translated it.
    private static func lensSummary(of outcome: Translator.Outcome, translatedBy model: String?) -> String {
        let sources = ListFormatter.localizedString(byJoining: outcome.sources.map { Translator.name(of: $0) })
        let target = Translator.name(of: outcome.target)
        let summary = sources.isEmpty ? target : "\(sources) → \(target)"
        return model.map { "\(summary) · \($0)" } ?? summary
    }

    private func changeLensTargetLanguage(
        to identifier: String, from displayed: String, image: CGImage, lines: [OCRLine], units: [TranslationUnit],
        scale: CGFloat, over frame: CGRect, source: String, place: AppTextPlace,
        targetOptions: [(id: String, name: String)], allowsCloud: Bool
    ) {
        guard lensOpen else { return }
        invalidateLensTranslation()
        // Choosing the displayed language while a different one is pending just cancels the switch.
        guard identifier != displayed else {
            lens.setTranslating(false)
            return
        }
        lens.setTranslating(true)
        lensRetranslation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.presentTranslation(
                image: image, lines: lines, units: units, scale: scale, over: frame,
                source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud, probe: nil, isInitial: false,
                overrideTargetIdentifier: identifier
            )
        }
    }

    private func availableTranslationTargets() async -> [(id: String, name: String)] {
        await translationTargets().map {
            (id: Translator.identifier(of: $0), name: Translator.name(of: $0))
        }
    }

    /// The languages there are to translate into (`Translator.targets()`), asked for once.
    private func translationTargets() async -> [Locale.Language] {
        if cachedTranslationTargets.isEmpty {
            cachedTranslationTargets = await Translator.targets()
        }
        return cachedTranslationTargets
    }

    private func resolvedTargetOptions(base: [(id: String, name: String)], current: String) -> [(id: String, name: String)] {
        var options = base
        if !current.isEmpty, !options.contains(where: { $0.id.caseInsensitiveCompare(current) == .orderedSame }) {
            let language = Locale.Language(identifier: current)
            options.insert((id: Translator.identifier(of: language), name: Translator.name(of: language)), at: 0)
        }
        return options
    }

    // MARK: Translate Text

    /// What Translate Text reads: the area dragged over or the windows picked, where it is on screen, what it is of (as
    /// the Recognized Text window names it), and how it is captured.
    private struct TextToTranslate {
        var area: CGRect
        var source: String
        var capture: @MainActor () async throws -> CapturedFrame
    }

    /// Translate Text: drag over text, or pick a window, and the Translation Card opens beside the pointer with the text
    /// and its translation, which can be changed, translated from and into other languages, and copied. While Keep Open
    /// holds the card, the text goes into it where it is.
    func translateText() {
        guard !overlay.isActive else { return }
        let requestID = UUID()
        beginRequest(requestID, selecting: true, purpose: .translateText)
        let pipeline = pipeline
        warmup = Task { await pipeline.prewarm() }
        overlay.freezesScreen = settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            guard let self, activeRequest == requestID else { return }
            selectingRequest = nil
            warmup?.cancel()
            warmup = nil
            let pointer = NSEvent.mouseLocation
            let picked: TextToTranslate?
            switch TextSelection(outcome) {
            case .region(let rect, _, let frozen):
                picked = TextToTranslate(area: rect, source: String(localized: "Screen Area")) { try await self.capture(rect, frozen: frozen) }
            case .windows(let targets, _):
                picked = textToTranslate(in: targets)
            case .cancelled:
                picked = nil
            }
            guard let picked else {
                finishRequest()
                return
            }
            highlight.show(picked.area)
            Task { await self.translateText(picked, near: pointer, requestID: requestID) }
        }
    }

    /// The windows picked, for Translate Text to read; nil for none.
    private func textToTranslate(in targets: [WindowTarget]) -> TextToTranslate? {
        guard let area = targets.combinedFrame else { return nil }
        return TextToTranslate(area: area, source: targets.ownerNames) { [self] in
            try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
        }
    }

    /// Captures and reads what was picked, and shows its text in the Translation Card by `pointer`, which translates it
    /// as Translate Area does (with the cloud model Settings chose, if any). With no text in it, or when it can't be
    /// captured, the highlight fades with the beep, as for Capture Text.
    private func translateText(_ picked: TextToTranslate, near pointer: CGPoint, requestID: UUID) async {
        await runReading(continuing: requestID) { [self] in
            var stage = TranslationProblem.capture
            do {
                let frame = try await picked.capture()
                stage = .recognition
                try Task.checkCancellation()
                let probe = LatencyProbe("ocr.translate-text")
                defer { probe.discard() }
                async let targets = translationTargets()
                let lines = try await pipeline.recognize(frame.image).lines
                try Task.checkCancellation()
                let read = TranslationUnits.group(lines, image: frame.image)
                let text = TranslationUnits.text(of: read)
                let languages = await targets
                try Task.checkCancellation()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    Log.capture.notice("Translate Text found no text")
                    translationProblem(.empty)
                    return
                }
                probe.end()
                onTextRecognized?()
                highlight.hide()
                let scale = Self.scale(of: frame)
                let place = AppTextPlace(frame: picked.area, scale: scale)
                let source = picked.source
                showCard(text, readAs: read, area: picked.area, languages: languages, near: pointer) { [weak self] in
                    self?.openPanel(image: frame.image, scale: scale, source: source, translating: true, place: place, cachedLines: lines)
                }
                Log.capture.notice("Translate Text read \(lines.count, privacy: .public) lines")
            } catch {
                guard !Task.isCancelled else { return }
                Log.capture.error("Translate Text failed: \(String(describing: error), privacy: .public)")
                translationProblem(stage, error: error)
            }
        }
    }

    /// A completed translation needs no new request. Download only asks macOS for the missing pair.
    private func showCard(
        _ text: String, readAs read: [TranslationUnit], area: CGRect, languages: [Locale.Language], near pointer: CGPoint,
        completed: TranslationCard.Result? = nil, target: String? = nil, allowsCloud: Bool = true, openInWindow: (() -> Void)? = nil
    ) {
        func translate(allowsCloud: Bool) -> TranslationCard.Translate {
            { [weak self] text, from, into in
                guard let self else { throw CancellationError() }
                return try await cardTranslation(of: text, readAs: read, from: from, to: into, allowsCloud: allowsCloud)
            }
        }
        languageDownload.cancel()
        card.show(
            text, near: pointer, selection: area, target: target ?? settings.translationTarget, languages: languages, completed: completed,
            translateAfterDownload: translate(allowsCloud: false), translate: translate(allowsCloud: allowsCloud),
            onChangeTarget: { [weak self] identifier in self?.settings.translationTarget = identifier },
            openInWindow: openInWindow,
            download: { [weak self] language, target, finished in
                guard let self else { return finished(false) }
                let provider = self.settings.translationModel
                self.languageDownload.show(.init(source: language, target: target)) { [weak self] succeeded in
                    finished(succeeded && self?.settings.translationModel == provider)
                }
            }
        )
    }

    /// The Translation Card's translation of `text`, each of its lines translated as Translate Area translates a
    /// paragraph, with the cloud model Settings chose when there is one. A line still as one of `read` has it is told as
    /// it was read (`TranslationUnits.lines(of:read:)`).
    private func cardTranslation(
        of text: String, readAs read: [TranslationUnit], from source: Locale.Language?, to target: Locale.Language?, allowsCloud: Bool
    ) async throws -> TranslationCard.Result {
        try Task.checkCancellation()
        cancelTranslatorRelease()
        defer { scheduleTranslatorRelease() }
        let units = TranslationUnits.lines(of: text, read: read)
        let (outcome, translatedBy, failedWith) = try await translation(of: units, to: target, from: source, allowsCloud: allowsCloud)
        Log.capture.notice("Translate Text translated \(outcome.translations.count, privacy: .public) of \(units.count, privacy: .public) lines into \(outcome.target.minimalIdentifier, privacy: .public) (cloud: \(translatedBy != nil ? "translated" : failedWith != nil ? "failed" : "none", privacy: .public))")
        return TranslationCard.Result(
            outcome: outcome, text: Translator.text(of: text, lines: units, outcome), translatedBy: translatedBy, failedWith: failedWith
        )
    }

    #if DEBUG
    func revealLensControls() { lens.revealControls() }

    func translate(_ image: CGImage, scale: CGFloat, over frame: CGRect, source: String, inPanel: Bool, allowsCloud: Bool = false) async {
        await runReading(purpose: .translateArea) { [self] in
            await translateImage(image, scale: scale, over: frame, source: source, inPanel: inPanel, allowsCloud: allowsCloud)
        }
    }
    #endif

    private func invalidateLensTranslation() {
        lensRetranslation?.cancel()
        lensRetranslation = nil
        lensGeneration &+= 1
    }

    func closeLens() {
        lensOpen = false
        invalidateLensTranslation()
        lens.close(animated: false)
    }

    /// The terminals whose windows keep their text as the program printed it: a listing in columns there (`ls -l`) isn't
    /// read as a table, which the layout model takes it for (Docs/ocr.md › The VLM pack).
    nonisolated static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        "com.termius-dmg.mac", "org.tabby",
    ]

    /// Whether the picture at `place` (of the screen; none for a file or the clipboard) is of a terminal: a picked
    /// window's own app, else the app whose standard window is in front at the middle of the area, OhMyShot's own left out.
    func isTerminal(_ place: AppTextPlace?) -> Bool {
        guard let place else { return false }
        let pid = place.pid ?? Optional(place.frame).flatMap { area -> pid_t? in
            let middle = displays.layout.flipped(CGPoint(x: area.midX, y: area.midY))
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.lazy.compactMap { info -> pid_t? in
                guard (info[kCGWindowLayer as String] as? Int) == 0,
                      let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner != ProcessInfo.processInfo.processIdentifier,
                      let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                      CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(middle)
                else { return nil }
                return owner
            }.first
        }
        guard let pid, let identifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return Self.terminals.contains(identifier)
    }

    /// Option held when a Capture Text or Capture Formula drag ends. Also used by scripted checks.
    func openPanel(region rect: CGRect, frozen: CapturedFrame? = nil, allowsCloud: Bool = true) async {
        do {
            let frame = try await capture(rect, frozen: frozen)
            try Task.checkCancellation()
            openPanel(image: frame.image, scale: Self.scale(of: frame), source: String(localized: "Screen Area"),
                      place: Self.place(of: frame), allowsCloud: allowsCloud)
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Capture Text failed to capture: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// Opens the OCR panel on the windows picked, each captured on its own, so a cloud model chosen there never gets
    /// what lies between them.
    func openPanel(windows targets: [WindowTarget], allowsCloud: Bool) async {
        do {
            let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
            try Task.checkCancellation()
            let title = targets.count == 1 ? targets[0].title.flatMap { $0.isEmpty ? nil : $0 } : nil
            openPanel(
                image: frame.image, scale: Self.scale(of: frame), source: title.map { "\(targets.ownerNames) – \($0)" } ?? targets.ownerNames,
                place: Self.place(of: frame, windows: targets), allowsCloud: allowsCloud
            )
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Capture Text failed to capture the windows: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// The region as the overlay held it still when the screen was frozen, else captured now, on one
    /// display or across several.
    private func capture(_ rect: CGRect, frozen: CapturedFrame?) async throws -> CapturedFrame {
        if let frozen { return frozen }
        return try await capturer.captureArea(rect, in: displays.layout)
    }

    private static func scale(of frame: CapturedFrame) -> CGFloat {
        frame.frame.width > 0 ? CGFloat(frame.image.width) / frame.frame.width : 1
    }

    // MARK: Debug

    #if DEBUG
    /// Shows the card in a given state with sample text, for screenshots of the card itself.
    func previewCard(_ state: String, near selection: CGRect) {
        readingState = ReadingState()
        switch state {
        case "highlight":
            highlight.show(selection)
        case "empty":
            presentCard(.empty, near: selection)
        case "single":
            presentCard(.copied(text: "7", joined: false, canJoin: false), near: selection)
        case "formula":
            presentCard(.copiedFormula(latex: #"\mathrm{Attention}(Q,K,V)=\mathrm{softmax}\left(\frac{QK^{T}}{\sqrt{d_{k}}}\right)V"#), near: selection)
        case "no-formula":
            presentCard(.noFormula, near: selection)
        case "not-copied":
            presentCard(.notCopied(text: "OhMyShot Release Notes\nCapture text from anything on screen."), near: selection, note: String(localized: "You copied something else while it was read."))
        case "cloud":
            presentCard(.copied(text: "OhMyShot Release Notes\nCapture text from anything on screen.", joined: false, canJoin: false), near: selection, note: String(localized: "Read by \("Claude")"))
        default:
            let sample = "截图完成后，卡片会出现在屏幕左下角，可以直接拖到其他应用里。\nPress Copy to put the capture on the clipboard.\n历史记录会保留一周，之后自动删除。\nVersion 0.1.0 (build 42)"
            presentCard(.copied(text: sample, joined: false, canJoin: true), near: selection)
        }
    }

    /// Opens the panel with a stand-in for recognition, to show the loading and failure states.
    func previewPanel(image: CGImage, scale: CGFloat, source: String, analyze: @escaping @Sendable (CGImage) async throws -> TextAnalysis) {
        let controller = panel ?? makePanel()
        panel = controller
        controller.show(image: image, scale: scale, source: source, elements: panelElements(), analyze: analyze)
    }

    /// Sets the open panel's pane, line breaks, selected or hovered line, and whether the text was edited.
    func previewPanelState(
        pane: String?, joinLines: Bool?, selectLine: Int?, hoverLine: Int?, edited: Bool, translate: Bool?, target: String?, cloud: String? = nil
    ) {
        panel?.preview(
            pane: pane, joinLines: joinLines, selectLine: selectLine, hoverLine: hoverLine, edited: edited, translate: translate, target: target,
            cloud: cloud
        )
    }

    /// Closes the panel, so the next one is made anew (with the cloud model then in place).
    func closePanel() {
        panel?.close()
    }

    /// Capture Text's reading of a picture, as after a person's drag over `selection` (the cloud model too, while
    /// Settings says so, with `allowsCloud`), without touching the clipboard.
    func previewRecognition(of image: CGImage, near selection: CGRect, joinLines: Bool, allowsCloud: Bool, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            await recognize(image, selection: selection, joinLines: joinLines, copiesToClipboard: false, allowsCloud: allowsCloud, done: done)
        }
    }

    /// Shows a failure to open, as a broken file or an empty clipboard would.
    func previewPanelFailure(_ failure: TextRecognitionWindowController.OpenFailure) {
        showFailure(failure, source: "Demo")
    }
    #endif
}

private extension [WindowTarget] {
    /// The windows' apps, each named once, as a list in the reader's language ("Safari and Notes").
    var ownerNames: String {
        var named = Set<String>()
        return ListFormatter.localizedString(byJoining: map(\.ownerName).filter { named.insert($0).inserted })
    }
}
