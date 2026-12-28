import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@_spi(StudioUI) @testable import OMSStudio
@testable import OMSStudioUI

private actor StudioSaveOutcomeGate {
    private var continuation: CheckedContinuation<SaveOutcome, Never>?
    private var pendingOutcome: SaveOutcome?

    func wait() async -> SaveOutcome {
        if let pendingOutcome {
            self.pendingOutcome = nil
            return pendingOutcome
        }
        return await withCheckedContinuation { continuation = $0 }
    }

    func complete(_ outcome: SaveOutcome) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: outcome)
        } else {
            pendingOutcome = outcome
        }
    }
}

private func waitForEvent(_ stream: AsyncStream<Void>, timeout: Duration = .seconds(3)) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() != nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return false
        }
        let received = await group.next() ?? false
        group.cancelAll()
        return received
    }
}

@MainActor
@Suite(.serialized)
struct StudioWindowSaveTests {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "StudioWindowSaveTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func window(
        folder: URL, retainsInHistory: Bool = true, duration: Double = 1, project: StudioProject = StudioProject(),
        source: URL? = nil,
        kept: @escaping (StudioProject) -> Void = { _ in },
        makeGIF: StudioWindowController.Actions.MakeGIF? = nil,
        save: @escaping (URL) -> URL?
    ) -> (StudioWindowController, StudioDocument) {
        let source = source ?? folder.appending(path: "source.mp4")
        let document = StudioDocument(
            source: source, telemetry: StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 1), project: project, duration: duration,
            recordingSize: CGSize(width: 160, height: 100), folder: folder, hasBeenExported: true, background: { _, _ in nil }
        )
        document.compositionLoader = { _, _ in throw CancellationError() }
        let prepareGIF: (@MainActor () -> StudioWindowController.Actions.MakeGIF?)?
        if let makeGIF { prepareGIF = { makeGIF } } else { prepareGIF = nil }
        let controller = StudioWindowController(
            document: document, title: "Studio", swatches: [], movie: source,
            actions: .init(
                keep: { _, snapshot in kept(snapshot); return source },
                copy: { _ in Issue.record("Unexpected clipboard fallback") }, save: save, progress: { _ in },
                prepareGIF: prepareGIF
            ), retainsInHistory: retainsInHistory
        )
        controller.renderMovie = { document, _, url, _ in
            StudioExporter.Movie(url: url, pixelWidth: 160, pixelHeight: 100, duration: document.movieDuration, byteCount: 0)
        }
        return (controller, document)
    }

    private func closeAndWait(_ editor: StudioWindowController) async -> Bool {
        let closed = AsyncStream<Void>.makeStream()
        editor.closeIfSaved { saved in
            if saved { closed.continuation.yield() }
            closed.continuation.finish()
        }
        return await waitForEvent(closed.stream)
    }

    @Test func closeAndQuitUseTheCurrentHistorySettingAndDiscardOnlyTheConfirmedRevision() async throws {
        for initial in [false, true] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let (editor, doc) = window(folder: folder, retainsInHistory: initial) { _ in nil }
            defer { doc.markExported(); editor.window?.close() }
            var retained = initial
            editor.currentHistoryRetention = { retained }
            doc.project.aspect = .square
            let confirmed = doc.project
            for setting in [!initial, initial] {
                retained = setting
                #expect(editor.requiresExternalCopy == !setting)
                #expect(try await editor.closeDecision(for: .keep) == (setting ? .keep : .confirmExternalCopy))
                #expect(try await editor.closeDecision(for: .quit) == (setting ? .keep : .confirmExternalCopy))
                #expect(try await editor.closeDecision(for: .discard(confirmed)) == (setting ? .keep : .discard))
            }
            retained = false
            doc.project.padding = 0.23
            #expect(try await editor.closeDecision(for: .discard(confirmed)) == .confirmExternalCopy)
            // Exercise a policy change at the write boundary, after the initial close decision.
            editor.currentHistoryRetention = { doc.hasPendingSave }
            #expect(try await editor.closeDecision(for: .quit) == .confirmExternalCopy)
            #expect(!doc.hasPendingSave)
        }
    }

    @Test func externalCopyDecisionWaitsForBothSuccessfulAndFailedBackgroundLoads() async throws {
        for valid in [false, true] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let (editor, doc) = window(folder: folder, retainsInHistory: false) { $0 }
            defer { doc.markExported(); editor.window?.close() }
            try await doc.flushSave()
            #expect(editor.saveCopy(doc.source) != nil)
            let picture = folder.appending(path: "chosen.png")
            if valid {
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: picture)
            }
            let gate = AsyncStream<Void>.makeStream()
            editor.enqueueProjectEdit { document in
                _ = await waitForEvent(gate.stream)
                do {
                    try await document.choosePicture(at: picture)
                    #expect(valid)
                } catch {
                    #expect(!valid)
                }
            }
            #expect(editor.hasPendingProjectSave)
            let decision = Task { try await editor.closeDecision(for: .keep) }
            gate.continuation.yield()
            #expect(try await decision.value == (valid ? .confirmExternalCopy : .skipExport))
            #expect((doc.lastPicture != nil) == valid)
            try await doc.flushSave()
        }
    }

    @Test func failedCloseDoesNotSkipExportForTheNextRevision() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var kept: [StudioProject] = []
        let (editor, doc) = window(folder: folder, kept: { kept.append($0) }) { _ in nil }
        try await doc.flushSave()
        doc.setProjectWriter(StudioProjectWriter(write: { _, _ in throw CocoaError(.fileWriteNoPermission) }))
        doc.project.padding = 0.23
        let cancelled = doc.project
        editor.cancelledExportProject = cancelled
        for request in [StudioWindowController.CloseAction.keep, .skipExport(cancelled), .quit] {
            await #expect(throws: CocoaError.self) { try await editor.closeDecision(for: request) }
            #expect(doc.hasPendingSave)
        }
        doc.setProjectWriter(StudioProjectWriter())
        #expect(try await editor.closeDecision(for: .keep) == .confirmCancelledExport)
        #expect(doc.saveState == .saved)
        #expect(try await editor.closeDecision(for: .skipExport(cancelled)) == .skipExport)
        doc.project.padding = 0.24
        #expect(try await editor.closeDecision(for: .skipExport(cancelled)) == .keep)
        #expect(await closeAndWait(editor))
        #expect(kept == [doc.project] && !doc.hasUnexportedChanges)
    }

    @Test func closeSavesAndExportsQueuedClipsInTheOrderChosen() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var kept: [StudioProject] = []
        let (editor, doc) = window(folder: folder, kept: { kept.append($0) }) { _ in nil }
        try await doc.flushSave()
        let first = folder.appending(path: "first.mov")
        let second = folder.appending(path: "second.mp4")
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        doc.videoClipImporter = { source, destination in
            try Data(source.lastPathComponent.utf8).write(to: destination)
            if source == first {
                started.continuation.yield()
                _ = await waitForEvent(gate.stream)
                return 3
            }
            return 5
        }
        editor.importVideoClip(from: first)
        editor.importVideoClip(from: second)
        #expect(editor.hasPendingProjectSave)
        let closing = Task { await closeAndWait(editor) }
        #expect(await waitForEvent(started.stream))
        #expect(doc.project.clips.isEmpty && kept.isEmpty)
        gate.continuation.yield()
        #expect(await closing.value)
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
        #expect(saved.clips.map(\.sourceEnd) == [1, 3, 5])
        #expect(saved == doc.project && kept == [saved])
        #expect(!editor.hasPendingProjectSave)
    }

    @Test func delayedPauseRemovalIsSavedOnCloseAndSkippedAfterSplitOrForcedClose() async throws {
        // A quiet track shorter than the recording leaves a non-silent (unknown) tail.
        let source = try await StudioSoundTests.movie(seconds: 1.5, sounds: [(1, 0)])
        defer { try? FileManager.default.removeItem(at: source) }
        enum Scenario { case close, split, force }
        for scenario in [Scenario.close, .split, .force] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let (editor, doc) = window(folder: folder, duration: 4, source: source) { _ in nil }
            try await doc.flushSave()
            let gate = AsyncStream<Void>.makeStream()
            let closed = AsyncStream<Void>.makeStream()
            editor.enqueueProjectEdit { _ in _ = await waitForEvent(gate.stream) }
            editor.model.removePauses()
            editor.model.removePauses()
            #expect(editor.model.detectingPauses && editor.hasPendingProjectSave)
            if scenario == .split { _ = try #require(doc.splitAt(2)) }
            if scenario == .force {
                editor.onClose = { closed.continuation.yield() }
                editor.window?.close()
            } else {
                editor.closeIfSaved { saved in
                    if saved { closed.continuation.yield() }
                    closed.continuation.finish()
                }
            }
            gate.continuation.yield()
            try #require(await waitForEvent(closed.stream))
            #expect(!editor.model.detectingPauses && !editor.hasPendingProjectSave)
            let reopened = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
            #expect(reopened == doc.project)
            if scenario == .close {
                #expect(reopened.cuts.count == 1 && editor.model.removedPauses == 1)
            } else {
                #expect(reopened.cuts.isEmpty && editor.model.removedPauses == nil)
                #expect(reopened.clips.count == (scenario == .split ? 2 : 0))
            }
        }
    }

    @Test func forcedCloseCancelsRunningAndQueuedVideoImportsBeforeRelease() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder) { _ in nil }
        try await doc.flushSave()
        let copied = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let closed = AsyncStream<Void>.makeStream()
        let first = folder.appending(path: "first.mp4")
        doc.videoClipImporter = { source, destination in
            #expect(source == first)
            try Data("clip".utf8).write(to: destination)
            copied.continuation.yield()
            _ = await waitForEvent(gate.stream)
            return 3
        }
        editor.onClose = { closed.continuation.yield() }
        editor.importVideoClip(from: first)
        editor.importVideoClip(from: folder.appending(path: "second.mp4"))
        #expect(await waitForEvent(copied.stream))
        editor.window?.close()
        gate.continuation.yield()
        #expect(await waitForEvent(closed.stream))
        #expect(!editor.hasPendingProjectSave && doc.project.clips.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains { $0.hasPrefix("clip-") })
    }

    @Test func suspendedGIFInvalidatesItsReviewAfterAnEditEvenWhenReverted() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let finished = AsyncStream<Void>.makeStream()
        var delivered = false
        let (editor, doc) = window(folder: folder, makeGIF: { _, stillReviewed, _ in
            #expect(stillReviewed())
            started.continuation.yield()
            _ = await waitForEvent(gate.stream)
            delivered = stillReviewed()
            finished.continuation.yield()
            if !delivered { throw CancellationError() }
        }) { _ in nil }
        defer { doc.markExported(); editor.window?.close() }
        editor.makeGIF()
        try #require(await waitForEvent(started.stream))
        let before = doc.project
        doc.project.redactions.append(.init(start: 0, end: 0.5, rect: .init(x: 0, y: 0, width: 0.2, height: 0.2)))
        doc.project = before
        gate.continuation.yield()
        try #require(await waitForEvent(finished.stream))
        #expect(!delivered)
    }

    @Test func closingWithoutHistoryCancelsGIFBeforeAskingForAnExternalCopy() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        var cancelled = false
        let (editor, doc) = window(folder: folder, retainsInHistory: false, makeGIF: { _, _, _ in
            started.continuation.yield()
            _ = await waitForEvent(gate.stream)
            cancelled = Task.isCancelled
        }) { _ in nil }
        defer { editor.window?.close() }
        try await doc.flushSave()
        editor.makeGIF()
        #expect(await waitForEvent(started.stream))
        #expect(try await editor.closeDecision(for: .keep) == .confirmExternalCopy)
        #expect(cancelled && !editor.isMakingGIF)
    }

    @Test func rejectedClipboardWriteDoesNotFlashCopiedOrRetryTheLegacyAction() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder) { _ in nil }
        defer { editor.window?.close() }
        try await doc.flushSave()
        let attempted = AsyncStream<Void>.makeStream()
        editor.copyRecording = { url in
            #expect(url == doc.source)
            attempted.continuation.yield()
            return false
        }
        editor.model.showCopyFeedback(.copied)
        editor.copyMovie()
        #expect(await waitForEvent(attempted.stream))
        #expect(editor.model.copyFeedback == .failed)
    }

    private func arrow(in editor: StudioWindowController, forward: Bool, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let window = try #require(editor.window)
        let characters = String(try #require(UnicodeScalar(forward ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: forward ? 124 : 123
        ))
    }

    @Test func splitKeyExplainsTheBoundaryAndDoesNotSplitOnRepeat() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder) { _ in nil }
        defer { doc.markExported(); editor.window?.close() }
        let number = try #require(editor.window?.windowNumber)
        func key(repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: number,
                context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: repeated, keyCode: 11
            ))
        }
        let command = try key()
        #expect(editor.handleKeyDown(command))
        #expect(editor.model.splitFeedback != nil && !doc.isMultiClip)
        doc.time = 0.5
        let repeated = try key(repeated: true)
        #expect(editor.handleKeyDown(repeated) && !doc.isMultiClip)
        #expect(editor.handleKeyDown(command))
        #expect(editor.model.splitFeedback == nil && doc.project.clips.count == 2)
    }

    @Test func commandNudgesStayOnTheFocusedOccurrenceAcrossRepeatsAndSplits() async throws {
        for split in [false, true] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let mask = StudioProject.RedactionMask(start: 2, end: 6, rect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
            let clips: [StudioProject.TimelineClip] = [
                .init(sourceStart: 0, sourceEnd: split ? 4 : 10),
                .init(sourceStart: split ? 4 : 0, sourceEnd: 10, speed: 2)
            ]
            let (editor, doc) = window(folder: folder, duration: 10, project: .init(redactions: [mask], clips: clips)) { _ in nil }
            defer { doc.markExported(); editor.window?.close() }
            let second = try #require(doc.redactionSpans.last)
            #expect(second.id.clip == clips[1].id)
            doc.selection = .redaction(mask.id)
            editor.model.focusedRedactionSpan = second.id
            editor.seek(toRecordingTime: split ? 2 : second.start)
            let right = try arrow(in: editor, forward: true, modifiers: .command)
            let frame = 1 / Double(doc.project.resolvedFramesPerSecond)
            for index in 1...3 {
                #expect(editor.handleKeyDown(right))
                let edited = try #require(doc.project.redactions.first)
                #expect(abs(edited.start - ((split ? 4 : 2) + Double(index) * 2 * frame)) < 1e-8)
                #expect(abs(doc.time - (second.start + Double(index) * frame)) < 1e-8)
                #expect(editor.model.focusedRedactionSpan == second.id)
            }
            doc.selection = .none
            #expect(!editor.handleKeyDown(right))
            try await doc.flushSave()
        }
    }

    @Test func frameAndArrowCommandsMoveThroughAFreezeInBothDirections() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = StudioProject(freezeFrames: [.init(at: 3, duration: 2)])
        let (editor, doc) = window(folder: folder, duration: 8, project: project) { _ in nil }
        defer { doc.markExported(); editor.window?.close() }
        editor.seek(toRecordingTime: 3)
        #expect(editor.currentMovieTime == 5)
        let frame = 1 / Double(doc.project.resolvedFramesPerSecond)
        for count in 1...3 {
            editor.stepFrame(forward: false)
            #expect(abs(editor.currentMovieTime - (5 - Double(count) * frame)) < 1e-8)
            #expect(doc.time == 3)
        }
        editor.stepFrame(forward: true)
        #expect(abs(editor.currentMovieTime - (5 - 2 * frame)) < 1e-8)
        let left = try arrow(in: editor, forward: false)
        let right = try arrow(in: editor, forward: true, modifiers: .shift)
        editor.seek(toMovieTime: 4)
        #expect(editor.handleKeyDown(left))
        #expect(editor.handleKeyDown(left))
        #expect(abs(editor.currentMovieTime - 3.8) < 1e-8 && doc.time == 3)
        let firstPosition = TransportBar.spokenPosition(of: doc, controller: editor)
        #expect(firstPosition != TransportBar.spokenPosition(of: doc, controller: nil))
        #expect(editor.handleKeyDown(right))
        #expect(abs(editor.currentMovieTime - 4.8) < 1e-8 && doc.time == 3)
        #expect(firstPosition != TransportBar.spokenPosition(of: doc, controller: editor))
        editor.seek(toRecordingTime: 1)
        #expect(editor.currentMovieTime == 1)
        try await doc.flushSave()
    }

    @Test func arrowSeeksReachPastThePrimaryBeforeAndAfterPreviewFailure() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = StudioProject(clips: [
            .init(sourceStart: 0, sourceEnd: 2), .init(mediaAsset: "external.mov", sourceStart: 0, sourceEnd: 10)
        ])
        let (editor, doc) = window(folder: folder, duration: 2, project: project) { _ in nil }
        defer { editor.window?.close() }
        let right = try arrow(in: editor, forward: true, modifiers: .shift)
        editor.seek(toMovieTime: 6)
        #expect(doc.composition == nil && editor.handleKeyDown(right))
        #expect(editor.currentMovieTime == 7)
        doc.previewFailed("Missing preview")
        #expect(editor.handleKeyDown(right) && editor.currentMovieTime == 8)
        editor.seek(toMovieTime: 12)
        #expect(editor.handleKeyDown(right) && editor.currentMovieTime == 12)
        try await doc.flushSave()
    }

    @Test func clipNavigationUsesMovieStartsAndAPausedPlayheadStaysWithinEdits() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clips: [StudioProject.TimelineClip] = [
            .init(sourceStart: 0, sourceEnd: 5),
            .init(sourceStart: 5, sourceEnd: 10, transitionIn: .crossfade, transitionDuration: 0.5)
        ]
        let (editor, doc) = window(folder: folder, duration: 10, project: .init(clips: clips)) { _ in nil }
        defer { doc.markExported(); editor.window?.close() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManagerProvider = { undo }
        let next = try arrow(in: editor, forward: true, modifiers: .option)
        let previous = try arrow(in: editor, forward: false, modifiers: .option)
        #expect(editor.handleKeyDown(next) && doc.selectedClip == clips[0].id)
        #expect(editor.handleKeyDown(next) && doc.selectedClip == clips[1].id)
        #expect(doc.time == 4.5 && editor.model.revealRequest?.time == 4.5)
        editor.mark(start: true)
        #expect(doc.selectedClip == clips[1].id)
        #expect(editor.handleKeyDown(previous) && doc.selectedClip == clips[0].id)
        editor.seek(toMovieTime: 8)
        undo.beginUndoGrouping()
        doc.deleteClip(clips[1].id)
        undo.endUndoGrouping()
        #expect(!doc.isPlaying && doc.time == 5 && editor.currentMovieTime == 5)
        undo.undo()
        #expect(doc.timelineDuration == 9.5 && editor.currentMovieTime == doc.time)
        editor.seek(toMovieTime: 8)
        undo.beginUndoGrouping()
        doc.updateClip(clips[1].id) { $0.speed = 2 }
        undo.endUndoGrouping()
        #expect(doc.time == 7 && editor.currentMovieTime == 7)
        undo.undo()
        #expect(doc.time == 7 && editor.currentMovieTime == 7)
        try await doc.flushSave()
    }

    #if DEBUG
    @Test func keyboardChecksFailClosedAndChooseADistinctHundredth() throws {
        let defaults = StudioWindowController.keyboardCheckDefaults
        #expect(defaults.count == 15 && defaults.values.allSatisfy { !$0 })
        for key in ["timeFieldFocus", "timeFieldSet", "returnCommitsTime", "playheadAXIncrement", "playheadAXMoves",
                    "deleteRemovesChosenZoom", "undoRestoresZoom", "deleteCutsRange", "undoRestoresRange"] {
            #expect(defaults[key] == false)
        }
        let minimum = StudioProject.shortestZoom
        var zoom = StudioProject.Zoom(start: 0, end: minimum, scale: 2, isAutomatic: false)
        #expect(StudioWindowController.debugAlternativeStart(for: zoom) == nil)
        zoom.start = 1.234
        zoom.end = zoom.start + minimum
        let target = try #require(StudioWindowController.debugAlternativeStart(for: zoom))
        #expect(target != StudioTimeInput.format(zoom.start))
        #expect(try #require(StudioTimeInput.parse(target)) < zoom.start)
    }
    #endif

    @Test func aNoHistoryCloseOffersExternalCopiesOrExplicitDiscard() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder, retainsInHistory: false) { $0 }
        defer { doc.markExported(); editor.window?.close(); doc.releasePreview() }
        #expect(editor.requiresExternalCopy)
        let alert = StudioWindowController.externalCopyAlert()
        try #require(alert.buttons.count == 4)
        #expect(alert.buttons[2].hasDestructiveAction && alert.buttons[3].keyEquivalent == "\u{1b}")
        #expect(!alert.informativeText.contains("reopen"))
        #expect(editor.saveCopy(doc.source) != nil && !editor.requiresExternalCopy)
        doc.addRedaction(at: 0)
        #expect(editor.requiresExternalCopy)
        try await doc.flushSave()
    }

    @Test func oldMovieCannotEscapeThroughStudioOrAutomaticCloseBeforeReview() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.mp4")
        var mask = StudioProject.RedactionMask(start: 0.1, end: 0.25, rect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3))
        mask.binding = nil
        let project = StudioProject(redactions: [mask], clips: [
            .init(sourceStart: 0.5, sourceEnd: 1), .init(sourceStart: 0, sourceEnd: 0.5)
        ])
        let doc = StudioDocument(
            source: source, telemetry: StudioTelemetry(width: 160, height: 100, pixelsPerPoint: 1), project: project,
            duration: 1, recordingSize: CGSize(width: 160, height: 100), folder: folder, hasBeenExported: true, background: { _, _ in nil }
        )
        doc.compositionLoader = { _, _ in throw CancellationError() }
        let editor = StudioWindowController(
            document: doc, title: "Review", swatches: [], movie: source,
            actions: .init(
                keep: { _, _ in Issue.record("Export before review"); return source },
                copy: { _ in Issue.record("Copy before review") },
                save: { _ in Issue.record("Save before review"); return source },
                progress: { _ in }, prepareGIF: { Issue.record("GIF before review"); return nil }
            )
        )
        #expect(doc.project.requiresRedactionReview)
        #if DEBUG
        #expect(await editor.debugExport() == nil)
        #endif
        editor.makeGIF()
        #expect(!editor.isMakingGIF)
        #expect(editor.saveCopy(source) == nil)
        let (closed, completion) = AsyncStream<Void>.makeStream()
        editor.closeIfSaved { saved in
            if saved { completion.yield() }
            completion.finish()
        }
        #expect(await waitForEvent(closed))
        #expect(doc.hasUnexportedChanges)
        let saved = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: folder.appending(path: StudioFiles.project)))
        #expect(saved.requiresRedactionReview && saved == doc.project)
    }

    @Test func deleteInAnInspectorControlDoesNotRemoveTheTimelineSelection() async throws {
        final class InspectorSlider: NSSlider {
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) {}
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder) { _ in nil }
        defer { doc.markExported(); editor.window?.close(); doc.releasePreview() }
        let id = try #require(doc.addRedaction(at: 0))
        let window = try #require(editor.window)
        let slider = InspectorSlider()
        window.contentView?.addSubview(slider)
        #expect(window.makeFirstResponder(slider))
        for (code, chars) in [(UInt16(51), "\u{7f}"), (UInt16(117), String(UnicodeScalar(NSDeleteFunctionKey)!))] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                                      windowNumber: window.windowNumber, context: nil, characters: chars,
                                                      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        #expect(doc.project.redactions.map(\.id) == [id] && doc.selectedRedaction == id)
        try await doc.flushSave()
    }

    @Test func deleteWithNothingHoldingTheKeysRemovesWhatIsChosenOnTheTimeline() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (editor, doc) = window(folder: folder) { _ in nil }
        defer { doc.markExported(); editor.window?.close(); doc.releasePreview() }
        let id = try #require(doc.addRedaction(at: 0))
        let window = try #require(editor.window)
        #expect(window.makeFirstResponder(nil) && doc.selectedRedaction == id)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                                                  charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        window.sendEvent(event)
        #expect(doc.project.redactions.isEmpty && doc.selectedRedaction == nil)
        try await doc.flushSave()
    }

    @Test func saveAndSaveAsReportOnlyCompletedExports() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "StudioWindowSaveTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.mp4")
        try Data([1, 2, 3]).write(to: source)
        let saved = folder.appending(path: "saved.mp4")
        var saveResult: URL? = saved
        let (editor, document) = window(folder: folder) { _ in saveResult }
        defer {
            editor.window?.close()
            document.releasePreview()
        }
        var reportedURLs: [URL] = []
        var reportedCurrentness: [Bool] = []
        editor.onSaved = { url, isCurrent in
            reportedURLs.append(url)
            reportedCurrentness.append(isCurrent)
        }

        #expect(editor.saveCopy(source) == saved)
        saveResult = nil
        #expect(editor.saveCopy(source) == nil)
        #expect(reportedURLs == [saved])
        #expect(reportedCurrentness == [true])

        let canceled = await editor.saveCopyAs(from: source, to: nil)
        #expect(canceled == nil)
        #expect(reportedURLs == [saved])
        #expect(reportedCurrentness == [true])

        let destination = folder.appending(path: "saved-as.mp4")
        let copied = await editor.saveCopyAs(from: source, to: destination)
        let copiedURL = try #require(copied?.url)
        #expect(copiedURL == destination)
        #expect(reportedURLs == [saved, destination])
        #expect(reportedCurrentness == [true, true])

        let alias = folder.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let sameFile = await editor.saveCopyAs(from: source, to: alias.appending(path: source.lastPathComponent))
        #expect(sameFile?.url == nil && sameFile?.failure != nil)
        #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
        #expect(reportedURLs == [saved, destination])
        #expect(reportedCurrentness == [true, true])

        let missing = folder.appending(path: "missing.mp4")
        let failed = await editor.saveCopyAs(from: missing, to: folder.appending(path: "failed.mp4"))
        _ = try #require(failed?.failure)
        #expect(reportedURLs == [saved, destination])
        #expect(reportedCurrentness == [true, true])
        try await document.flushSave()
    }

    @Test func saveAsResultAfterProjectRevisionChangeDoesNotMarkTheOldExportCurrent() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "StudioWindowSaveRevisionTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.mp4")
        try Data([1, 2, 3]).write(to: source)
        let destination = folder.appending(path: "saved-as.mp4")
        let (editor, document) = window(folder: folder) { _ in nil }
        defer {
            editor.window?.close()
            document.releasePreview()
        }
        var reportedURLs: [URL] = []
        var reportedCurrentness: [Bool] = []
        editor.onSaved = { url, isCurrent in
            reportedURLs.append(url)
            reportedCurrentness.append(isCurrent)
        }

        let (startedEvents, announceStarted) = AsyncStream<Void>.makeStream()
        let gate = StudioSaveOutcomeGate()
        let saveTask = Task {
            await editor.saveCopyAs(from: source, to: destination) { _, _ in
                announceStarted.yield(())
                return await gate.wait()
            }
        }
        guard await waitForEvent(startedEvents) else {
            await gate.complete(.cancelled)
            _ = await saveTask.value
            #expect(Bool(false), "Save As did not reach the controlled copy")
            return
        }

        var changedProject = document.project
        changedProject.aspect = .square
        document.project = changedProject
        await gate.complete(.saved(destination))
        #expect(await saveTask.value == .saved(destination))
        #expect(reportedURLs == [destination])
        #expect(reportedCurrentness == [false])
        try await document.flushSave()
    }
}
