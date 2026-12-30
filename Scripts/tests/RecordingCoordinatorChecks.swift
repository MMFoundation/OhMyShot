import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
@testable import OMSUI
import OMSCapture
import OMSCore
import OMSStudio
import OMSStudioUI
@testable import OMSRecording
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --recording. No microphone, key tap or public pasteboard.
/// OMS_TEST_OWN_WINDOW optionally samples two colors in a pair of generated test windows.
@main @MainActor
enum RecordingCoordinatorChecks {
    private static let frame = CGRect(x: 0, y: 0, width: 320, height: 180)
    private static let display = DisplayInfo(
        id: 1, name: "Fixture", frame: frame, pixelSize: frame.size, backingScale: 1, maximumPotentialEDR: 1
    )

    static func main() async throws {
        _ = NSApplication.shared
        let suite = "RecordingCoordinatorChecks-\(UUID())"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: suite)!
        let board = NSPasteboard(name: .init(suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
        }
        let settings = SettingsStore(defaults: defaults)
        settings.historyRetention = .never
        settings.copyAfterRecording = true
        settings.saveAfterRecording = false
        settings.showRecordingQuickAccess = false
        settings.uploadAfterRecording = false
        settings.recordingFollowMouse = true
        settings.exportDirectory = root.appending(path: "Exports")
        let history = HistoryStore(directory: root.appending(path: "History"))
        let drafts = RecordingDrafts(directory: root.appending(path: "Drafts"))
        let files = ScreenshotFiles(settings: settings, history: history)
        files.pasteboard = board
        let displays = DisplayTopology()
        let capturer = ScreenCapturer(content: ShareableContentCache())
        let captures = CaptureCoordinator(
            settings: settings, displays: displays, capturer: capturer,
            overlay: OverlayController(topology: displays, capturer: capturer), history: history, files: files
        )
        // The overlay is already gone while Save encodes the picture. A save started by the
        // name prompt during Quit must also be included, even if the original completes first.
        for success in [true, false] {
            var finished = false
            captures.startInPlaceDelivery {
                await Task.yield()
                captures.startInPlaceDelivery {
                    await Task.yield()
                    finished = true
                    return success
                }
                return true
            }
            precondition(captures.hasInPlaceWork)
            let mayQuit = await captures.finishInPlaceBeforeQuitting()
            precondition(finished && mayQuit == success && !captures.hasInPlaceWork)
        }
        var questions: [CheckedContinuation<Bool, Never>] = []
        func makeRecorder() -> RecordingCoordinator {
            RecordingCoordinator(
                settings: settings, displays: displays, capturer: capturer,
                overlay: OverlayController(topology: displays, capturer: capturer), history: history,
                permissions: PermissionCenter(defaults: defaults), files: files, drafts: drafts,
                requestMicrophone: { await withCheckedContinuation { questions.append($0) } }
            )
        }
        let recorder = makeRecorder()

        // Replies for cancelled A must never replace B's pending choice, even if both ask for the microphone.
        guard case .sufficient = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesToStart) else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        settings.recordingCountdown = 5
        for allowed in [false, true] {
            for name in ["A", "B"] {
                recorder.record(.display, on: display, choices: .init(output: .audio, microphone: true), appName: name)
                let count = name == "A" ? 1 : 2
                let deadline = ContinuousClock.now + .seconds(3)
                while questions.count < count {
                    precondition(ContinuousClock.now < deadline)
                    await Task.yield()
                }
                if name == "A" { recorder.cancelCountdown() }
            }
            questions.removeFirst().resume(returning: allowed)
            for _ in 0..<10 { await Task.yield() }
            guard case .countingDown(let next, _) = recorder.phase else { preconditionFailure("A cancelled B") }
            precondition(next.appName == "B" && next.choices.microphone)
            recorder.cancelCountdown()
            questions.removeFirst().resume(returning: false)
        }
        print("Stale microphone replies cannot start or cancel a replacement countdown.")

        checkDemoOwnership(recorder)
        checkStopDuringStartup(recorder)
        checkRestartPermissions()
        try await checkMicrophoneSelection(
            settings: settings, defaults: defaults, displays: displays, capturer: capturer, history: history, files: files, drafts: drafts
        )
        try await checkFailedEffectDelivery(make: makeRecorder, board: board)

        var held = Set<UUID>(), kept = 0, blockProject = false
        let retention = CaptureRetention(
            settings: settings, history: history, cards: { _ in held }, editors: { [] }, recordingWindows: { [] },
            uploads: { [] }, historyChanged: { _ in }
        )
        recorder.acquireDeliveryLease = { id in
            if blockProject {
                let project = history.studioURL(for: history.item(id: id)!).appending(path: StudioFiles.project)
                try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
                try! Data([1]).write(to: project.appending(path: "not-a-project"))
            }
            return retention.acquireDeliveryLease(id)
        }
        recorder.onRecordingSaveRecovery = { held.insert($0.id) }
        recorder.onKept = { _ in kept += 1 }
        var uploads: [UUID] = []
        recorder.uploadKept = { entry, _, valid in precondition(valid()); uploads.append(entry.id) }
        files.recordingCopied = { _ in preconditionFailure("Recovery copied a file") }
        let before = board.changeCount
        let telemetry = syntheticTelemetry()
        let cases: [(RecordingOutput, String, Bool?)] = [
            (.video, "mp4", nil), (.gif, "gif", nil), (.audio, "m4a", nil),
            (.video, "mp4", false), (.video, "mp4", true)
        ]
        for (output, ext, cursor) in cases {
            settings.uploadAfterRecording = cursor != nil
            let initial = kept
            var draft = try drafts.create(.init(startedAt: .now, appName: nil, output: output))
            if output == .audio {
                try makeSilentAudio(at: draft.movieURL)
                try FileManager.default.removeItem(at: draft.movieURL.deletingPathExtension().appendingPathExtension("json"))
                draft = drafts.leftovers().first!
            } else {
                try await makeMovie(at: draft.movieURL)
            }
            if let cursor {
                let checkpoint = StudioDraftTelemetry(
                    telemetry: telemetry, isRetimed: true, showsClicks: !cursor, showsKeystrokes: false, showsCursor: cursor
                )
                try await StudioDraftCheckpointer().saveFinal(checkpoint, to: draft.telemetryURL)
            }
            if cursor == false {
                blockProject = true
                let failed = await recorder.recoverLeftover(draft, on: display.id)
                blockProject = false
                precondition(failed == .failed && kept == initial && held.isEmpty && history.items().isEmpty)
                draft = drafts.leftovers().first!
                let readable = await RecordingDrafts.hasReadableVideo(at: draft.movieURL)
                precondition(readable && draft.info?.keptHistoryID == nil)
            }
            let result = await recorder.recoverLeftover(draft, on: display.id)
            precondition(result == .plain && kept == initial + 1 && held.count == 1 && board.changeCount == before && uploads.isEmpty)
            let id = held.first!, entry = history.item(id: id)!
            precondition(history.fileURL(for: entry).pathExtension == ext)
            precondition(drafts.leftovers().map(\.id) == [draft.id])
            if let cursor {
                let folder = history.studioURL(for: entry)
                let project = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
                let saved = try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: folder.appending(path: StudioFiles.telemetry)))
                precondition(project.showsCursor == cursor && project.cursor.showsClicks != cursor && !project.showsKeys)
                precondition(saved.keys.isEmpty && !saved.samples.isEmpty)
            }
            recorder.recoveryFinished(id)
            held.remove(id)
            retention.releaseIfUnheld(id)
            precondition(history.items().isEmpty && drafts.leftovers().isEmpty)
        }
        let retry = try drafts.create(.init(startedAt: .now, appName: nil))
        try await makeMovie(at: retry.movieURL)
        // Quit with an unresolved recovery card, then recover its raw movie on the next launch.
        // Each attempt gets a new History ID. Neither should start an upload or copy its link.
        settings.uploadAfterRecording = true
        settings.copyLinkAfterUpload = true
        var attempts = Set<UUID>()
        for _ in 0..<2 {
            let launch = makeRecorder()
            launch.acquireDeliveryLease = recorder.acquireDeliveryLease
            launch.onRecordingSaveRecovery = recorder.onRecordingSaveRecovery
            launch.uploadKept = recorder.uploadKept
            let remaining = drafts.leftovers()
            precondition(remaining.map(\.id) == [retry.id])
            let outcome = await launch.recoverLeftover(remaining[0], on: display.id)
            precondition(outcome == .plain && held.count == 1 && uploads.isEmpty && board.changeCount == before)
            let id = held.removeFirst()
            precondition(attempts.insert(id).inserted && history.item(id: id) != nil)
            retention.releaseIfUnheld(id)
        }
        recorder.onRecordingSaveRecovery = nil
        let failed = await recorder.recoverLeftover(retry, on: display.id)
        precondition(failed == .failed && drafts.leftovers().map(\.id) == [retry.id] && history.items().isEmpty)
        settings.historyRetention = .oneWeek
        let retained = await recorder.recoverLeftover(retry, on: display.id)
        precondition(retained == .plain && drafts.leftovers().isEmpty && history.items().count == 1)
        precondition(board.changeCount == before && held.isEmpty && uploads.isEmpty)
        // A recovered plain MP4 has no project folder. It still needs explicit
        // sharing, even when a fresh coordinator makes a GIF after relaunch.
        settings.copyAfterRecording = false
        let entry = history.items().first!
        let ordinaryDestination = testDestination()
        recorder.originalUploadDestination = { ordinaryDestination }
        let reopened = makeRecorder()
        reopened.originalUploadDestination = recorder.originalUploadDestination
        reopened.uploadKept = recorder.uploadKept
        precondition(!history.hasStudioProject(entry) && reopened.derivativeDelivery(of: entry) == .local)
        try await reopened.keepGIF(of: history.fileURL(for: entry), as: .init(), madeFrom: entry, uploadPermit: reopened.makeUploadPermit())
        precondition(uploads.isEmpty && board.changeCount == before && history.items().count == 2)
        for gif in history.items() where gif.media == .gif { history.delete(gif) }
        try await checkPlainMovieDelivery(recorder, reopened: reopened, board: board)
        settings.copyAfterRecording = true
        settings.uploadAfterRecording = false
        recorder.uploadKept = nil
        print("Repeated launch recovery kept the clipboard unchanged and started no uploads. Ordinary delivery uploaded once.")
        print("Copy-only recovery held MP4, GIF and M4A without copying. Failed Video project persistence left a readable, retryable draft.")
        files.recordingCopied = nil
        try await replayChecks(recorder, capturer: capturer, defaults: defaults, board: board, root: root)
        try await checkVoiceAndInterruptedDelivery(makeRecorder(), board: board)
        try await checkUploadOnlyDelivery(makeRecorder(), root: root, board: board)
        try await checkMovieContinuation(makeRecorder(), root: root, board: board)
        try await checkCaptions(makeRecorder(), board: board)
        if ProcessInfo.processInfo.environment["OMS_TEST_OWN_WINDOW"] == "1" { try await checkCaptionFilter() }
    }

    /// Compare a recording filter made before the panel appears with one that deliberately
    /// includes it. Only the center of the solid-color backdrop is read, entirely in memory.
    private static func checkCaptionFilter() async throws {
        guard CGPreflightScreenCaptureAccess(), let screen = DisplayTopology.currentLayout().primary else {
            throw CocoaError(.fileReadNoPermission)
        }
        let rect = CGRect(x: screen.frame.minX + 60, y: screen.frame.minY + 160, width: 360, height: 148)
        let background = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        background.isReleasedWhenClosed = false
        background.backgroundColor = .red
        background.level = .floating
        background.ignoresMouseEvents = true
        background.orderFrontRegardless()
        defer { background.close() }
        let capturer = ScreenCapturer(content: ShareableContentCache())
        capturer.includedWindowIDs = { WindowCatalog.standardWindowIDs() }
        let crop = CGRect(x: rect.minX + 35, y: rect.midY - 10, width: 20, height: 20)
        let original = try await capturer.recordingSource(for: .area(crop), on: screen)
        var style = RecordingCaptionSettings()
        style.background = .light
        style.backgroundOpacity = 1
        style.place(rect, in: rect)
        let captions = RecordingCaptionsPanel(style: style, region: rect)
        defer { captions.close() }
        captions.previewWindow.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        captions.previewWindow.ignoresMouseEvents = true
        captions.show("Fixture")
        try await Task.sleep(for: .milliseconds(200))
        let id = CGWindowID(captions.previewWindow.windowNumber)
        precondition(!WindowCatalog.standardWindowIDs().contains(id))
        let included = try await capturer.recordingSource(for: .area(crop), on: screen, including: [id])
        func read(_ source: ScreenCapturer.RecordingSource) async throws -> ScreenColor {
            let configuration = SCStreamConfiguration()
            configuration.showsCursor = false
            configuration.sourceRect = source.sourceRect!
            configuration.width = source.pixelWidth
            configuration.height = source.pixelHeight
            let image = try await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: configuration)
            let frame = CapturedFrame(image: image, hdrImage: nil, displayID: screen.id, frame: crop)
            guard let color = frame.color(atPixel: image.width / 2, image.height / 2) else { throw CocoaError(.fileReadUnknown) }
            return color
        }
        let clean = try await read(original)
        let shown = try await read(included)
        precondition(clean.red > 0.8 && clean.green < 0.2 && clean.blue < 0.2)
        precondition(shown.red > 0.8 && shown.green > 0.8 && shown.blue > 0.8)
        print("The caption panel was visible over the fixture and excluded by the live recording filter.")
    }

    private static func checkCaptions(_ recorder: RecordingCoordinator, board: NSPasteboard) async throws {
        var options = RecordingCaptionSettings()
        options.enabled = true
        options.includesInVideo = true
        options.offersSubtitles = true
        options.language = "en-US"
        options.background = .light
        options.backgroundOpacity = 1
        options.box = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.35)
        let split = RecordingCaptionSession(options: options, panel: nil) { _ in preconditionFailure("Unexpected warning") }
        await split.receive(.init(text: "Current", start: 2, end: 3, isFinal: false))
        await split.receive(.init(text: "Earlier", start: 0, end: 1, isFinal: true, updatesPreview: false))
        precondition(split.displayedText == "Current", "Finalizing a previous sentence must not replay it")
        await split.receive(.init(text: "Current.", start: 2, end: 3, isFinal: true))
        let finalized = await split.finish(duration: 3)
        precondition(finalized.cues.map(\.text) == ["Earlier", "Current."] && !finalized.incomplete)
        let session = RecordingCaptionSession(options: options, panel: nil) { _ in preconditionFailure("Unexpected warning") }
        await session.receive(.init(text: "Preliminary", start: 0.02, end: 0.1, isFinal: false))
        precondition(session.displayedText == "Preliminary")
        session.pause(true)
        precondition(session.displayedText.isEmpty)
        await session.receive(.init(text: "First line", start: 0.02, end: 0.18, isFinal: true))
        precondition(session.displayedText.isEmpty)
        session.pause(false)
        session.stopPreview()
        await session.receive(.init(text: "Last line", start: 0.28, end: 0.48, isFinal: true))
        precondition(session.displayedText.isEmpty)
        let transcript = await session.finish(duration: 0.5)
        precondition(transcript.cues.map(\.text) == ["First line", "Last line"])
        precondition(!transcript.incomplete && transcript.cues.first?.end == 0.28 && transcript.cues.last?.end == 0.5)
        let srt = RecordingCaption.subtitles(transcript.cues)
        precondition(srt.contains("00:00:00,020 --> 00:00:00,280") && !srt.contains("Preliminary"))
        let settings = recorder.settings, history = recorder.history
        settings.historyRetention = .oneWeek
        settings.saveAfterRecording = false
        settings.uploadAfterRecording = false
        settings.copyAfterRecording = false
        let original = board.changeCount
        let draft = try recorder.drafts.create(.init(startedAt: .now, appName: nil, output: .video))
        try await makeMovie(at: draft.movieURL)
        let plan = RecordingCoordinator.Plan(target: .display, display: display, choices: .init(), appName: nil, showsCursor: false)
        var kept: QuickAccessItem?
        recorder.onRecorded = { kept = $0 }
        let status = await recorder.keep(draft, plan: plan, displayID: display.id, writer: nil, transcript: transcript)
        guard status == .plain, let kept else { preconditionFailure("Missing captioned movie") }
        precondition(board.changeCount == original && history.item(id: kept.id) != nil)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: kept.fileURL))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(value: 5, timescale: 30)).image
        let crop = image.cropping(to: CGRect(x: 48, y: 138, width: 2, height: 2))!
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        precondition(context.data!.load(as: UInt8.self) > 220, "Missing caption background in delivered video")
        print("Live captions kept interim words private, finalized after Stop and reached the delivered MP4.")
        if #available(macOS 26, *), let path = ProcessInfo.processInfo.environment["OMS_CAPTION_SPEECH_FIXTURE"] {
            options.translation = "zh-Hans"
            try await checkOfflineSpeech(path: path, options: options)
        }
        if #available(macOS 26, *), let path = ProcessInfo.processInfo.environment["OMS_CAPTION_CHINESE_FIXTURE"] {
            options.language = "zh_CN"
            options.translation = "en"
            try await checkOfflineSpeech(path: path, options: options)
        }
    }

    private static func checkOfflineSpeech(path: String, options: RecordingCaptionSettings) async throws {
        var warnings: [String] = []
        let session = RecordingCaptionSession(options: options, panel: nil) { warnings.append($0) }
        let file = try AVAudioFile(forReading: URL(filePath: path))
        let (packets, input) = AsyncStream<CaptionAudio>.makeStream()
        let format = file.processingFormat
        session.start(audio: packets)
        let toEnglish = options.translation == "en"
        func translated(_ value: String) -> Bool {
            if toEnglish { return value.lowercased().contains("train") }
            return value.contains("火车") || value.contains("列车")
        }
        var sawLiveCaption = false, sawLiveTranslation = false
        while file.framePosition < file.length {
            let start = file.framePosition
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            input.yield(.init(time: Double(start) / format.sampleRate, rate: format.sampleRate, samples: samples))
            try await Task.sleep(for: .seconds(Double(samples.count) / format.sampleRate))
            if !session.displayedText.isEmpty { sawLiveCaption = true }
            if translated(session.displayedText) { sawLiveTranslation = true }
        }
        input.finish()
        precondition(sawLiveCaption, "Speech must appear before Stop")
        precondition(sawLiveTranslation, "Translation must appear while speaking")
        let transcript = await session.finish(duration: Double(file.length) / format.sampleRate)
        let result = transcript.cues.map(\.text).joined()
        print("Offline speech produced \(transcript.cues.count) caption(s), warnings \(warnings.count), incomplete \(transcript.incomplete).")
        precondition(session.displayedText.isEmpty, "Stop must clear the panel")
        precondition(!transcript.incomplete && translated(result), "Missing the train in the synthetic translation")
        if Double(file.length) / format.sampleRate > 6 {
            precondition(transcript.cues.count > 1, "The multi-sentence fixture should follow the speaker's pauses")
        }
        precondition(toEnglish ? (result.lowercased().contains("bicycle") || result.lowercased().contains("bike")) :
                         (result.contains("自行车") || result.contains("单车")), "Missing the bicycle in the synthetic translation")
    }

    private static func checkMovieContinuation(_ recorder: RecordingCoordinator, root: URL, board: NSPasteboard) async throws {
        let settings = recorder.settings, history = recorder.history
        settings.historyRetention = .oneWeek
        settings.saveAfterRecording = false
        settings.copyAfterRecording = true
        settings.uploadAfterRecording = true
        settings.showRecordingQuickAccess = true
        let url = root.appending(path: "first.mov")
        try await makeMovie(at: url)
        let original = try history.add(movingFileAt: url, name: "First", kind: .recording, pixelWidth: 320, pixelHeight: 180,
                                       appName: "Test", duration: 0.5, pixelsPerPoint: 1)
        let file = history.fileURL(for: original), stamp = RegularFileStamp(file)
        let item = QuickAccessItem(original, fileURL: file, thumbnail: RecordingCoordinator.blankThumbnail, displayID: display.id)
        var cards: [QuickAccessItem] = []
        recorder.onRecorded = { cards.append($0) }
        recorder.uploadKept = { _, _, _ in preconditionFailure("A continuation cannot authorize an upload of the first recording") }
        var leases = 0
        recorder.acquireDeliveryLease = { _ in
            leases += 1
            return { leases -= 1 }
        }
        func finish(_ changed: Bool, followMouse: Bool = false) async throws {
            let source = recorder.continuationSource(for: item)!
            precondition(leases == 1 && recorder.sourceIsCurrent(source))
            var choices = RecordingChoices(output: .studio, followMouse: followMouse)
            choices.continueMovie()
            precondition(choices.output == .video && choices.continuesMovie)
            var plan = RecordingCoordinator.Plan(target: .display, display: display, choices: choices, appName: "Tail", showsCursor: false)
            plan.continuation = source
            plan.beginTake()
            precondition(plan.delivery == .local && plan.continuation === source)
            let next = try recorder.drafts.create(.init(startedAt: .now, appName: "Tail", output: .video))
            try await makeMovie(at: next.movieURL)
            if changed {
                try Data("changed".utf8).write(to: file, options: .atomic)
                precondition(!recorder.sourceIsCurrent(source))
            }
            let clipboard = board.changeCount
            board.clearContents()
            precondition(board.setString("owned by another app", forType: .string))
            let before = cards.count
            let kept = await recorder.keep(next, plan: plan, displayID: display.id, writer: nil,
                                           telemetry: followMouse ? syntheticTelemetry() : nil, clipboard: clipboard)
            precondition(cards.count == before + 1)
            precondition(changed ? kept == .plain : abs(kept.subtitleOffset - 0.5) < 0.001)
            let cue = RecordingCaption(start: 0.125, end: 0.25, text: "Tail", box: .zero)
            let subtitles = RecordingCaption.subtitles([cue], offset: kept.subtitleOffset)
            precondition(subtitles.contains(changed ? "00:00:00,125 --> 00:00:00,250" : "00:00:00,625 --> 00:00:00,750"))
            let card = cards.last!
            precondition(card.id != item.id && card.fileURL != file && board.string(forType: .string) == "owned by another app")
            let length = try await AVURLAsset(url: card.fileURL).load(.duration).seconds
            precondition(abs(length - (changed ? 0.5 : 1)) < 0.06)
            precondition(!FileManager.default.fileExists(atPath: next.movieURL.path))
            precondition(recorder.derivativeDelivery(of: history.item(id: card.id)!) == .local)
        }
        try await finish(false)
        precondition(RegularFileStamp(file) == stamp && leases == 0)
        try await finish(false, followMouse: true)
        precondition(RegularFileStamp(file) == stamp && leases == 0)
        try await finish(true)
        precondition(leases == 0)
        print("Continue Recording timed subtitles for plain and Follow Mouse joins and kept a stale-source take separately.")
    }

    private static func checkPlainMovieDelivery(
        _ recorder: RecordingCoordinator, reopened: RecordingCoordinator, board: NSPasteboard
    ) async throws {
        let settings = recorder.settings, history = recorder.history
        let existing = Set(history.items().map(\.id))
        let prior = recorder.uploadKept, copied = recorder.files.recordingCopied
        defer {
            recorder.uploadKept = prior
            recorder.files.recordingCopied = copied
            settings.copyAfterRecording = false
            for item in history.items() where !existing.contains(item.id) { history.delete(item) }
        }
        var uploads: [UUID] = [], originalVersion = board.changeCount
        var valid: (@MainActor () -> Bool)?
        recorder.uploadKept = { item, version, check in
            precondition(check() && version == originalVersion)
            valid = check
            uploads.append(item.id)
        }
        reopened.uploadKept = recorder.uploadKept
        var plan = RecordingCoordinator.Plan(
            target: .display, display: display, choices: .init(output: .video),
            appName: "Fixture", showsCursor: false
        )
        func finish(interrupted: Bool) async throws -> HistoryItem {
            let before = Set(history.items().map(\.id))
            let draft = try recorder.drafts.create(.init(startedAt: .now, appName: nil, output: .video))
            try await makeMovie(at: draft.movieURL)
            plan.uploadPermit = recorder.makeUploadPermit()
            let result = await recorder.keep(
                draft, plan: plan, displayID: display.id, writer: nil,
                interruption: interrupted ? .reachedSizeLimit(stoppedAt: .seconds(1), targetBytes: 1000) : nil,
                salvaged: interrupted, clipboard: originalVersion
            )
            precondition(result == .plain)
            return history.items().first { !before.contains($0.id) }!
        }
        let partial = try await finish(interrupted: true)
        precondition(reopened.derivativeDelivery(of: partial) == .local)
        try await reopened.keepGIF(of: history.fileURL(for: partial), as: .init(), madeFrom: partial,
                                   uploadPermit: reopened.makeUploadPermit())
        precondition(uploads.isEmpty && board.changeCount == originalVersion)

        // An intervening copy owns the board, including during upload preparation.
        settings.copyAfterRecording = true
        board.clearContents()
        precondition(board.setString("newer", forType: .string))
        let ordinary = try await finish(interrupted: false)
        precondition(uploads == [ordinary.id] && board.string(forType: .string) == "newer")
        precondition(!history.hasStudioProject(ordinary) && reopened.derivativeDelivery(of: ordinary) == .ordinary)
        try history.setFavorite(true, of: ordinary)
        precondition(reopened.derivativeDelivery(of: ordinary) == .ordinary && valid?() == true)
        settings.uploadAfterRecording = false
        settings.uploadAfterRecording = true
        precondition(valid?() == false)
        originalVersion = board.changeCount
        settings.copyAfterRecording = false
        let file = history.fileURL(for: ordinary)
        try await reopened.keepGIF(of: file, as: .init(), madeFrom: ordinary, uploadPermit: reopened.makeUploadPermit())
        precondition(uploads.count == 2 && history.item(id: uploads[1])?.media == .gif)
        let bytes = try Data(contentsOf: file)
        try bytes.write(to: file, options: .atomic)
        precondition(reopened.derivativeDelivery(of: ordinary) == .local)
        let edited = file.deletingLastPathComponent().appending(path: "\(UUID()).mp4")
        try bytes.write(to: edited)
        let revision = try history.replaceRecording(of: ordinary, withFileAt: edited, pixelWidth: 320, pixelHeight: 180, duration: 0.5)
        precondition(reopened.derivativeDelivery(of: revision) == .local && reopened.derivativeDelivery(of: ordinary) == nil)

        plan.choices.systemAudio = true
        plan.choices.microphone = true
        var statistics = RecordingWriter.Statistics()
        statistics.audioBuffersWritten = 1
        precondition(plan.delivery(with: statistics) == .local)
        statistics.microphoneBuffersWritten = 1
        precondition(plan.delivery(with: statistics) == .ordinary)
        statistics.hadAudioInterruption = true
        precondition(plan.delivery(with: statistics) == .local)
        statistics.hadAudioInterruption = false
        statistics.audioBuffersWritten = 0
        precondition(plan.delivery(with: statistics) == .local)
        plan.choices.systemAudio = false
        plan.inputInterrupted = true
        precondition(plan.delivery(with: statistics) == .local)
        print("Plain movie provenance, missing inputs, new clipboard contents and late upload authorization checked.")
    }

    private static func checkUploadOnlyDelivery(_ recorder: RecordingCoordinator, root: URL, board: NSPasteboard) async throws {
        let files = recorder.files, settings = recorder.settings, history = recorder.history
        let before = board.changeCount, destination = testDestination()
        settings.historyRetention = .never
        settings.showRecordingQuickAccess = false
        settings.copyAfterRecording = false
        settings.saveAfterRecording = false
        settings.uploadAfterRecording = true
        var cards = Set<UUID>(), requests: [UUID] = []
        let retention = CaptureRetention(
            settings: settings, history: history, cards: { _ in cards }, editors: { [] },
            recordingWindows: { [] }, uploads: { [] }, historyChanged: { _ in }
        )
        recorder.acquireDeliveryLease = { retention.acquireDeliveryLease($0) }
        recorder.uploadKept = { entry, _, valid in precondition(valid()); requests.append(entry.id) }
        recorder.originalUploadDestination = { destination }
        recorder.onRecordingSaveRecovery = { cards.insert($0.id) }
        recorder.onRecorded = { retention.releaseIfUnheld($0.id) }
        defer { files.uploadStarted = nil }
        enum Response { case refused, failed, cancelled, success }
        for response in [Response.refused, .failed, .cancelled, .success] {
            files.uploadStarted = { _ in response != .refused }
            let draft = try recorder.drafts.create(.init(startedAt: .now, appName: nil, output: .audio))
            try makeSilentAudio(at: draft.movieURL)
            var plan = RecordingCoordinator.Plan(
                target: .display, display: display, choices: .init(output: .audio), appName: nil, showsCursor: false
            )
            plan.uploadPermit = recorder.makeUploadPermit()
            let kept = await recorder.keep(draft, plan: plan, displayID: display.id, writer: nil)
            let id = requests.removeFirst()
            precondition(kept == .plain && history.item(id: id) != nil && recorder.hasRecoveryDraft(id))
            precondition(!files.hasUnreviewedSoleUpload && files.confirmStoppingSoleUploads {
                preconditionFailure("A playable draft should survive Quit quietly")
            })
            if response != .refused {
                precondition(cards.isEmpty)
                files.uploadEnded(id, failed: response == .failed, cancelled: response == .cancelled) {
                    retention.acquireDeliveryLease(id)
                }
            }
            if response == .success {
                precondition(cards.isEmpty && !recorder.hasRecoveryDraft(id))
            } else {
                precondition(cards == [id] && recorder.hasRecoveryDraft(id) && history.item(id: id) != nil)
                recorder.recoveryFinished(id)
                cards.remove(id)
                retention.releaseIfUnheld(id)
            }
            precondition(history.item(id: id) == nil && !recorder.drafts.leftovers().contains { $0.id == draft.id })
        }
        // A Replay clip has no recoverable draft. Only a completed Quit can
        // discard it after confirmation. A later veto must leave a working card.
        files.uploadStarted = { _ in true }
        for quitting in [false, true] {
            let url = root.appending(path: "clip-\(UUID()).mov")
            try await makeMovie(at: url)
            let bytes = try Data(contentsOf: url)
            let movie = RecordingFinisher.Movie(
                url: url, duration: 1, pixelWidth: 320, pixelHeight: 180, byteCount: bytes.count, hasAudio: false
            )
            let moved = try await recorder.keepReplay(
                movie, savedAt: .now, appName: "At Save", displayID: display.id, pixelsPerPoint: 1, uploadPermit: recorder.makeUploadPermit()
            )
            guard case let .history(clip) = moved else { preconditionFailure("Missing Replay fixture") }
            precondition(clip.appName == "At Save")
            precondition(requests.removeFirst() == clip.id && cards.isEmpty && files.hasUnreviewedSoleUpload)
            precondition(!files.confirmStoppingSoleUploads { false })
            precondition(files.confirmStoppingSoleUploads { true })
            files.uploadEnded(clip.id, failed: false, cancelled: true) { retention.acquireDeliveryLease(clip.id) }
            files.finishUploadShutdown(quitting: quitting)
            if !quitting {
                let recovered = try Data(contentsOf: history.fileURL(for: clip))
                precondition(cards == [clip.id] && recovered == bytes)
                recorder.recoveryFinished(clip.id)
                cards.remove(clip.id)
                retention.releaseIfUnheld(clip.id)
            }
            precondition(history.item(id: clip.id) == nil && !files.hasUnreviewedSoleUpload)
        }
        precondition(board.changeCount == before && requests.isEmpty && cards.isEmpty)
        // A clipboard file URL is not an independent copy. Its replacement
        // while an upload is pending cannot release the last recording.
        settings.copyAfterRecording = true
        let copiedDraft = try recorder.drafts.create(.init(startedAt: .now, appName: nil, output: .audio))
        try makeSilentAudio(at: copiedDraft.movieURL)
        var copiedPlan = RecordingCoordinator.Plan(
            target: .display, display: display, choices: .init(output: .audio, systemAudio: true), appName: nil, showsCursor: false
        )
        copiedPlan.uploadPermit = recorder.makeUploadPermit()
        recorder.uploadKept = { entry, version, valid in
            precondition(valid() && version == board.changeCount && version != before)
            requests.append(entry.id)
        }
        let result = await recorder.keep(copiedDraft, plan: copiedPlan, displayID: display.id, writer: nil)
        let id = requests.removeFirst()
        precondition(result == .plain && cards.isEmpty && recorder.hasRecoveryDraft(id))
        board.clearContents()
        retention.releaseIfUnheld(id)
        files.uploadEnded(id, failed: true) { retention.acquireDeliveryLease(id) }
        precondition(cards == [id] && recorder.hasRecoveryDraft(id) && history.item(id: id) != nil)
        recorder.recoveryFinished(id)
        cards.remove(id)
        retention.releaseIfUnheld(id)
        precondition(history.item(id: id) == nil)
        print("Upload-only recordings kept their draft or exact Replay file until transfer success or confirmed discard.")
    }

    private static func checkMicrophoneSelection(
        settings: SettingsStore, defaults: UserDefaults, displays: DisplayTopology, capturer: ScreenCapturer,
        history: HistoryStore, files: ScreenshotFiles, drafts: RecordingDrafts
    ) async throws {
        let oldID = settings.recordingMicrophoneID, oldMic = settings.recordingMicrophone
        let countdown = settings.recordingCountdown, oldSystem = settings.recordingSystemAudio
        defer {
            settings.recordingMicrophoneID = oldID
            settings.recordingMicrophone = oldMic
            settings.recordingSystemAudio = oldSystem
            settings.recordingCountdown = countdown
        }
        settings.recordingCountdown = 0
        settings.recordingMicrophoneID = "A"
        settings.recordingMicrophone = false
        settings.recordingSystemAudio = false
        let overlay = OverlayController(topology: displays, capturer: capturer)
        let recorder = RecordingCoordinator(
            settings: settings, displays: displays, capturer: capturer, overlay: overlay, history: history,
            permissions: PermissionCenter(defaults: defaults), files: files, drafts: drafts,
            requestMicrophone: { true }
        )
        var answer: ((Bool) -> Void)?
        recorder.confirmReplayMicrophoneChange = { id, done in
            precondition(id == "B" && settings.recordingMicrophoneID == "A" && !settings.recordingMicrophone)
            answer = done
        }
        func verifyChooser() {
            var asked = false
            let result = recorder.audioChoices { _ in asked = true; return .cancel }
            precondition(asked && result == nil && !settings.recordingMicrophone && settings.recordingMicrophoneID == "A")
        }
        overlay.onWillSetUpRecording?()
        var choice = overlay.recordingChoices
        choice.microphoneID = "B"
        choice.microphone = true
        overlay.onRecordingSetupChange?(.display, display, choice)
        overlay.onRecordingPickerDismissed?()
        precondition(settings.recordingMicrophoneID == "A" && answer == nil)
        verifyChooser()
        for late in [false, true] {
            recorder.record(.display, on: display, choices: choice, appName: "Private fixture")
            let deadline = ContinuousClock.now + .seconds(3)
            while answer == nil {
                precondition(ContinuousClock.now < deadline)
                await Task.yield()
            }
            if late { recorder.cancelCountdown() }
            answer?(late)
            answer = nil
            for _ in 0..<10 { await Task.yield() }
            precondition(!recorder.isRecording && !recorder.isCountingDown && settings.recordingMicrophoneID == "A")
            verifyChooser()
        }
        let plan = RecordingCoordinator.Plan(target: .display, display: display, choices: choice, appName: nil, showsCursor: false)
        let acceptedID = UUID()
        recorder.phase = .countingDown(plan, id: acceptedID)
        recorder.confirmReplayMicrophoneChange = { _, done in
            settings.recordingMicrophoneID = "newer"
            done(true)
        }
        let stale = await recorder.commitMicrophoneSelection(choice, countdown: acceptedID)
        precondition(!stale && settings.recordingMicrophoneID == "newer" && !settings.recordingMicrophone)
        settings.recordingMicrophoneID = "A"
        recorder.confirmReplayMicrophoneChange = { _, done in done(true) }
        let accepted = await recorder.commitMicrophoneSelection(choice, countdown: acceptedID)
        precondition(accepted && settings.recordingMicrophone && settings.recordingMicrophoneID == "B")
        precondition(recorder.audioChoices()?.microphoneID == "B")
        choice.microphone = false
        choice.microphoneID = "unapproved"
        overlay.onRecordingSetupChange?(.display, display, choice)
        precondition(settings.recordingMicrophone && settings.recordingMicrophoneID == "B")
        let disabled = await recorder.commitMicrophoneSelection(choice, countdown: acceptedID)
        precondition(disabled && !settings.recordingMicrophone && settings.recordingMicrophoneID == "B")
        recorder.phase = .idle
        print("Microphone setup, cancelled Record and stale replay confirmation left the device unchanged.")
    }

    private static func testDestination() -> UploadDestination {
        UploadDestination(
            name: "Private fixture", configuration: .webDAV(.init(baseURL: URL(string: "https://invalid.invalid")!, username: "fixture"))
        )
    }

    /// The ordinary path is essential here. A launch recovery alone is quiet
    /// regardless of the renderer result and cannot reproduce this regression.
    private static func checkFailedEffectDelivery(
        make: () -> RecordingCoordinator, board: NSPasteboard
    ) async throws {
        let recorder = make()
        let settings = recorder.settings, history = recorder.history
        let before = board.changeCount
        settings.copyAfterRecording = false
        settings.saveAfterRecording = false
        settings.uploadAfterRecording = true
        settings.showRecordingQuickAccess = false
        defer {
            settings.historyRetention = .never
            settings.copyAfterRecording = true
            settings.uploadAfterRecording = false
        }
        var held = Set<UUID>(), automatic: [UUID] = [], manual: [UUID] = []
        let retention = CaptureRetention(
            settings: settings, history: history, cards: { _ in held }, editors: { [] },
            recordingWindows: { [weak recorder] in recorder?.openRecordingIDs ?? [] }, uploads: { [] }, historyChanged: { _ in }
        )
        recorder.acquireDeliveryLease = { retention.acquireDeliveryLease($0) }
        recorder.onRecordingSaveRecovery = { held.insert($0.id) }
        recorder.effectNotices.showPanel = false
        recorder.uploadKept = { entry, _, valid in precondition(valid()); automatic.append(entry.effectiveContentRevision) }
        var destination = testDestination()
        recorder.originalUploadDestination = { destination }
        recorder.uploadOriginal = { entry, id in
            precondition(id == destination.id && history.item(id: entry.id)?.effectiveContentRevision == entry.effectiveContentRevision)
            manual.append(entry.effectiveContentRevision)
        }
        let normalRender = recorder.renderCursorMovie
        var injected = 0
        recorder.renderCursorMovie = { _, _, _ in injected += 1; throw StudioError.renderFailed }
        var plan = RecordingCoordinator.Plan(
            target: .display, display: display, choices: .init(output: .video, followMouse: true), appName: nil, showsCursor: true
        )
        plan.uploadPermit = recorder.makeUploadPermit()
        precondition(plan.uploadPermit != nil)
        let telemetry = syntheticTelemetry()
        func create() async throws -> RecordingDrafts.Draft {
            let draft = try recorder.drafts.create(.init(startedAt: .now, appName: "Private fixture", output: .video))
            try await makeMovie(at: draft.movieURL)
            try await StudioDraftCheckpointer().saveFinal(
                .init(telemetry: telemetry, isRetimed: true, showsClicks: false, showsKeystrokes: false, showsCursor: true),
                to: draft.telemetryURL
            )
            return draft
        }
        let draft = try await create()
        let delivered = await recorder.keep(draft, plan: plan, displayID: display.id, writer: nil, telemetry: telemetry)
        precondition(delivered == .plain && held.count == 1 && automatic.isEmpty && injected == 1)
        let id = held.first!
        precondition(recorder.hasRecoveryDraft(id))
        let original = history.item(id: id)!
        precondition(recorder.effectNotices.currentID == id && recorder.pendingRecoveries[id]?.id == draft.id)
        precondition(recorder.derivativeDelivery(of: original) == .local && !history.hasStudioMovie(original))
        let pending = history.studioURL(for: original).appending(path: StudioFiles.pendingExport)
        try Data().write(to: pending, options: .withoutOverwriting)
        precondition(recorder.derivativeDelivery(of: original) == nil)
        recorder.effectNotices.perform(.upload, for: id)
        precondition(manual.isEmpty && recorder.effectNotices.currentID == id)
        try FileManager.default.removeItem(at: pending)
        destination.name = "Changed private fixture"
        recorder.effectNotices.perform(.upload, for: id)
        precondition(manual.isEmpty && recorder.effectNotices.currentID == id)
        recorder.effectNotices.perform(.upload, for: id)
        recorder.effectNotices.perform(.upload, for: id)
        precondition(manual == [original.effectiveContentRevision] && automatic.isEmpty && held.contains(id))
        // Simulate quitting with an outstanding recovery. A second coordinator
        // owns the recovered item, which has a different History ID.
        held.remove(id)
        retention.releaseIfUnheld(id)
        let retry = make()
        retry.effectNotices.showPanel = false
        retry.renderCursorMovie = recorder.renderCursorMovie
        retry.acquireDeliveryLease = recorder.acquireDeliveryLease
        retry.onRecordingSaveRecovery = recorder.onRecordingSaveRecovery
        retry.uploadKept = recorder.uploadKept
        let recovered = await retry.recoverLeftover(recorder.drafts.leftovers().first!, on: display.id)
        precondition(recovered == .plain && held.count == 1 && injected == 2 && automatic.isEmpty)
        let freshID = held.first!
        precondition(retry.hasRecoveryDraft(freshID))
        precondition(freshID != id && retry.effectNotices.currentID == freshID)
        await retry.openStudio(history.item(id: freshID)!, shows: false)
        guard let window = retry.studioWindows[freshID] else { preconditionFailure("Failed to load recovered project") }
        let exported = await window.debugExport()
        await retry.waitForFinishing()
        precondition(exported != nil && automatic.isEmpty && board.changeCount == before)
        precondition(!retry.hasRecoveryDraft(freshID))
        precondition(retry.derivativeDelivery(of: history.item(id: freshID)!) == .local)
        window.debugCloseWithoutExporting()
        retry.recoveryFinished(freshID)
        held.remove(freshID)
        retention.releaseIfUnheld(freshID)

        settings.historyRetention = .oneWeek
        plan.uploadPermit = recorder.makeUploadPermit()
        let another = try await create()
        let closed = await recorder.keep(another, plan: plan, displayID: display.id, writer: nil, telemetry: telemetry)
        precondition(closed == .plain && injected == 3 && automatic.isEmpty)
        let closedID = recorder.effectNotices.currentID!
        await recorder.openStudio(history.item(id: closedID)!, shows: false)
        guard let editor = recorder.studioWindows[closedID] else { preconditionFailure("Missing Studio retry window") }
        let saved = await withCheckedContinuation { done in editor.closeIfSaved { done.resume(returning: $0) } }
        await recorder.waitForFinishing()
        precondition(saved && history.hasStudioMovie(history.item(id: closedID)!) && automatic.isEmpty)
        precondition(recorder.effectNotices.currentID == nil)

        plan.uploadPermit = recorder.makeUploadPermit()
        let toSave = try await create()
        let saveReady = await recorder.keep(toSave, plan: plan, displayID: display.id, writer: nil, telemetry: telemetry)
        precondition(saveReady == .plain && injected == 4 && automatic.isEmpty)
        let saveID = recorder.effectNotices.currentID!
        var savedOriginal: URL?
        recorder.onSaved = { savedID, url, current in
            precondition(savedID == saveID && current)
            savedOriginal = url
        }
        recorder.effectNotices.perform(.save, for: saveID)
        let originalBytes = try Data(contentsOf: history.fileURL(for: history.item(id: saveID)!))
        let savedBytes = try Data(contentsOf: savedOriginal!)
        precondition(savedBytes == originalBytes && automatic.isEmpty && recorder.effectNotices.currentID == nil)
        recorder.onSaved = nil

        recorder.renderCursorMovie = normalRender
        // Reconstructing a pointer track from its last checkpoint can produce
        // a playable render, but it was never a complete live take.
        let prior = Set(history.items().map(\.id))
        plan.uploadPermit = recorder.makeUploadPermit()
        let checkpoint = try await create()
        let repaired = await recorder.keep(checkpoint, plan: plan, displayID: display.id, writer: nil)
        precondition(repaired == .plain && automatic.isEmpty && board.changeCount == before)
        let repairedEntry = history.items().first { !prior.contains($0.id) }!
        precondition(history.hasStudioMovie(repairedEntry) && recorder.derivativeDelivery(of: repairedEntry) == .local)
        precondition(recorder.canDeliverRecording(id: repairedEntry.id, at: history.fileURL(for: repairedEntry), notify: false))
        plan.uploadPermit = recorder.makeUploadPermit()
        let success = try await create()
        let normal = await recorder.keep(success, plan: plan, displayID: display.id, writer: nil, telemetry: telemetry)
        precondition(normal == .plain && automatic.count == 1 && board.changeCount == before)
        precondition(history.items().contains { $0.effectiveContentRevision == automatic.first && recorder.derivativeDelivery(of: $0) == .ordinary })
        let source = history.items().first { $0.effectiveContentRevision == automatic.first }!
        let reused = await recorder.present(source, displayID: display.id, uploadPermit: plan.uploadPermit)
        precondition(reused && automatic.count == 1)
        settings.uploadAfterRecording = false
        let disabled = recorder.makeUploadPermit()
        settings.uploadAfterRecording = true
        let enabledLate = await recorder.present(source, displayID: display.id, uploadPermit: disabled)
        precondition(enabledLate && automatic.count == 1)
        let revoked = recorder.makeUploadPermit()
        settings.uploadAfterRecording = false
        settings.uploadAfterRecording = true
        let restored = await recorder.present(source, displayID: display.id, uploadPermit: revoked)
        precondition(restored && automatic.count == 1)
        let oldDestination = recorder.makeUploadPermit()
        destination = testDestination()
        let redirected = await recorder.present(source, displayID: display.id, uploadPermit: oldDestination)
        precondition(redirected && automatic.count == 1)
        try await checkGIFRevision(recorder, source: source, board: board)
        precondition(automatic.count == 1 && board.changeCount == before)
        for entry in history.items() { history.delete(entry) }
        precondition(recorder.drafts.leftovers().isEmpty)
        settings.historyRetention = .never
        settings.showRecordingQuickAccess = true
        settings.uploadAfterRecording = false
        let oldDirectory = settings.exportDirectory
        for failSave in [false, true] {
            let plain = try recorder.drafts.create(.init(startedAt: .now, appName: "Private fixture"))
            try await makeMovie(at: plain.movieURL)
            settings.saveAfterRecording = failSave
            if failSave { settings.exportDirectory = plain.movieURL }
            let ordinary = RecordingCoordinator.Plan(
                target: .display, display: display, choices: .init(output: .video), appName: nil, showsCursor: false
            )
            let kept = await recorder.keep(plain, plan: ordinary, displayID: display.id, writer: nil)
            precondition(kept == .plain && held.count == 1)
            let card = held.removeFirst()
            precondition(recorder.hasRecoveryDraft(card) && recorder.drafts.leftovers().map(\.id) == [plain.id])
            recorder.recoveryFinished(card)
            retention.releaseIfUnheld(card)
            precondition(!recorder.hasRecoveryDraft(card) && recorder.drafts.leftovers().isEmpty)
        }
        settings.exportDirectory = oldDirectory
        settings.saveAfterRecording = false
        settings.showRecordingQuickAccess = false
        print("Failed effect, explicit original upload, quiet relaunch, Studio retry, close and ordinary success checked.")
    }

    private static func checkGIFRevision(
        _ recorder: RecordingCoordinator, source: HistoryItem, board: NSPasteboard
    ) async throws {
        let history = recorder.history, sourceURL = recorder.history.fileURL(for: source)
        let marker = history.studioURL(for: source).appending(path: StudioFiles.pendingExport)
        let render = recorder.renderGIF
        let settings = recorder.settings
        let prior = (settings.copyAfterRecording, settings.saveAfterRecording)
        settings.copyAfterRecording = true
        settings.saveAfterRecording = true
        defer {
            recorder.renderGIF = render
            settings.copyAfterRecording = prior.0
            settings.saveAfterRecording = prior.1
        }
        let files = FileManager.default
        let before = (board.changeCount, Set(history.items().map(\.id)), Set(try files.contentsOfDirectory(atPath: settings.exportDirectory.path)))
        enum Change { case review, pending, revision }
        for change in [Change.review, .pending, .revision] {
            var ready: CheckedContinuation<Void, Never>?
            var temporary: URL?
            var reviewed = true
            recorder.renderGIF = { movie, destination, options, progress in
                let gif = try await render(movie, destination, options, progress)
                temporary = gif.url
                await withCheckedContinuation { ready = $0 }
                return gif
            }
            let task = Task {
                try await recorder.keepGIF(of: sourceURL, as: .init(), madeFrom: source, uploadPermit: recorder.makeUploadPermit(),
                                           stillReviewed: { reviewed })
            }
            let deadline = ContinuousClock.now + .seconds(15)
            while ready == nil {
                precondition(ContinuousClock.now < deadline)
                await Task.yield()
            }
            switch change {
            case .review: reviewed = false
            case .pending: try Data().write(to: marker, options: .withoutOverwriting)
            case .revision:
                let replacement = sourceURL.deletingLastPathComponent().appending(path: "\(UUID()).mp4")
                try files.copyItem(at: sourceURL, to: replacement)
                _ = try history.replaceStudioMovie(
                    of: source, withFileAt: replacement, pixelWidth: source.pixelWidth, pixelHeight: source.pixelHeight,
                    duration: source.duration!, project: history.studioMovieProject(of: source)!
                )
            }
            ready?.resume()
            do {
                try await task.value
                preconditionFailure("A stale GIF reached delivery")
            } catch is CancellationError {}
            if change == .pending { try files.removeItem(at: marker) }
            let exported = Set(try files.contentsOfDirectory(atPath: settings.exportDirectory.path))
            precondition(!files.fileExists(atPath: temporary!.path) && board.changeCount == before.0)
            precondition(Set(history.items().map(\.id)) == before.1 && exported == before.2)
        }
        print("A stale review, pending export and replaced recording all discarded the temporary GIF before delivery.")
    }

    private static func replayChecks(
        _ recorder: RecordingCoordinator, capturer: ScreenCapturer, defaults: UserDefaults, board: NSPasteboard, root: URL
    ) async throws {
        let settings = recorder.settings, history = recorder.history
        settings.replayTargetMode = .selectedDisplays
        settings.replayDisplays = ReplayDisplaySelection()
        settings.replayHUDPosition = .off
        let permissions = PermissionCenter(defaults: defaults)
        let replay = ReplayCoordinator(
            settings: settings, displays: recorder.displays, capturer: capturer, permissions: permissions,
            recordings: recorder, history: history, customShortcuts: CustomCaptureShortcutStore(defaults: defaults)
        )
        precondition(ReplayCoordinator.microphoneAvailable("", devices: ["A"], defaultID: "A"))
        precondition(!ReplayCoordinator.microphoneAvailable("", devices: [], defaultID: nil))
        precondition(!ReplayCoordinator.microphoneAvailable("B", devices: ["A"], defaultID: "A"))
        precondition(ReplayCoordinator.microphoneAvailable("B", devices: ["A", "B"], defaultID: "A"))
        precondition(ReplayCoordinator.clipDelivery(sound: .none, microphoneMuted: false, audioStalled: false, tracks: []) == .ordinary)
        precondition(ReplayCoordinator.clipDelivery(sound: .all, microphoneMuted: true, audioStalled: false, tracks: [.systemAudio]) == .ordinary)
        precondition(ReplayCoordinator.clipDelivery(sound: .all, microphoneMuted: false, audioStalled: false, tracks: [.systemAudio]) == .local)
        precondition(ReplayCoordinator.clipDelivery(sound: .microphone, microphoneMuted: false, audioStalled: true, tracks: [.microphone]) == .local)
        precondition(ReplayCoordinator.clipDelivery(sound: .system, microphoneMuted: false, audioStalled: false, tracks: []) == .local)
        let previousSound = settings.replaySound
        let previousMute = settings.replayMicrophoneMuted
        for sound in [ReplaySound.all, .microphone, .system, .none] {
            settings.replaySound = sound
            let survived = replay.debugStartSurvives(on: display) {
                replay.toggleMicrophoneMute()
                replay.toggleMicrophoneMute()
            }
            precondition(settings.replayMicrophoneMuted == previousMute && survived == !sound.keepsMicrophone)
            precondition(replay.debugStartSurvives(on: display, changes: {}))
        }
        settings.replaySound = previousSound
        print("A mute cycle withdrew only pending Replay starts that could have buffered microphone audio.")
        // An asleep coordinator can reconcile an armed preference without accessing any capture device.
        replay.pauseForSleep()
        for armed in [true, false] {
            settings.replayEnabled = armed
            precondition(!replay.finishBeforeQuitting { preconditionFailure("Idle replay needed to wait") })
            replay.setEnabled(false)
            precondition(replay.isArmed == armed)
            replay.resumeAfterCancelledQuit()
            precondition(replay.isArmed == armed && !replay.isOn && permissions.statuses.isEmpty)
            settings.replayEnabled = true
            replay.setEnabled(false)
            precondition(!replay.isArmed)
        }

        var focus = ReplayCoordinator.ActiveDisplayFocus(1)
        let start = ContinuousClock.now
        precondition(!focus.update(2, saving: false, at: start))
        precondition(!focus.update(1, saving: false, at: start + .seconds(1)))
        precondition(!focus.update(2, saving: false, at: start + .seconds(2)))
        precondition(focus.update(2, saving: false, at: start + .seconds(4)) && focus.id == 2)
        precondition(!focus.update(1, saving: true, at: start + .seconds(5)))
        precondition(!focus.update(1, saving: true, at: start + .seconds(7)) && focus.id == 2)
        precondition(focus.update(1, saving: false, at: start + .seconds(8)) && focus.id == 1)

        settings.historyRetention = .never
        let entry = history.items().first!, file = history.fileURL(for: entry)
        let edited = root.appending(path: "trim.mp4"), replacement = root.appending(path: "other.mp4")
        try FileManager.default.copyItem(at: file, to: edited)
        try FileManager.default.copyItem(at: file, to: replacement)
        var copied: [UUID] = [], released: [UUID] = []
        let hold = RecordingClipboardHold(
            changeCount: { board.changeCount }, released: { released.append($0) }, notificationCenter: NotificationCenter()
        )
        recorder.files.recordingCopied = { id in
            copied.append(id)
            hold.copied(id, retention: settings.historyRetention)
        }
        defer { recorder.files.recordingCopied = nil }
        let presented = await recorder.present(entry, displayID: display.id)
        precondition(presented && copied == [entry.id] && hold.heldID == entry.id)
        let initial = board.changeCount
        precondition(replay.copySavedClip(id: entry.id))
        precondition(board.changeCount != initial && copied == [entry.id, entry.id] && hold.heldID == entry.id)
        let cancelled = Task { replay.copySavedClip(id: entry.id) }
        cancelled.cancel()
        let wrote = await cancelled.value
        precondition(!wrote && copied.count == 2 && hold.heldID == entry.id)

        // After the card closes the private clipboard is the sole hold.
        let retention = CaptureRetention(
            settings: settings, history: history, cards: { _ in hold.heldIDs }, editors: { [] }, recordingWindows: { [] },
            uploads: { [] }, historyChanged: { _ in }
        )
        retention.releaseIfUnheld(entry.id)
        precondition(FileManager.default.isReadableFile(atPath: file.path))
        let current = try history.replaceRecording(of: entry, withFileAt: edited, pixelWidth: 320, pixelHeight: 180, duration: 0.5)
        precondition(replay.recentRecording(id: entry.id, notifyMissing: false)?.effectiveContentRevision == current.effectiveContentRevision)
        board.clearContents()
        hold.check()
        precondition(released == [entry.id])
        retention.releaseIfUnheld(entry.id)
        precondition(replay.recentRecording(id: entry.id, notifyMissing: false) == nil)
        let reused = try history.add(
            movingFileAt: replacement, name: file.deletingPathExtension().lastPathComponent, kind: .recording,
            pixelWidth: 320, pixelHeight: 180, appName: nil
        )
        precondition(reused.fileName == entry.fileName && reused.id != entry.id)
        precondition(!replay.copySavedClip(id: entry.id) && copied.count == 2)
        precondition(replay.recentRecording(id: entry.id, notifyMissing: false) == nil)
        print("Replay resumed after cancelled Quit, followed sustained display changes and kept copied clips until clipboard replacement.")
    }

    /// No suspension here. Clear the synthetic phases before any queued startup can run.
    private static func checkDemoOwnership(_ recorder: RecordingCoordinator) {
        let target = WindowTarget(id: 55, frame: frame, ownerName: "Demo", title: nil)
        let window = DebugRecordingDemo.FlowWindow(target: target, close: {})
        let normal = RecordingCoordinator.Plan(target: .window(target), display: display, choices: .init(), appName: "Demo", showsCursor: false)
        recorder.phase = .starting(normal, stops: false)
        precondition(recorder.debugRecord(window, on: display, output: .video) == nil)
        precondition(normal.delivery == .ordinary && window.countdownID == nil)
        recorder.phase = .idle
        guard let first = recorder.debugRecord(window, on: display, output: .video),
              case .countingDown(let plan, _) = recorder.phase else { preconditionFailure("Demo refused") }
        precondition(plan.delivery == .quiet && normal.delivery == .ordinary)
        recorder.phase = .starting(normal, stops: false)
        precondition(!recorder.debugStopFlow(first))
        guard case .starting(_, false) = recorder.phase else { preconditionFailure("Demo stopped an unrelated recording") }

        // Restart uses the same window. Only the new countdown may stop its recording.
        recorder.phase = .idle
        guard let next = recorder.debugRecord(window, on: display, output: .video), next != first else { preconditionFailure("Restart refused") }
        precondition(!recorder.debugStopFlow(first))
        guard case .countingDown(let replacement, let active) = recorder.phase, active == next else { preconditionFailure("Stale timer cancelled restart") }
        recorder.phase = .starting(replacement, stops: false)
        precondition(!recorder.debugStopFlow(first) && recorder.debugStopFlow(next))
        guard case .starting(_, true) = recorder.phase else { preconditionFailure("Demo couldn't stop its own recording") }
        recorder.phase = .idle
        print("Demo timers and clipboard suppression stay with their recording across overlaps and restarts.")
    }

    private static func checkStopDuringStartup(_ recorder: RecordingCoordinator) {
        for output in [RecordingOutput.video, .audio] {
            let plan = RecordingCoordinator.Plan(
                target: .display, display: display, choices: .init(output: output, systemAudio: true),
                appName: nil, showsCursor: false
            )
            recorder.phase = .starting(plan, stops: false)
            precondition(!recorder.cancelStoppedStartup())
            if output == .audio { recorder.recordAudio() } else { recorder.recordScreen() }
            precondition(recorder.cancelStoppedStartup() && !recorder.isRecording)

            recorder.phase = .starting(plan, stops: false)
            var calls = 0
            recorder.stopStartingStream = { calls += 1 }
            recorder.stop()
            recorder.stop()
            precondition(calls == 1 && recorder.isRecording)
            recorder.stopStartingStream = nil
            recorder.phase = .idle
        }
        print("Stop cancels pending screen and sound setup and fixes a starting stream’s cutoff exactly once.")
    }

    private static func checkRestartPermissions() {
        for microphone in [false, true] {
            for keys in [false, true] {
                var plan = RecordingCoordinator.Plan(
                    target: .display, display: display, choices: .init(output: .video, microphone: microphone, showsKeystrokes: keys),
                    appName: nil, showsCursor: false
                )
                // The first restart still lacks permission. The next one may use the original selection.
                for allowed in [false, false, true] {
                    plan.beginTake()
                    precondition(plan.choices.microphone == microphone && plan.choices.showsKeystrokes == keys)
                    var checkedKeys = false
                    func checkMonitoring() -> Bool { checkedKeys = true; return allowed }
                    plan.applyInputPermissions(microphoneAllowed: allowed, monitoringAllowed: checkMonitoring())
                    precondition(checkedKeys == keys)
                    precondition(plan.choices.microphone == (microphone && allowed))
                    precondition(plan.choices.showsKeystrokes == (keys && allowed))
                    precondition(plan.delivery == (!allowed && (microphone || keys) ? .local : .ordinary))
                }
            }
        }
        let window = WindowTarget(id: 55, frame: frame, ownerName: "Fixture", title: nil)
        var restricted = RecordingCoordinator.Plan(
            target: .window(window), display: display, choices: .init(output: .video, showsKeystrokes: true),
            appName: nil, showsCursor: false
        )
        restricted.beginTake()
        precondition(!restricted.choices.showsKeystrokes)
        var studio = RecordingCoordinator.Plan(
            target: .window(window), display: display, choices: .init(output: .studio, showsKeystrokes: true),
            appName: nil, showsCursor: false
        )
        studio.applyInputPermissions(microphoneAllowed: true, monitoringAllowed: false)
        precondition(studio.delivery == .local && !studio.wantsStudioKeys(keepForStudio: true))
        studio.beginTake()
        studio.applyInputPermissions(microphoneAllowed: true, monitoringAllowed: true)
        precondition(studio.delivery == .ordinary && studio.wantsStudioKeys(keepForStudio: false))
        var live = syntheticTelemetry()
        precondition(!studio.hasCompleteEffects(for: .studio, live: live, checkpoint: nil))
        // No key presses with a healthy monitor is a complete take.
        live.keystrokeMode = .shortcuts
        precondition(studio.hasCompleteEffects(for: .studio, live: live, checkpoint: nil))
        studio.choices.camera = true
        live.cameraFailed = true
        let checkpoint = StudioDraftTelemetry(
            telemetry: live, isRetimed: true, movieStart: 0, cameraStart: 0, cameraWanted: true,
            showsClicks: false, showsKeystrokes: true
        )
        let repaired = checkpoint.resolvedTelemetry(movieDuration: 1, hasCameraFile: true)
        precondition(repaired.camera != nil && repaired.cameraFailed != true)
        precondition(!studio.hasCompleteEffects(for: .studio, live: live, checkpoint: nil))
        precondition(!studio.hasCompleteEffects(for: .studio, live: nil, checkpoint: checkpoint))
        precondition(studio.hasCompleteEffects(for: .studio, live: repaired, checkpoint: nil))
        print("Restart rechecks only the requested microphone and keystrokes after permission changes.")
    }

    private static func syntheticTelemetry() -> StudioTelemetry {
        let window = WindowTarget(id: 55, frame: frame, ownerName: "Fixture", title: nil, pid: 15)
        func plan(_ target: RecordingTarget, _ choices: RecordingChoices) -> RecordingCoordinator.Plan {
            .init(target: target, display: display, choices: choices, appName: nil, showsCursor: false)
        }
        let remembered = RecordingChoices(output: .video, showsKeystrokes: true, followMouse: true)
        precondition(plan(.area(frame), remembered).choices.showsKeystrokes)
        var studio = remembered
        studio.output = .studio
        precondition(plan(.window(window), studio).choices.showsKeystrokes)
        studio.output = .video
        let choice = plan(.window(window), studio).choices
        precondition(choice.usesCursorCamera && !choice.showsKeystrokes)
        let keys = TelemetryRecorder()
        keys.begin(area: frame, pixelsPerPoint: 1, targetWindowID: window.id, targetPID: window.pid)
        keys.frontmostPID = { window.pid }
        keys.isSecureInputOn = { false }
        keys.move(at: 0.1, location: CGPoint(x: 60, y: 50))
        for keeps in [false, true] {
            keys.keyMode = TelemetryRecorder.keystrokeMode(
                showsKeystrokes: choice.showsKeystrokes, keepsForStudio: keeps, recordsWindow: true,
                inputMonitoringAllowed: true, mode: .all
            )
            keys.press(.init(keyCode: 0, modifiers: [], characters: "a", keyCharacters: "a"), at: 0.2, eventPID: window.pid, eventWindow: window.id)
        }
        let result = keys.stop()
        precondition(result.keys.isEmpty && !result.samples.isEmpty)
        return result
    }

    private static func makeSilentAudio(at url: URL) throws {
        let temporary = url.deletingPathExtension().appendingPathExtension("m4a")
        do {
            let file = try AVAudioFile(forWriting: temporary, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1
            ])
            let samples = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24_000)!
            samples.frameLength = samples.frameCapacity
            samples.floatChannelData![0].update(repeating: 0, count: Int(samples.frameLength))
            try file.write(from: samples)
        }
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    /// Exercise actual audio finishing with private synthetic input. The
    /// destination is only a value for permit checks. No network client exists.
    private static func checkVoiceAndInterruptedDelivery(_ recorder: RecordingCoordinator, board: NSPasteboard) async throws {
        typealias Delivery = RecordingCoordinator.Delivery
        let partial: [RecordingCoordinator.Interruption] = [
            .streamStopped(stoppedAt: .seconds(1), reason: "Fixture"),
            .writerFailed(stoppedAt: .seconds(2), writtenDuration: .seconds(1)),
            .lowDiskSpace(stoppedAt: .seconds(1))
        ]
        for reason in partial {
            precondition(Delivery.ordinary.finishing(voiceFailed: false, interruption: reason, salvaged: false) == .local)
            precondition(Delivery.quiet.finishing(voiceFailed: true, interruption: reason, salvaged: true) == .quiet)
        }
        let limit = RecordingCoordinator.Interruption.reachedSizeLimit(stoppedAt: .seconds(1), targetBytes: 5_000_000)
        precondition(Delivery.ordinary.finishing(voiceFailed: false, interruption: limit, salvaged: false) == .ordinary)
        precondition(Delivery.ordinary.finishing(voiceFailed: true, interruption: limit, salvaged: false) == .local)
        precondition(Delivery.ordinary.finishing(voiceFailed: false, interruption: limit, salvaged: true) == .local)
        let settings = recorder.settings
        settings.uploadAfterRecording = true
        settings.copyAfterRecording = false
        settings.showRecordingQuickAccess = false
        settings.saveAfterRecording = false
        let destination = testDestination()
        recorder.originalUploadDestination = { destination }
        let changeCount = board.changeCount
        var uploads: [UUID] = []
        recorder.uploadKept = { entry, _, valid in precondition(valid()); uploads.append(entry.id) }
        var recovered: UUID?
        recorder.onRecordingSaveRecovery = { recovered = $0.id }
        enum Scenario { case failure, missing, salvage, successful }
        for scenario in [Scenario.failure, .missing, .salvage, .successful] {
            settings.historyRetention = scenario == .successful ? .oneWeek : .never
            recovered = nil
            var attempts = 0
            recorder.isolateRecordingVoice = { _, scratch in
                attempts += 1
                switch scenario {
                case .failure:
                    try Data([1]).write(to: scratch, options: .withoutOverwriting)
                    throw VoiceIsolation.IsolationError.renderingFailed("Synthetic failure")
                case .missing: return .noMicrophone
                case .salvage, .successful: return .alreadyIsolated
                }
            }
            let draft = try recorder.drafts.create(.init(
                startedAt: .now, appName: "Private voice fixture", output: .audio, isolatesVoice: true
            ))
            try makeSilentAudio(at: draft.movieURL)
            var plan = RecordingCoordinator.Plan(
                target: .display, display: display, choices: .init(output: .audio, microphone: true), appName: nil, showsCursor: false
            )
            plan.uploadPermit = recorder.makeUploadPermit()
            precondition(plan.uploadPermit != nil)
            let kept = await recorder.keep(draft, plan: plan, displayID: display.id, writer: nil, salvaged: scenario == .salvage)
            precondition(kept == .plain && attempts == 1 && board.changeCount == changeCount)
            precondition(!FileManager.default.fileExists(atPath: draft.voiceURL.path))
            if scenario == .successful {
                precondition(uploads.count == 1 && recovered == nil)
            } else {
                guard let id = recovered, let entry = recorder.history.item(id: id) else {
                    preconditionFailure("A local-only recording lost its recovery card")
                }
                precondition(uploads.isEmpty && recorder.hasRecoveryDraft(id))
                precondition(FileManager.default.isReadableFile(atPath: recorder.history.fileURL(for: entry).path))
                recorder.recoveryFinished(id)
                recorder.history.delete(entry)
            }
        }
        print("Voice Isolation failures, missing microphone tracks and interrupted recordings stayed local. A normal result uploaded once.")
    }

    private static func makeMovie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            precondition(writer.status == .writing && ContinuousClock.now < deadline)
            await Task.yield()
        }
        var frame: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &frame)
        let pixels = frame!
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 128, CVPixelBufferGetBytesPerRow(pixels) * 180)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        precondition(adaptor.append(pixels, withPresentationTime: .zero))
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 2))
        await writer.finishWriting()
        precondition(writer.status == .completed)
    }
}
