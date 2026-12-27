import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import OMSCapture
import OMSCore
import OMSStudio
@testable import OMSRecording
@testable import OhMyShot

/// Scripts/test-capture-delivery.sh --recording. No screen, microphone, key tap or public pasteboard.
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
        recorder.uploadKept = { uploads.append($0.id) }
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
        // An ordinary recording can still upload even when the user turns Copy off.
        settings.copyAfterRecording = false
        let entry = history.items().first!
        let presented = await recorder.present(entry, displayID: display.id)
        precondition(presented && uploads == [entry.id] && board.changeCount == before)
        settings.copyAfterRecording = true
        settings.uploadAfterRecording = false
        recorder.uploadKept = nil
        print("Repeated launch recovery kept the clipboard unchanged and started no uploads. Ordinary delivery uploaded once.")
        print("Copy-only recovery held MP4, GIF and M4A without copying. Failed Video project persistence left a readable, retryable draft.")
        files.recordingCopied = nil
        try await replayChecks(recorder, capturer: capturer, defaults: defaults, board: board, root: root)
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
