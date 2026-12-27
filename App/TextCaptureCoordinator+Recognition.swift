import AppKit
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSOCR
import OMSUI
import OSLog
import UniformTypeIdentifiers

private typealias CloudTextReader = (model: CloudModel, read: @Sendable (CGImage, Bool) async throws -> CloudReading)
private typealias ElementsTask = Task<TextRecognitionWindowController.Elements.Found, Never>

extension NSPasteboard {
    func writeRecognizedText(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        clearContents()
        return writeObjects([item])
    }
}

private struct TextDelivery {
    let selection: CGRect
    let joinLines: Bool
    let copiesToClipboard: Bool
    let clipboard: Int?
    let done: ((String?) -> Void)?

    var clipboardChanged: Bool {
        guard let clipboard else { return false }
        return NSPasteboard.general.changeCount != clipboard
    }
}

extension TextCaptureCoordinator {
    /// The URL API's `capture-text` with a file: its text goes to the clipboard as a selection's does, the card (when
    /// it is on) by the pointer. Nothing is highlighted: the picture is not on screen.
    func recognize(fileAt url: URL, joinLines: Bool, copiesToClipboard: Bool = true, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            let loaded = await Self.load(.file(url), fallbackScale: 1)
            guard !Task.isCancelled else { done?(nil); return }
            guard let loaded else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to recognize its text")
                clearResultCard()
                highlight.finish(copied: nil, announces: true, announcement: String(localized: "The image couldn’t be read."))
                done?(nil)
                return
            }
            await recognize(
                loaded.image, selection: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                joinLines: joinLines, copiesToClipboard: copiesToClipboard, done: done
            )
        }
    }

    /// A picture's text as Capture Text puts it together, or nil when it has none; nothing is copied or shown. For a
    /// shortcut's Recognize Text in Image.
    func text(in image: CGImage, joinLines: Bool) async -> String? {
        do {
            let lines = try await pipeline.recognize(image).lines
            let text = TextAssembler.assemble(lines, options: .init(joinsWrappedLines: joinLines))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if !Task.isCancelled { onTextRecognized?() }
            return text
        } catch {
            Log.capture.error("Recognizing a shortcut's picture failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// A picture file's text as Capture Text puts it together, or nil when it has none; nothing is copied or shown. It is
    /// read on this Mac, never by the cloud model: in the text reader, with the second reading, formula, and VLM packs
    /// installed, so the app is no larger after it (Docs/perf.md, M5 — power gate), or here while the reader isn't in
    /// the app. For a shortcut's Recognize Text in Image, and Copy Text on a Quick Access card or in Capture History.
    func text(ofPictureAt url: URL, joinLines: Bool, ownsTemporaryInput: Bool = false, reportingFailures: Bool = false) async throws -> String? {
        guard let reader = readers?() else {
            defer { if ownsTemporaryInput { try? FileManager.default.removeItem(at: url) } }
            // Batch reading distinguishes a blank page from an unreadable one, and can read a long PNG in bands.
            if reportingFailures {
                let lines = try await pipeline.recognize(fileAt: url).lines
                let text = TextAssembler.assemble(lines, options: .init(joinsWrappedLines: joinLines))
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            }
            guard let loaded = await Self.load(.file(url), fallbackScale: 1) else { return nil }
            return await text(in: loaded.image, joinLines: joinLines)
        }
        do {
            let text = try await TextReaderTool.text(
                ofPictureAt: url, joinsWrappedLines: joinLines, pack: reader.second?.folder,
                formulas: reader.formula, vlm: reader.vlm, seconds: reader.vlm != nil ? Self.panelTableWait : nil,
                languages: settings.ocrLanguages,
                helper: reader.helper, ownsTemporaryInput: ownsTemporaryInput, onInvalidPack: reader.onInvalidPack
            )
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        } catch let failure as TextReaderTool.Failure {
            if case .invalidPack(let folder) = failure { reader.onInvalidPack?(folder) }
            if reportingFailures { throw failure }
            // Preserve the single-picture actions' existing no-text feedback.
            Log.capture.error("Recognizing a picture's text failed: \(String(describing: failure), privacy: .public)")
            return nil
        }
    }

    private var showsCard: Bool { settings.showTextResult }

    /// With the formula pack installed, the formulas in the picture are found and read in the text reader beside Vision's
    /// reading, and the text copied holds each as LaTeX (Docs/ocr.md › Formulas among text); with the VLM pack, its tables
    /// and charts, a row a line, where they bear themselves out (Docs/ocr.md › The VLM pack); the highlight stays on until
    /// they are in. While Settings has Capture Text read with the cloud model (and `allowsCloud`), the picture goes
    /// to it beside them, and its text is copied once it comes; when it can't read the picture (or takes over
    /// `cloudWait`), this Mac's reading is copied, and the card says so even when it is off.
    ///
    /// While Settings says so, the app under `place` (where the picture was on screen) is asked for the text it shows
    /// where Vision read its lines, and the lines it shows alike take its characters (L0, Docs/ocr.md › Text from apps);
    /// the card then says the text came from that app. The cloud model's text, when it comes, is copied as it reads.
    func recognize(
        _ image: CGImage, selection: CGRect, place: AppTextPlace? = nil, joinLines: Bool, copiesToClipboard: Bool, allowsCloud: Bool = false,
        capturedScale: CGFloat? = nil,
        done: ((String?) -> Void)? = nil
    ) async {
        guard !Task.isCancelled else { done?(nil); return }
        let capturedScale = capturedScale ?? (selection.width > 0 ? CGFloat(image.width) / selection.width : 1)
        var snapshot = CapturedSnapshot(
            image: image, scale: capturedScale, source: String(localized: "Screen Area"), place: place, allowsCloud: allowsCloud
        )
        let probe = LatencyProbe("ocr.recognize")
        defer { probe.discard() }
        let cloud = allowsCloud ? captureTextCloud?() : nil
        let clipboard = copiesToClipboard && cloud != nil ? NSPasteboard.general.changeCount : nil
        let delivery = TextDelivery(selection: selection, joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                                    clipboard: clipboard, done: done)
        let cloudReading = startCloudReading(cloud, image: image, delivery: delivery)
        waitingForCloud = cloudReading
        let reader = readers?()
        let second = settings.usesSecondReadingInCaptureText ? reader?.second : nil
        var formulas = startElementReading(reader, image: image, place: place)
        defer {
            cloudReading?.cancel()
            formulas?.cancel()
        }
        let currentPipeline = pipeline
        let vision = await readVisionLines(image, with: currentPipeline)
        let visionLines = vision?.lines
        guard !Task.isCancelled else { done?(nil); return }
        // A photograph of a page Vision read put straight: its tables and formulas are read on it straightened too.
        if let how = vision?.straightening, formulas != nil {
            let picture = await how.drawn(from: image)
            guard !Task.isCancelled else { done?(nil); return }
            if let picture {
                formulas?.cancel()
                formulas = startElementReading(reader, image: picture, place: place, straightening: how)
            }
        }
        snapshot.cachedLines = visionLines
        // Asked at once, while the screen still shows what the picture does: before any wait for the cloud model.
        let appText = Self.appText(for: visionLines, in: settings.readsAppText ? place : nil, layout: displays.layout)

        var note: String?
        if let cloud, let cloudReading {
            guard let fallback = await finishCloudReading(cloudReading, cloud: cloud, snapshot: &snapshot,
                                                          formulas: formulas, probe: probe, delivery: delivery) else { return }
            note = fallback
        }
        guard var lines = visionLines else {
            formulas?.cancel()
            finishEmptyReading(snapshot, note: note, delivery: delivery)
            return
        }
        await refineSecondReading(&lines, image: image, reader: reader, second: second, snapshot: &snapshot)
        let appNote = await mergeAppReading(appText, into: &lines)
        if let formulas, !(await mergeElements(formulas, lines: &lines, image: image, pipeline: currentPipeline, snapshot: &snapshot)) {
            done?(nil)
            return
        }
        snapshot.cachedLines = lines
        guard !Task.isCancelled else { done?(nil); return }
        probe.end()
        await presentRecognizedLines(lines, snapshot: snapshot, note: note, appNote: appNote, delivery: delivery)
    }

    private func startCloudReading(
        _ cloud: CloudTextReader?, image: CGImage, delivery: TextDelivery
    ) -> Task<CloudReading, any Error>? {
        if let cloud, !cloud.model.isLocal { showCloudStatus(cloud.model, over: delivery.selection) }
        let joinLines = delivery.joinLines
        return cloud.map { cloud in Task { try await cloud.read(image, joinLines) } }
    }

    private func showCloudStatus(_ model: CloudModel, over selection: CGRect) {
        guard selection.width > 0, selection.height > 0 else { return }
        let host = model.host ?? model.displayName
        highlight.updateStatus(highlight.takesEscape
            ? String(localized: "Sending to \(host)… · Esc")
            : String(localized: "Sending to \(host)…"))
    }

    /// - Parameter straightening: how `image` was put straight from the picture captured, whose pixels what is found is
    ///   handed back in.
    private func startElementReading(
        _ reader: TextReaderPacks.Installed?, image: CGImage, place: AppTextPlace?, straightening: Straightening? = nil
    ) -> ElementsTask? {
        let vlm = reader?.vlm.flatMap { isTerminal(place) ? nil : $0 }
        if reader?.vlm != nil, vlm == nil, straightening == nil { Log.capture.notice("Capture Text leaves the tables to Vision: the picture is of a terminal") }
        return reader.flatMap { reader in
            guard reader.formula != nil || vlm != nil else { return nil }
            return Task {
                let found = await Self.elements(in: image, formulas: reader.formula, vlm: vlm, seconds: vlm != nil ? Self.tableWait : nil,
                                                helper: reader.helper, onInvalidPack: reader.onInvalidPack)
                return straightening.map { found.original(through: $0) } ?? found
            }
        }
    }

    private func readVisionLines(_ image: CGImage, with currentPipeline: VisionPipeline) async -> (lines: [OCRLine], straightening: Straightening?)? {
        do {
            #if DEBUG
            if let stall = debugStall { try await Task.sleep(for: stall) }
            #endif
            let result = try await currentPipeline.recognize(image)
            return (result.lines, result.straightening)
        } catch {
            if !Task.isCancelled { Log.capture.error("Capture Text failed to recognize: \(String(describing: error), privacy: .public)") }
            return nil
        }
    }

    private func finishCloudReading(
        _ cloudReading: Task<CloudReading, any Error>, cloud: CloudTextReader, snapshot: inout CapturedSnapshot,
        formulas: ElementsTask?, probe: LatencyProbe, delivery: TextDelivery
    ) async -> String? {
        if cloud.model.isLocal { showCloudStatus(cloud.model, over: delivery.selection) }
        let started = ContinuousClock.now
        let outcome = await Self.first(cloudReading, within: Self.cloudWait)
        guard !Task.isCancelled else { delivery.done?(nil); return nil }
        waitingForCloud = nil
        let note: String
        switch outcome {
        case .success(let cloudText)? where !cloudText.isComplete:
            snapshot.cachedCloud = cloudText
            snapshot.cachedCloudModel = cloud.model
            note = String(localized: "\(cloud.model.displayName) stopped before the end of the text. Using this Mac’s reading instead.")
        case .success(let cloudText)?:
            snapshot.cachedCloud = cloudText
            snapshot.cachedCloudModel = cloud.model
            let text = cloudText.text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                deliverCloudText(text, cloud: cloud, snapshot: snapshot, started: started, formulas: formulas, probe: probe, delivery: delivery)
                return nil
            }
            note = String(localized: "\(cloud.model.displayName) found no text. Using this Mac’s reading instead.")
        case .failure(let error)?:
            note = String(localized: "\(cloud.model.displayName) couldn’t read it. Using this Mac’s reading instead. \(error.localizedDescription)")
        case nil:
            cloudReading.cancel()
            note = String(localized: "\(cloud.model.displayName) took too long. Using this Mac’s reading instead.")
        }
        highlight.updateStatus(nil)
        Log.capture.notice("Capture Text falls back to this Mac's reading: the cloud model gave no complete text")
        return note
    }

    private func deliverCloudText(
        _ text: String, cloud: CloudTextReader, snapshot: CapturedSnapshot, started: ContinuousClock.Instant,
        formulas: ElementsTask?, probe: LatencyProbe, delivery: TextDelivery
    ) {
        onTextRecognized?()
        formulas?.cancel()
        probe.end()
        let readBy = String(localized: "Read by \(cloud.model.displayName)")
        Log.capture.notice("Capture Text read \(text.count, privacy: .public) characters with the cloud model, \(String(describing: ContinuousClock.now - started), privacy: .public) after Vision's reading")
        let result = ReadingResult(text: text, selection: delivery.selection, note: readBy)
        finishText(result, snapshot: snapshot, delivery: delivery, showsCard: showsCard)
    }

    private func refineSecondReading(
        _ lines: inout [OCRLine], image: CGImage, reader: TextReaderPacks.Installed?, second: TextReaderPack?, snapshot: inout CapturedSnapshot
    ) async {
        guard let reader, let second, SecondReading.wanted(lines),
              let secondLines = await Self.secondReading(of: image, beside: lines, with: second, helper: reader.helper, onInvalidPack: reader.onInvalidPack)
        else { return }
        lines = SecondReading.merged(lines, with: secondLines)
        snapshot.secondReadingDone = true
    }

    private func mergeAppReading(_ appText: Task<AppTextReading, Never>?, into lines: inout [OCRLine]) async -> String? {
        guard let appText else { return nil }
        let reading = await appText.value
        let merge = AppTextMerge.merged(lines, with: reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) })
        Self.log(reading, merge, of: lines.count, in: "Capture Text")
        let appNote = merge.source.map { String(localized: "Text from \($0)") }
        lines = merge.lines
        return appNote
    }

    private func mergeElements(
        _ formulas: ElementsTask, lines: inout [OCRLine], image: CGImage, pipeline currentPipeline: VisionPipeline, snapshot: inout CapturedSnapshot
    ) async -> Bool {
        let started = ContinuousClock.now
        // Its own task: Escape reaches it through this wait, and ends the run of the text reader.
        let found = await withTaskCancellationHandler {
            await formulas.value
        } onCancel: {
            formulas.cancel()
        }
        guard !Task.isCancelled else { return false }
        if !found.formulas.isEmpty {
            lines = await currentPipeline.lines(lines, with: found.formulas, in: image)
            Log.capture.notice("Capture Text put \(found.formulas.count, privacy: .public) formulas into its text, \(String(describing: ContinuousClock.now - started), privacy: .public) after Vision's reading")
        }
        let merge = found.tables.isEmpty ? nil : TableMerge.merged(
            lines, with: found.tables, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        )
        await cacheElements(found, merge: merge, lines: lines, image: image, pipeline: currentPipeline, snapshot: &snapshot)
        if let merge {
            lines = merge.lines
            Self.log(merge, of: found.tables, in: "Capture Text", after: ContinuousClock.now - started)
        }
        return true
    }

    private func cacheElements(
        _ found: TextRecognitionWindowController.Elements.Found, merge: TableMerge.Merged?, lines: [OCRLine], image: CGImage,
        pipeline currentPipeline: VisionPipeline, snapshot: inout CapturedSnapshot
    ) async {
        guard !found.formulas.isEmpty || merge != nil else { return }
        if showsCard {
            snapshot.cachedAnalysis = try? await currentPipeline.analysis(reusing: lines, in: image)
        }
        snapshot.recognizedElements = .init(
            formulas: found.formulas, visionTables: snapshot.cachedAnalysis?.tables, tableMerge: merge, translationLines: lines
        )
    }

    private func presentRecognizedLines(
        _ lines: [OCRLine], snapshot: CapturedSnapshot, note: String?, appNote: String?, delivery: TextDelivery
    ) async {
        let selection = delivery.selection, joinLines = delivery.joinLines, copiesToClipboard = delivery.copiesToClipboard
        // The card says where the text came from only when it shows anyway.
        let recognition = Recognition(lines: lines, selection: selection, joined: joinLines, copiesToClipboard: copiesToClipboard, note: note ?? (showsCard ? appNote : nil))
        let text = recognition.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await presentCodes(in: snapshot, note: note, delivery: delivery)
            return
        }
        onTextRecognized?()
        Log.capture.notice("Capture Text read \(text.count, privacy: .public) characters in \(lines.count, privacy: .public) lines")
        // The cloud model's failure is said even with the card off: Capture Text would otherwise read differently
        // without a word.
        let result = ReadingResult(text: text, selection: selection, note: recognition.note, recognition: recognition)
        finishText(result, snapshot: snapshot, delivery: delivery, showsCard: showsCard || note != nil)
    }

    private func presentCodes(in snapshot: CapturedSnapshot, note: String?, delivery: TextDelivery) async {
        let detectedCodes = (try? await VisionPipeline.selectionCodes(in: snapshot.image)) ?? []
        guard !Task.isCancelled else { delivery.done?(nil); return }
        var seenPayloads = Set<String>()
        let uniqueCodes = detectedCodes.filter { seenPayloads.insert($0.payload).inserted }
        guard !uniqueCodes.isEmpty else {
            Log.capture.notice("Capture Text found no text")
            finishEmptyReading(snapshot, note: note, delivery: delivery)
            return
        }
        let copiedText = uniqueCodes.map(\.payload).joined(separator: "\n")
        let foundCodes = uniqueCodes.map { FoundCode(payload: $0.payload, isMatrix: $0.kind.isMatrix, box: $0.box) }
        let codeSummary = summary(of: foundCodes)
        onTextRecognized?()
        let announcement = foundCodes.count == 1
            ? String(localized: "Copied \(foundCodes[0].displaySummary)")
            : codeSummary
        Log.capture.notice("Capture Text read \(uniqueCodes.count, privacy: .public) code(s), \(copiedText.count, privacy: .public) characters")
        let result = ReadingResult(text: copiedText, selection: delivery.selection, note: note ?? codeSummary)
        finishText(result, snapshot: snapshot, delivery: delivery, showsCard: showsCard || note != nil, announcement: announcement)
    }

    private func summary(of foundCodes: [FoundCode]) -> String {
        guard foundCodes.count == 1 else { return String(localized: "Copied \(foundCodes.count) codes") }
        let code = foundCodes[0]
        let summary = code.displaySummary
        return summary == code.payload
            ? (code.isMatrix ? String(localized: "Copied QR code") : String(localized: "Copied barcode"))
            : summary
    }

    private func finishEmptyReading(_ snapshot: CapturedSnapshot, note: String?, delivery: TextDelivery) {
        let presentsCard = showsCard || note != nil
        highlight.finish(copied: nil, announces: !presentsCard)
        if presentsCard { presentCard(.empty, near: delivery.selection, note: note, openInPanel: openInPanel(for: snapshot)) }
        else { clearResultCard() }
        delivery.done?(nil)
    }

    /// The apps' text at the lines' places (L0), being read for `budget` at most; nil while Settings leaves it off (no
    /// `place`), while Accessibility is off for OhMyShot, or with no lines to ask about.
    private nonisolated static func appText(
        for lines: [OCRLine]?, in place: AppTextPlace?, layout: DisplayLayout, within budget: Duration = .milliseconds(150)
    ) -> Task<AppTextReading, Never>? {
        guard let place, let lines, !lines.isEmpty, AppText.isAllowed else { return nil }
        let boxes = lines.map(\.box)
        return Task { await AppText.read(boxes, in: place, layout: layout, within: budget) }
    }

    /// What the apps said, in numbers alone: never their text.
    private nonisolated static func log(_ reading: AppTextReading, _ merge: AppTextMerge.Merged, of count: Int, in reader: String) {
        let apps = Set(reading.lines.map(\.app)).count
        var extra = ""
        if merge.dropped > 0 { extra += ", \(merge.dropped) scraps dropped" }
        if reading.outOfTime { extra += ", out of time after \(reading.asked) lines" }
        if reading.secure > 0 { extra += ", \(reading.secure) over password fields" }
        Log.capture.notice("\(reader, privacy: .public) took \(merge.taken.count, privacy: .public) of \(count, privacy: .public) lines from \(apps, privacy: .public) apps (\(merge.changed, privacy: .public) changed); \(reading.lines.count, privacy: .public) answered at \(reading.points, privacy: .public) points in \(String(describing: reading.duration), privacy: .public)\(extra, privacy: .public)")
    }

    /// The task's outcome, or nil when it takes longer than `limit` (the task goes on; the caller may cancel it).
    nonisolated static func first<Value: Sendable, Failure: Error>(_ task: Task<Value, Failure>, within limit: Duration) async -> Result<Value, Failure>? {
        let (outcomes, outcome) = AsyncStream.makeStream(of: Result<Value, Failure>?.self)
        let waiting = Task {
            outcome.yield(await task.result)
            outcome.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            outcome.yield(nil)
            outcome.finish()
        }
        defer {
            waiting.cancel()
            timer.cancel()
        }
        for await first in outcomes { return first }
        return nil
    }

    struct ReadingResult {
        let text: String
        let selection: CGRect
        let note: String?
        var recognition: Recognition?
        var formula = false

        var copiedCard: TextResultHUD.State {
            if formula { return .copiedFormula(latex: text) }
            guard let recognition else { return .copied(text: text, joined: false, canJoin: false) }
            // Offer the switch only when joining lines would change the text.
            var other = recognition
            other.joined.toggle()
            return .copied(text: text, joined: recognition.joined, canJoin: other.text != text)
        }
    }

    /// The card can retry a refused write or toggle a delivered reading. Neither action retains the screenshot.
    struct ReadingState {
        private(set) var last: Recognition?
        private(set) var uncopied: ReadingResult?

        mutating func publish(
            _ result: ReadingResult, copiesToClipboard: Bool, clipboardChanged: Bool, write: (String) -> Bool
        ) -> Bool {
            let delivered = !copiesToClipboard || (!clipboardChanged && write(result.text))
            last = delivered ? result.recognition : nil
            uncopied = delivered ? nil : result
            return delivered
        }
    }

    private func finishText(
        _ result: ReadingResult, snapshot: CapturedSnapshot, delivery: TextDelivery, showsCard: Bool, announcement: String? = nil
    ) {
        let delivered = finishReading(result, snapshot: snapshot, copiesToClipboard: delivery.copiesToClipboard,
                                      showsCard: showsCard, clipboardChanged: delivery.clipboardChanged, announcement: announcement)
        delivery.done?(delivered ? result.text : nil)
    }

    @discardableResult
    func finishReading(
        _ result: ReadingResult, snapshot: CapturedSnapshot, copiesToClipboard: Bool, showsCard: Bool,
        clipboardChanged: Bool = false, announcement: String? = nil
    ) -> Bool {
        guard publish(result, copiesToClipboard: copiesToClipboard, clipboardChanged: clipboardChanged,
                      showsCard: showsCard, openInPanel: openInPanel(for: snapshot)) else {
            highlight.hide()
            return false
        }
        highlight.finish(copied: result.text, announces: copiesToClipboard && !showsCard, formula: result.formula, announcement: announcement)
        return true
    }

    /// A card action may run during the next reading. Only the initial delivery should retire a highlight.
    @discardableResult
    private func publish(
        _ result: ReadingResult, copiesToClipboard: Bool, clipboardChanged: Bool = false,
        showsCard: Bool = true, openInPanel: (() -> Void)?
    ) -> Bool {
        let delivered = readingState.publish(result, copiesToClipboard: copiesToClipboard, clipboardChanged: clipboardChanged) {
            NSPasteboard.general.writeRecognizedText($0)
        }
        guard delivered else {
            let reason = clipboardChanged
                ? String(localized: "You copied something else while it was read.")
                : String(localized: "Couldn’t copy. Try again.")
            presentCard(.notCopied(text: result.text), near: result.selection, note: reason, openInPanel: openInPanel)
            Log.capture.notice("Text left off the clipboard (changed: \(clipboardChanged, privacy: .public))")
            return false
        }
        if showsCard {
            presentCard(result.copiedCard, near: result.selection, note: result.note, openInPanel: openInPanel)
        } else {
            clearResultCard()
        }
        return true
    }

    func copyUncopied() {
        guard let uncopied = readingState.uncopied else { return }
        publish(uncopied, copiesToClipboard: true, openInPanel: hud.onOpenInPanel)
    }

    func toggleJoin() {
        guard var recognition = readingState.last else { return }
        recognition.joined.toggle()
        let result = ReadingResult(text: recognition.text, selection: recognition.selection, note: recognition.note, recognition: recognition)
        publish(result, copiesToClipboard: recognition.copiesToClipboard, openInPanel: hud.onOpenInPanel)
    }

    // MARK: OCR panel

    /// Opens the OCR panel on `image`, read in full: text, tables, links, and codes. `scale` is the
    /// image's pixels per point; `source` names it under the title.
    ///
    /// With a model pack installed, a picture whose text holds Chinese or Japanese is read again with it in the text
    /// reader asynchronously (`TextRecognitionWindowController.secondReadingRefiner`) once Vision's reading shows.
    ///
    /// With the formula pack installed, the formulas in the picture are found and read in the text reader beside
    /// Vision's reading, and come into the text as LaTeX once read.
    ///
    /// A picture of the screen (`place`) takes the characters of the apps there for the lines they show alike, while
    /// Settings says so (L0, Docs/ocr.md › Text from apps); they are asked as soon as Vision has read, and their
    /// characters go over the second reading's.
    @discardableResult
    func openPanel(
        image: CGImage, scale: CGFloat, source: String, translating: Bool = false, place: AppTextPlace? = nil,
        cachedLines: [OCRLine]? = nil, secondReadingDone: Bool = false, newWindow: Bool = false, allowsCloud: Bool = true
    ) -> TextRecognitionWindowController? {
        openPanel(.init(image: image, scale: scale, source: source, place: place, allowsCloud: allowsCloud,
                        cachedLines: cachedLines, secondReadingDone: secondReadingDone),
                  translating: translating, newWindow: newWindow)
    }

    @discardableResult
    func openPanel(
        _ snapshot: CapturedSnapshot, translating: Bool = false, newWindow: Bool = false,
        in target: TextRecognitionWindowController? = nil
    ) -> TextRecognitionWindowController? {
        cancelTranslatorRelease()
        let controller: TextRecognitionWindowController
        if let target {
            controller = target
        } else if newWindow, panel != nil {
            let extra = makePanel(isExtra: true)
            if let previousFrame = (extraPanels.last ?? panel)?.window?.frame, let window = extra.window {
                let cascaded = window.cascadeTopLeft(from: NSPoint(x: previousFrame.minX, y: previousFrame.maxY))
                window.setFrameTopLeftPoint(cascaded)
            }
            extraPanels.append(extra)
            controller = extra
        } else {
            controller = panel ?? makePanel(isExtra: false)
            panel = controller
        }
        let refiner = makeSecondReadingRefiner(
            place: snapshot.place,
            skip: snapshot.recognizedElements != nil || snapshot.secondReadingDone
        )
        let analyze: @Sendable (CGImage) async throws -> TextAnalysis
        if let cached = snapshot.cachedAnalysis {
            analyze = { _ in cached }
        } else {
            analyze = analyzer(for: snapshot.place, cachedLines: snapshot.recognizedElements?.translationLines ?? snapshot.cachedLines)
        }
        let accepted = controller.show(
            image: snapshot.image, scale: snapshot.scale, source: snapshot.source, translating: translating,
            elements: panelElements(readsTables: !isTerminal(snapshot.place)), secondReadingRefiner: refiner,
            seededCloudReading: snapshot.cachedCloud, seededCloudModel: snapshot.cachedCloudModel, allowsCloud: snapshot.allowsCloud,
            recognizedElements: snapshot.recognizedElements, analyze: analyze
        )
        return accepted ? controller : nil
    }

    private func makeSecondReadingRefiner(
        place: AppTextPlace?, skip: Bool
    ) -> (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])? {
        guard !skip, let reader = readers?(), let second = reader.second else { return nil }
        let placeForL2 = settings.readsAppText ? place : nil
        let layout = displays.layout
        return { @Sendable image, visionLines in
            guard SecondReading.wanted(visionLines) else { return visionLines }
            let started = ContinuousClock.now
            guard let l2Lines = await Self.secondReading(of: image, beside: visionLines, with: second, helper: reader.helper, onInvalidPack: reader.onInvalidPack) else {
                return visionLines
            }
            var merged = SecondReading.merged(visionLines, with: l2Lines)
            if let asking = Self.appText(for: merged, in: placeForL2, layout: layout, within: .milliseconds(500)) {
                let reading = await asking.value
                let appMerge = AppTextMerge.merged(merged, with: reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) })
                merged = appMerge.lines
            }
            Log.capture.notice("Second reading (async): \(l2Lines.count, privacy: .public) lines merged in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            return merged
        }
    }

    /// How the panel reads a picture: Vision (or cached OCR lines from Capture Text) and, for a picture of the
    /// screen (`place`), the apps' characters while Settings says so. L2 runs asynchronously via
    /// `TextRecognitionWindowController.secondReadingRefiner` so Vision shows immediately without a 3 s block.
    func analyzer(for place: AppTextPlace?, cachedLines: [OCRLine]? = nil) -> @Sendable (CGImage) async throws -> TextAnalysis {
        let pipeline = pipeline
        let place = settings.readsAppText ? place : nil
        let layout = displays.layout
        return { image in
            if let cachedLines, !cachedLines.isEmpty {
                return try await pipeline.analysis(reusing: cachedLines, in: image)
            }
            let analysis = try await pipeline.analyze(image)
            // Longer than Capture Text: the window shows Vision's reading meanwhile.
            let asking = Self.appText(for: analysis.result.lines, in: place, layout: layout, within: .milliseconds(500))
            var shown = analysis
            if let asking {
                let reading = await asking.value
                let (merged, merge) = shown.withAppText(
                    reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) }, assembly: pipeline.options.assembly
                )
                Self.log(reading, merge, of: shown.result.lines.count, in: "The Recognized Text window")
                shown = merged
            }
            return shown
        }
    }

    /// How the panel gets the formulas, tables, and charts into its text; nil while neither the formula pack nor the VLM
    /// pack is installed. Asked as each panel opens.
    func panelElements(readsTables: Bool = true) -> TextRecognitionWindowController.Elements? {
        guard let found = readers?() else { return nil }
        let vlm = readsTables ? found.vlm : nil
        guard found.formula != nil || vlm != nil else { return nil }
        let pipeline = pipeline
        return .init(
            read: { image, progress in
                await Self.elements(
                    in: image, formulas: found.formula, vlm: vlm, seconds: vlm != nil ? Self.panelTableWait : nil,
                    helper: found.helper, found: progress, onInvalidPack: found.onInvalidPack
                )
            },
            merge: { lines, formulas, image in await pipeline.lines(lines, with: formulas, in: image) }
        )
    }

    func makePanel(isExtra: Bool = false) -> TextRecognitionWindowController {
        let controller = TextRecognitionWindowController(settings: settings, translator: translator, cloud: cloud?())
        controller.onTextRecognized = { [weak self] in self?.onTextRecognized?() }
        controller.onOpenImage = { [weak self, weak controller] image, scale, source in
            guard let self, let controller else { return }
            self.openPanel(.init(image: image, scale: scale, source: source, place: nil, allowsCloud: true), in: controller)
        }
        controller.freshAnalyzer = { [weak self] in
            self?.analyzer(for: nil, cachedLines: nil) ?? { image in
                try await VisionPipeline().analyze(image)
            }
        }
        controller.freshSecondReadingRefiner = { [weak self] in
            self?.makeSecondReadingRefiner(place: nil, skip: false)
        }
        controller.freshElements = { [weak self] in self?.panelElements() }
        let packAvailability = watchHandwritingReader(for: controller)
        controller.formulaDelimiter = { [weak self] in
            self?.settings.formulaDelimiter ?? .raw
        }
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            packAvailability.cancel()
            guard let self else { return }
            if isExtra {
                self.extraPanels.removeAll { $0 === controller }
            } else if self.panel === controller {
                self.panel = nil
            }
            if self.panel == nil && self.extraPanels.isEmpty {
                // Keep translation sessions warm briefly so consecutive panels or Translate Area calls skip reloading
                // the on-device model (~0.8 s), then release them once idle.
                self.scheduleTranslatorRelease()
            }
        }
        return controller
    }

    private func watchHandwritingReader(for controller: TextRecognitionWindowController) -> Task<Void, Never> {
        Task { [weak self, weak controller] in
            for await available in observeValues({ [weak self] in self?.installedHandwritingReader != nil }) {
                guard !Task.isCancelled, let controller else { return }
                if available {
                    controller.localHandwritingReader = { [weak self] image in
                        guard let reader = await self?.installedHandwritingReader else { throw TextReaderTool.Failure.packUnavailable }
                        return try await Self.handwriting(in: image, reader: reader)
                    }
                } else {
                    controller.localHandwritingReader = nil
                }
            }
        }
    }

    private var installedHandwritingReader: TextReaderPacks.Installed? {
        guard let reader = readers?(), reader.vlm != nil else { return nil }
        return reader
    }

    /// Opens an image file. `fallbackScale` applies when the file does not record its resolution.
    func openPanel(forFileAt url: URL, fallbackScale: CGFloat = 1, source: String? = nil, translating: Bool = false) async {
        guard let loaded = await Self.load(.file(url), fallbackScale: fallbackScale) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to recognize its text")
            showFailure(.unreadableFile, source: source ?? url.lastPathComponent)
            return
        }
        openPanel(image: loaded.image, scale: loaded.scale, source: source ?? url.lastPathComponent, translating: translating)
    }

    func showFailure(_ failure: TextRecognitionWindowController.OpenFailure, source: String) {
        let controller = panel ?? makePanel()
        panel = controller
        controller.show(failure, source: source)
    }

    /// Opens the image on a pasteboard: an image file, or image data named `source`. Returns whether
    /// there was one; a drop without one is refused, as the drop target already checked.
    @discardableResult
    func openPanel(from pasteboard: NSPasteboard, source: String) -> Bool {
        guard let content = PasteboardImage.read(pasteboard) else { return false }
        Task {
            let name = if case .file(let url) = content { url.lastPathComponent } else { source }
            let fallbackScale = displays.layout.sharpestPixelsPerPoint ?? 1
            guard let loaded = await Self.load(content, fallbackScale: fallbackScale) else {
                Log.capture.error("Could not read the image on the pasteboard to recognize its text")
                showFailure(.unreadableFile, source: name)
                return
            }
            openPanel(image: loaded.image, scale: loaded.scale, source: name)
        }
        return true
    }

    /// The clipboard's image. Read only now that it was asked for; the menu looks at its types alone.
    func openClipboardImage() {
        let source = String(localized: "Clipboard")
        if !openPanel(from: .general, source: source) {
            showFailure(.noImageOnClipboard, source: source)
        }
    }

    /// Asks for an image file to open.
    func openImageFile() {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.image]
        chooser.message = String(localized: "Choose an image to recognize its text.")
        chooser.prompt = String(localized: "Recognize Text")
        NSApp.activate()
        chooser.begin { [weak self] response in
            guard response == .OK, let url = chooser.url else { return }
            Task { await self?.openPanel(forFileAt: url) }
        }
        chooser.orderFrontRegardless()
    }

    /// Decodes off the main thread: a large photo takes a while.
    @concurrent nonisolated static func load(_ content: PasteboardImage.Content, fallbackScale: CGFloat) async -> ImageLoader.Loaded? {
        switch content {
        case .file(let url): ImageLoader.load(contentsOf: url, fallbackScale: fallbackScale)
        case .data(let data): ImageLoader.load(data: data, fallbackScale: fallbackScale)
        }
    }
}
