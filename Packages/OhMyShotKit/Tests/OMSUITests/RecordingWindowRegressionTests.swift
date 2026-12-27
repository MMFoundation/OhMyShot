import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// No window is ordered on screen. Copy and export use in-memory callbacks or disposable fixtures.
@MainActor
@Suite(.serialized)
struct RecordingWindowRegressionTests {
    private func controller(
        file: URL = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4"),
        mode: RecordingWindowController.Mode = .recordingEditor,
        configure: (inout RecordingWindowController.Actions) -> Void = { _ in }
    ) -> RecordingWindowController {
        var actions = RecordingWindowController.Actions(
            keep: { _ in file }, revert: { file }, makeGIF: { _ in }, save: { _ in nil }, copy: { _ in }
        )
        configure(&actions)
        return RecordingWindowController(
            fileURL: file, title: "Test", pixelWidth: 640, pixelHeight: 480, pixelsPerPoint: nil,
            hasOriginal: false, mode: mode, actions: actions
        )
    }

    private func model(of controller: RecordingWindowController) throws -> RecordingWindowModel {
        let host = try #require(controller.window?.contentViewController as? NSHostingController<RecordingWindowView>)
        return host.rootView.model
    }

    @Test func trimHandlesKeepTheGrabOffsetWhileScrubbingRemainsAbsolute() throws {
        let range = RecordingTrimRange(start: 120, end: 480, duration: 600)
        // 12-point handles border a 600-point track, so the time boundaries are at x=132 and x=492.
        for x: CGFloat in [120, 126, 132, 492, 498, 504] {
            let drag = RecordingTrimBar.DragKind(at: x, startX: 132, endX: 492, range: range)
            let click = drag.moved(range, translation: 0, location: x, trackWidth: 600)
            #expect(click.range == range)
            let moved = drag.moved(range, translation: 15, location: x + 15, trackWidth: 600)
            let updated = try #require(moved.range)
            #expect(updated.start == (x <= 132 ? 135 : 120))
            #expect(updated.end == (x <= 132 ? 480 : 495))
            #expect(moved.time == (x <= 132 ? 135 : 495))
            let returned = drag.moved(updated, translation: 0, location: x, trackWidth: 600)
            #expect(returned.range == range)
        }
        let scrub = RecordingTrimBar.DragKind(at: 300, startX: 132, endX: 492, range: range)
        let result = scrub.moved(range, translation: 12, location: 312, trackWidth: 600)
        #expect(result.range == nil && result.time == 300)
    }

    @Test(arguments: [false, true])
    func trimIsFrozenDuringKeepAndSurvivesCancellation(cancel: Bool) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        var captured: RecordingEdit?
        let window = controller(file: file) { actions in
            actions.keep = { edit, _ in
                captured = edit
                for await _ in gate {}
                try Task.checkCancellation()
                return file
            }
        }
        defer { window.discardEditsAndClose() }
        let model = try model(of: window)
        var copies = 0
        window.writeRecordingToClipboard = { _ in copies += 1; return false }
        window.beginTrimming()
        let initial = RecordingTrimRange(start: 1, end: 7, duration: 10)
        window.updateTrimRange(initial)
        window.copyRecording()
        try await requireEventually { captured != nil }
        #expect(captured?.timeRange == initial.cmTimeRange)
        #expect(model.isTrimming && model.busy != nil && window.isObservingPlayback)
        window.updateTrimRange(RecordingTrimRange(start: 3, end: 4, duration: 10))
        window.updateTrimRange(RecordingTrimRange(end: 10, duration: 10))
        window.setScale(0.5)
        window.setAdjustments(.init(filter: .mono))
        #expect(window.edit == captured)
        if cancel { window.cancelBusy() }
        release.finish()
        try await requireEventually { model.busy == nil }
        #expect(copies == (cancel ? 0 : 1))
        #expect(!model.copied)
        #expect(window.isObservingPlayback == cancel)
        #expect(model.isTrimming == cancel)
        #expect(window.edit.timeRange == (cancel ? initial.cmTimeRange : nil))
        if cancel {
            let changed = RecordingTrimRange(start: 2, end: 6, duration: 10)
            window.updateTrimRange(changed)
            #expect(window.edit.timeRange == changed.cmTimeRange)
        }
    }

    @Test func failedCloseLeavesEditsAndStopsOnlyUnneededObservers() async throws {
        let window = controller { actions in
            actions.keep = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        defer { window.discardEditsAndClose() }
        let model = try model(of: window)
        window.confirmDiscard = { _, _ in false }
        window.beginTrimming()
        window.updateTrimRange(.init(start: 2, end: 5, duration: 9))
        let pending = window.edit
        var closed: Bool?
        window.closeIfSaved { closed = $0 }
        try await requireEventually { closed != nil }
        #expect(closed == false && window.edit == pending)
        #expect(!model.isTrimming && !window.isObservingPlayback)

        window.toggleInspector()
        window.beginTrimming()
        window.revert()
        try await requireEventually { !model.isTrimming }
        #expect(window.edit.isNone && window.isObservingPlayback)
        window.toggleColorAdjustments()
        #expect(!window.isObservingPlayback)
        window.beginTrimming()
        window.contentChanged(to: window.fileURL)
        #expect(!window.isObservingPlayback)
        window.setInspectorVisible(false)
        window.toggleColorAdjustments()
        window.discardEditsAndClose()
        #expect(!window.isObservingPlayback && model.filterThumbnails.isEmpty)
    }

    @Test func adjustedExportRejectsTheOriginalAndItsFolderAliasBeforeRendering() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "movie.mp4")
        let alias = folder.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        try Data([1, 2]).write(to: source)
        var rendered: [URL] = []
        let player = controller(file: source, mode: .player) { actions in
            actions.exportCopy = { edit, destination, _ in
                #expect(edit.adjustments.filter == .noir)
                rendered.append(destination)
                try Data([3, 4]).write(to: destination)
            }
        }
        defer { player.discardEditsAndClose() }
        let model = try model(of: player)
        let copy = folder.appending(path: "copy.mp4")
        #expect(try !player.exportPlayerCopy(to: copy))
        player.setAdjustments(.init(filter: .noir))
        for destination in [source, alias.appending(path: source.lastPathComponent)] {
            let failure = try #require(throws: (any Error).self) { _ = try player.exportPlayerCopy(to: destination) }
            #expect((failure as NSError).code == CocoaError.Code.fileWriteFileExists.rawValue)
        }
        #expect(rendered.isEmpty && model.busy == nil)
        #expect(try player.exportPlayerCopy(to: copy))
        #expect(model.busy != nil && !player.isMakingGIF)
        try await requireEventually { model.busy == nil }
        #expect(rendered == [copy] && model.saved)
        #expect(try Data(contentsOf: source) == Data([1, 2]))
        #expect(try Data(contentsOf: copy) == Data([3, 4]))
    }

    @Test(arguments: [false, true])
    func playerCloseWaitsForOrdinarySaveAs(success: Bool) async throws {
        let player = controller(mode: .player)
        defer { player.discardEditsAndClose() }
        let destination = player.fileURL.deletingPathExtension().appendingPathExtension("mov")
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var started = false, finished = false
        let copy = Task {
            await player.saveCopyAs(from: player.fileURL, to: destination) { _, target in
                started = true
                for await _ in gate {}
                finished = true
                return success ? .saved(target) : .cancelled
            }
        }
        try await requireEventually { started }
        var closed: Bool?
        player.closeIfSaved {
            #expect(finished)
            closed = $0
        }
        release.finish()
        let outcome = await copy.value
        try await requireEventually { closed != nil }
        #expect(closed == success)
        #expect(outcome?.url == (success ? destination : nil))
    }

    @Test(arguments: [false, true])
    func closeCancelsAndAwaitsBothKindsOfExport(gif: Bool) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var started = false, cancelled = false
        func run(_ progress: @Sendable (Double) -> Void) async throws {
            started = true
            progress(0.25)
            for await _ in gate {}
            cancelled = Task.isCancelled
            try Task.checkCancellation()
        }
        let window = controller(mode: gif ? .recordingEditor : .player) { actions in
            actions.makeGIF = { _, progress in try await run(progress) }
            actions.exportCopy = { _, _, progress in try await run(progress) }
        }
        let model = try model(of: window)
        if gif {
            window.makeGIF()
        } else {
            window.setAdjustments(.init(filter: .mono))
            try #require(try window.exportPlayerCopy(to: window.fileURL.appendingPathExtension("mov")))
        }
        try await requireEventually { started && model.progress == 0.25 }
        #expect(window.isMakingGIF == gif && model.canCancelBusy)
        var closed: Bool?
        window.closeIfSaved {
            #expect(cancelled)
            closed = $0
        }
        try await requireEventually { closed != nil }
        #expect(closed == true && !window.isMakingGIF)
        #expect(model.busy == nil && model.progress == nil && !model.canCancelBusy && !model.saved)
    }

    @Test func playerCopyUsesTheResultAndClearsPriorSuccessOnRejection() throws {
        var fallback = 0
        let player = controller(mode: .player) { actions in actions.copy = { _ in fallback += 1 } }
        defer { player.discardEditsAndClose() }
        let model = try model(of: player)
        var writes: [URL] = []
        player.writeRecordingToClipboard = { url in
            writes.append(url)
            return writes.count == 1
        }
        player.copyRecording()
        #expect(model.copied)
        player.copyRecording()
        #expect(!model.copied && writes == [player.fileURL, player.fileURL])
        #expect(fallback == 0)
        player.writeRecordingToClipboard = nil
        player.copyRecording()
        #expect(fallback == 1 && model.copied)
    }

    @Test func inspectorDistinguishesActiveInfoAndStoredAdjustmentDefaults() {
        let model = RecordingWindowModel()
        let show = model.inspectorCommandTitle
        #expect(!model.showsInfo && !model.canRestoreAdjustments)
        model.showsInspector = true
        let hide = model.inspectorCommandTitle
        #expect(model.showsInfo && show != hide)
        model.inspectorTab = .adjust
        #expect(!model.showsInfo && model.inspectorCommandTitle == show)
        for value in [MediaColorAdjustments(filter: .noir, filterStrength: 0), MediaColorAdjustments(brightness: 75)] {
            model.adjustments = value
            #expect(model.canRestoreAdjustments && !model.isEdited)
        }
        model.adjustments = .identity
        #expect(!model.canRestoreAdjustments)
        model.isGIF = true
        #expect(model.showsInfo && model.inspectorCommandTitle == hide)
        model.showsInspector = false
        #expect(!model.showsInfo && model.inspectorCommandTitle == show)
    }

    @Test func inspectorRestoresOnlyItsActualWidthAndAutomaticMovement() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for width: CGFloat in [860, 1300, 1440] {
            let frame = CGRect(x: 1440 - width, y: 150, width: width, height: 500)
            let expansion = RecordingWindowController.InspectorExpansion(frame: frame, screen: screen, minimumWidth: 1050)
            #expect(expansion.expanded.width == min(1440, width + 290))
            #expect(expansion.expanded.maxX == 1440)
            #expect(expansion.collapsed(from: expansion.expanded, minimumWidth: 760) == frame)
            var moved = expansion.expanded.offsetBy(dx: 30, dy: 20)
            moved.size.width -= 50
            moved.size.height += 10
            let collapsed = expansion.collapsed(from: moved, minimumWidth: 760)
            #expect(collapsed.origin == moved.origin)
            #expect(collapsed.width == width - 50 && collapsed.height == moved.height)
        }
    }

    @Test func cancelledThumbnailRequestDoesNotProduceFilters() async throws {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let request = Task { await MediaColorAdjustments.loadFilterThumbnails(from: image) }
        request.cancel()
        #expect(await request.value.isEmpty)
    }
}
