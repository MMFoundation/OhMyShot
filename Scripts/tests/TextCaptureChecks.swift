import AppKit
import CoreGraphics
import OMSCapture
import Foundation
import OMSCore
import OMSOCR
import OMSUI
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --text. Uses synthetic readings and an in-memory writer.
@main @MainActor
enum TextCaptureChecks {
    typealias Reading = TextCaptureCoordinator.ReadingResult
    typealias Refresh = LiveTranslationCoordinator.Refresh

    static func main() async throws {
        checkDelivery()
        checkFormulaPack()
        try await checkLiveSettings()
        try await checkLiveSession()
        print("Text delivery, formula availability, live translation settings and session checks passed.")
    }

    static func checkDelivery() {
        func reading(_ lines: [String], joined: Bool) -> Reading {
            let lines = lines.enumerated().map { index, text in
                OCRLine(text: text, box: CGRect(x: 0, y: index * 28, width: text.count * 10, height: 20),
                        confidence: 1, wrapsToNextLine: index == 0)
            }
            let result = TextCaptureCoordinator.Recognition(
                lines: lines, selection: .zero, joined: joined, copiesToClipboard: true, note: "Fixture"
            )
            return Reading(text: result.text, selection: result.selection, note: result.note, recognition: result)
        }
        let prose = ["This paragraph", "continues here."]
        let kept = reading(prose, joined: false), joined = reading(prose, joined: true)
        let single = reading(["Alone"], joined: false)
        let code = reading(["func run() {", "return nil", "}"], joined: true)
        precondition(kept.copiedCard == .copied(text: prose.joined(separator: "\n"), joined: false, canJoin: true))
        precondition(joined.copiedCard == .copied(text: prose.joined(separator: " "), joined: true, canJoin: true))
        precondition(single.copiedCard == .copied(text: "Alone", joined: false, canJoin: false))
        precondition(code.copiedCard == .copied(text: code.text, joined: true, canJoin: false))

        let cloud = Reading(text: "Cloud result", selection: .zero, note: "Reader")
        let barcode = Reading(text: "123456", selection: .zero, note: "Barcode")
        let latex = FormulaDelimiter.inlineDollar.wrap("x^2")
        let formula = Reading(text: latex, selection: .zero, note: nil, formula: true)
        precondition(formula.copiedCard == .copiedFormula(latex: "$x^2$"))
        var state = TextCaptureCoordinator.ReadingState()
        var writes = [String]()
        func reject(_ text: String) -> Bool { writes.append(text); return false }
        func accept(_ text: String) -> Bool { writes.append(text); return true }
        for result in [kept, joined, cloud, barcode, formula] {
            writes.removeAll()
            precondition(state.publish(result, copiesToClipboard: false, clipboardChanged: false, write: reject))
            precondition(writes.isEmpty && state.uncopied == nil)
            precondition(!state.publish(result, copiesToClipboard: true, clipboardChanged: true, write: accept))
            precondition(writes.isEmpty && state.uncopied?.text == result.text)
            for _ in 0..<2 {
                let pending = state.uncopied!
                precondition(!state.publish(pending, copiesToClipboard: true, clipboardChanged: false, write: reject))
                precondition(state.last == nil && state.uncopied?.copiedCard == result.copiedCard)
                precondition(state.uncopied?.note == result.note)
            }
            let pending = state.uncopied!
            precondition(state.publish(pending, copiesToClipboard: true, clipboardChanged: false, write: accept))
            precondition(state.uncopied == nil && state.last?.joined == result.recognition?.joined)
            precondition(writes == [result.text, result.text, result.text])
        }
    }

    static func checkFormulaPack() {
        let disabled = FormulaPackIssue.unavailable(enabled: false, needsRepair: false)
        let repair = FormulaPackIssue.unavailable(enabled: true, needsRepair: true)
        let missing = FormulaPackIssue.unavailable(enabled: true, needsRepair: false)
        precondition(disabled == .disabled && repair == .repair && missing == .missing)
        for issue in [disabled, repair, missing] {
            precondition(ShortcutFailure.needsFormulaPack(issue).localizedStringResource.key == issue.message.key)
        }
        precondition(Set([disabled.message.key, repair.message.key, missing.message.key]).count == 3)
    }

    /// Every input boundary is local. A held provider callback can finish *after* Pause or Stop.
    private static func checkLiveSession() async throws {
        typealias Live = LiveTranslationCoordinator
        let suite = "TextCaptureChecks-live-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.translationTarget = "ja"
        let displays = DisplayTopology()
        let capture = ScreenCapturer(content: ShareableContentCache())
        let overlay = OverlayController(topology: displays, capturer: capture)
        let translator = Translator()
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let coordinator = Live(settings: settings, displays: displays, capturer: capture, overlay: overlay,
                               translator: translator, pasteboard: clipboard)
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let display = DisplayInfo(id: 42, name: "Fixture", frame: bounds, pixelSize: bounds.size, backingScale: 1, maximumPotentialEDR: 1)
        let target = WindowTarget(id: 101, frame: bounds, ownerName: "Sample", title: nil)
        let image = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let english = Locale.Language(identifier: "en")
        enum Response { case held, missing, translated, empty, recognitionError, captureError, translationError }
        enum Failure: Error { case synthetic }
        var mode = Response.held
        var pickerPreviews = 0, previews = 0, fullFrames = 0, reads = 0, requests = 0, renders = 0
        var remoteRequests = 0
        var pick: ((OverlayController.Outcome) -> Void)?
        var finishDownload: ((Bool) -> Void)?
        var held: CheckedContinuation<Void, Never>?
        var lastScope: Live.Scope?
        coordinator.fixtures = .init(
            pick: { _, reply in pickerPreviews += 1; pick = reply },
            capture: { scope, maximum in
                lastScope = scope
                if maximum != nil { previews += 1 } else { fullFrames += 1 }
                if mode == .captureError { throw Failure.synthetic }
                return CapturedFrame(image: image, hdrImage: nil, displayID: display.id, frame: scope.fallbackFrame)
            },
            read: { _ in
                reads += 1
                if mode == .recognitionError { throw Failure.synthetic }
                if mode == .empty { return [] }
                return [OCRLine(text: "A test sentence for the selected window.", box: bounds, confidence: 1)]
            },
            translate: { units, language, provider in
                requests += 1
                if provider != nil { remoteRequests += 1 }
                let response = mode
                if response == .held { await withCheckedContinuation { held = $0 } }
                if response == .translationError { throw Failure.synthetic }
                var answer = try await translator.translate(units, to: language, from: english) { _, _, _ in [0: "Bonjour"] }
                if response == .missing {
                    answer.translations.removeAll()
                    answer.needsDownload = [english]
                }
                return answer
            },
            download: { _, finished in finishDownload = finished },
            render: { renders += 1; return false }
        )
        defer { coordinator.stop() }
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            precondition(condition(), "Live Translate timed out at line \(line)")
        }

        coordinator.start(scope: .display(display))
        try await wait { held != nil }
        coordinator.togglePause()
        let paused = (previews, fullFrames, reads, requests)
        held?.resume()
        held = nil
        coordinator.refreshNow()
        settings.liveTranslationPlacement = .beside
        settings.liveTranslationAppearsInRecordings.toggle()
        settings.translationTarget = "fr"
        settings.ocrLanguages = ["en-US"]
        settings.translationModel = CloudModel.Choice(id: UUID(), origin: "https://example.invalid")
        coordinator.start(scope: .display(display))
        coordinator.selectScope(.area)
        let oldPick = pick!
        oldPick(.region(bounds.insetBy(dx: 16, dy: 16), display: display, modifiers: [], frozen: nil))
        coordinator.selectScope(.window)
        oldPick(.cancelled)
        precondition(!coordinator.canShowControls)
        pick?(.window(target, modifiers: []))
        coordinator.selectScope(.area)
        pick?(.cancelled)
        try await Task.sleep(for: .milliseconds(260))
        precondition(coordinator.isPaused && coordinator.status == .paused && pickerPreviews == 3)
        precondition((previews, fullFrames, reads, requests) == paused && renders == 0)
        precondition(coordinator.overlayWindowIDForRecording == nil)

        mode = .missing
        coordinator.togglePause()
        let pair = TranslationLanguagePair(source: english, target: Locale.Language(identifier: "fr"))
        try await wait { coordinator.status == .needsDownload(pair) }
        precondition(lastScope == .window(target) && reads == paused.2 + 1 && requests == paused.3 + 1)
        precondition(finishDownload == nil)
        coordinator.download(pair)
        finishDownload!(false)
        precondition(coordinator.status == .needsDownload(pair) && requests == paused.3 + 1)
        coordinator.download(pair)
        let late = finishDownload!
        coordinator.togglePause()
        late(true)
        precondition(coordinator.isPaused && coordinator.status == .paused)
        coordinator.togglePause()
        try await wait { coordinator.status == .needsDownload(pair) }
        // A service can become available after the original on-device reading. Finishing a
        // system download must not submit that reading to the newly available service.
        let service = CloudModel(kind: .openAICompatible, name: "Fixture", address: "https://example.invalid", model: "Test")
        coordinator.cloudTranslation = { (service, { _, _, _ in throw Failure.synthetic }) }
        coordinator.download(pair)
        mode = .translated
        let completed = finishDownload!
        completed(true)
        completed(true)
        try await wait { coordinator.status == .failure(.rendering) }
        let calls = requests
        precondition(calls == paused.3 + 3 && renders == 1 && remoteRequests == 0)
        settings.liveTranslationPlacement = .replace
        try await wait { renders == 2 }
        precondition(requests == calls)
        let copy = coordinator.controlEntries().first { $0.systemImage == "doc.on.doc" }
        precondition(copy?.isEnabled?() == true)
        copy?.perform()
        precondition(clipboard.string(forType: .string) == "Bonjour")

        for (response, status) in [(Response.empty, LiveTranslationToolbar.Status.noText),
                                   (.captureError, .failure(.capture)), (.recognitionError, .failure(.recognition)),
                                   (.translationError, .failure(.translation))] {
            mode = response
            if response == .translationError { settings.translationTarget = "de" }
            coordinator.refreshNow()
            try await wait { coordinator.status == status }
        }
        precondition(remoteRequests == 1)
        let replacement = DisplayInfo(
            id: display.id, name: display.name, frame: display.frame, pixelSize: display.pixelSize,
            backingScale: display.backingScale, maximumPotentialEDR: 1,
            identity: DisplayIdentity(uuid: UUID(), vendor: 1, model: 2, serial: 3, isBuiltIn: false)
        )
        let changed = DisplayLayout(displays: [replacement])
        coordinator.displaysChanged(to: changed)
        precondition(coordinator.isActive, "A window watch follows the window across displays")
        mode = .held
        coordinator.start(scope: .area(bounds.insetBy(dx: 16, dy: 16), display))
        try await wait { held != nil }
        coordinator.displaysChanged(to: DisplayLayout(displays: [display]))
        precondition(coordinator.isActive)
        let beforeChange = (previews, fullFrames, reads, requests, renders)
        coordinator.displaysChanged(to: changed)
        precondition(!coordinator.isActive && coordinator.controlEntries().isEmpty)
        held?.resume()
        held = nil
        try await Task.sleep(for: .milliseconds(160))
        precondition((previews, fullFrames, reads, requests, renders) == beforeChange)

        // A delayed picker callback cannot restart the removed source, including during Pause.
        coordinator.start(scope: .display(display))
        coordinator.togglePause()
        coordinator.selectScope(.window)
        coordinator.displaysChanged(to: changed)
        pick?(.cancelled)
        precondition(!coordinator.isActive && coordinator.controlEntries().isEmpty)
    }

    static func checkLiveSettings() async throws {
        let suite = "TextCaptureChecks-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.translationTarget = "en"
        settings.liveTranslationPlacement = .replace
        settings.liveTranslationAppearsInRecordings = true
        var watching = true
        var events = [(Refresh, Bool)]()
        let observer = LiveTranslationCoordinator.observeSettings(settings, watching: { watching }) { refresh, visibility in
            events.append((refresh, visibility))
        }
        defer { observer.cancel() }
        func expect(_ refresh: Refresh, visibility: Bool = false, after change: () -> Void) async throws {
            change()
            let deadline = ContinuousClock.now + .seconds(2)
            while events.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
            precondition(events.count == 1 && events[0] == (refresh, visibility))
            events.removeAll()
        }
        // A settings change can happen before the observer's first turn.
        try await expect(.read) { settings.translationTarget = "ja" }
        try await expect(.render) { settings.liveTranslationPlacement = .beside }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = false }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = true }
        try await expect(.read) {
            settings.translationTarget = "en"
            settings.liveTranslationPlacement = .replace
        }
        watching = false
        try await expect(.toolbar) { settings.translationTarget = "de" }
        try await expect(.toolbar) { settings.liveTranslationPlacement = .beside }
        try await expect(.toolbar, visibility: true) { settings.liveTranslationAppearsInRecordings = false }
        observer.cancel()
        await observer.value
        precondition(events.isEmpty)
    }
}
