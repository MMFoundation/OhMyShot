import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct QuickAccessRecordingRecoveryTests {
    @Test(arguments: [false, true], [false, true])
    func losingThePrimaryDuringUndoNeverDiscardsTheRecordingDraft(detached: Bool, restore: Bool) async throws {
        let undo = CaptureUndoController()
        undo.showsNotice = false
        var releases = 0, warnings = 0
        try await QuickAccessHistoryFixture().withHistory(configure: { actions in
            actions.undo = undo
            actions.keepsHistory = { false }
            actions.moveToTrash = { _ in Issue.record("Deleted a missing recording") }
        }) { cards, history, make in
            cards.showTrashFailure = { _ in warnings += 1 }
            let entry = try history.add(data: Data([1]), fileExtension: "mov", kind: .recording,
                                        pixelWidth: 1, pixelHeight: 1, appName: nil)
            let item = QuickAccessItem(entry, fileURL: history.fileURL(for: entry), thumbnail: make.thumbnail, displayID: 0)
            cards.insertIntoStack(item)
            cards.holdForRecovery(entry.id) { releases += 1 }
            cards.perform(.moveToTrash, on: item, keyed: true)
            if detached { cards.dismissAll() }
            try FileManager.default.removeItem(at: item.fileURL)
            if restore { #expect(!undo.undoLast()) }
            else { undo.finishOnQuit() }
            #expect(cards.isEmpty && !undo.canUndo && releases == 0 && warnings == 1)
        }
    }

    @Test func anExternalSaveAtTheWorkingFileCannotResolveRecovery() async throws {
        let fixture = QuickAccessHistoryFixture()
        try await fixture.withHistory { cards, history, make in
            let capture = try make()
            let alias = history.directory.appending(path: "alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: history.directory)
            let destination = alias.appending(path: capture.fileURL.lastPathComponent)
            cards.markSaved(capture.id, at: capture.fileURL)
            cards.insertIntoStack(capture)
            var releases = 0
            cards.holdForRecovery(capture.id) { releases += 1 }
            cards.markSaved(capture.id, at: destination)
            #expect(releases == 0)
            #expect(cards.item(capture.id)?.validatedSavedURL == nil)
            cards.dismissAll()
        }
    }

    @Test(arguments: [false, true])
    func aReplacedReceiptCannotResolveRecoveryOrTakeOwnership(unsavedScreenshot: Bool) async throws {
        var releases = 0
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.keepsHistory = { false }
            actions.save = { item, _ in
                let url = item.fileURL.deletingLastPathComponent().appending(path: "export.png")
                return await AtomicFileCopy.save(item.fileURL, as: url)
            }
            actions.didSave = { url in
                #expect(throws: Never.self) { try Data([9]).write(to: url, options: .atomic) }
            }
            actions.unsavedCaptureDecision = { _ in .keepOpen }
            actions.recordingDecision = { _ in .keepOpen }
        }) { cards, make in
            let capture = try make()
            cards.insertIntoStack(capture)
            cards.showExportFailure = { _ in }
            if unsavedScreenshot { cards.holdForUnsavedScreenshot(capture.id, copyFailed: true) }
            else { cards.holdForRecovery(capture.id) { releases += 1 } }
            cards.perform(.save, on: capture, keyed: true)
            try await requireEventually { !cards.hasPendingWrites }
            #expect(cards.failure(for: capture.id) != nil && releases == 0)
            #expect(cards.item(capture.id)?.validatedOwnSavedURL == nil)
            #expect(cards.item(capture.id)?.validatedSavedURL == nil)
            cards.dismissAll()
            #expect(!cards.isEmpty && !cards.canQuit())
        }
    }

    @Test func onlyASuccessfulSaveOrExplicitDismissalReleasesTheDraft() async throws {
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.preferences = { QuickAccessPreferences(closeAfter: 10, closesAfterAction: true) }
        }) { cards, make in
            var now: TimeInterval = 0
            cards.clock = { now }
            let first = try make(), second = try make(), ordinary = try make(), trigger = try make()
            for item in [first, second, ordinary, trigger] { cards.insertIntoStack(item) }
            cards.dismiss(trigger.id) // Start countdowns without showing the panel.
            var resolved: [UUID] = []
            cards.holdForRecovery(first.id) { resolved.append(first.id) }
            cards.holdForRecovery(second.id) { resolved.append(second.id) }
            now = 100
            cards.closeDueCards(at: now)
            #expect(cards.heldCaptureIDs(for: .never) == [first.id, second.id])
            #expect(resolved.isEmpty)

            let saved = first.fileURL.deletingLastPathComponent().appending(path: "saved.png")
            try FileManager.default.copyItem(at: first.fileURL, to: saved)
            cards.markSaved(first.id, at: saved, isCurrent: false)
            #expect(resolved.isEmpty)
            cards.markSaved(first.id, at: saved)
            #expect(resolved == [first.id])
            now += 100
            cards.closeDueCards(at: now)
            #expect(cards.heldCaptureIDs(for: .never) == [second.id])
            #expect(FileManager.default.fileExists(atPath: saved.path))
            cards.dismiss(second.id)
            #expect(resolved == [first.id, second.id])
            #expect(cards.heldCaptureIDs(for: .never).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func automaticCloseKeepsLostExportsAndOnlyPromptsAtManualClose(saveFirst: Bool) async throws {
        var asks = 0, writes = 0, draft = false
        try await QuickAccessHistoryFixture().withHistory(configure: { actions in
            actions.preferences = { .init(closeAfter: 5, closeAction: saveFirst ? .saveAndClose : .close) }
            actions.keepsHistory = { false }
            actions.hasRecordingDraft = { _ in draft }
            actions.recordingDecision = { _ in asks += 1; return .keepOpen }
            actions.save = { _, _ in
                writes += 1
                return .failed(.saving(CocoaError(.fileWriteOutOfSpace), into: nil))
            }
        }) { cards, history, make in
            let entry = try history.add(data: Data([1]), fileExtension: "mov", kind: .recording,
                                        pixelWidth: 1, pixelHeight: 1, appName: nil)
            let item = QuickAccessItem(entry, fileURL: history.fileURL(for: entry), thumbnail: make.thumbnail, displayID: 0)
            let saved = history.directory.appending(path: "movie.mov")
            try Data([1]).write(to: saved)
            cards.showExportFailure = { _ in }
            cards.clock = { 0 }
            cards.insertIntoStack(item)
            cards.markSaved(item.id, at: saved)
            #expect(cards.canQuit() && cards.pendingRecordingRevisions.isEmpty)
            let trigger = try make()
            cards.insertIntoStack(trigger)
            cards.dismiss(trigger.id)
            try Data([3]).write(to: saved, options: .atomic)
            cards.closeDueCards(at: 10)
            if saveFirst { try await requireEventually { cards.failure(for: item.id) != nil } }
            #expect(writes == (saveFirst ? 1 : 0) && asks == 0 && !cards.isEmpty)
            cards.dismissAll()
            #expect(!cards.canQuit() && !cards.isEmpty && asks == 2)
            draft = true
            #expect(cards.canQuit() && asks == 2)
        }
    }

    @Test(arguments: [false, true])
    func closeAndSaveOnlyResolvesCurrentRecordingOnSuccess(changeRevision: Bool) async throws {
        var step = 0, resolved = 0
        var save: ((QuickAccessItem) throws -> SaveOutcome)?
        try await QuickAccessHistoryFixture().withHistory(configure: { actions in
            actions.keepsHistory = { false }
            actions.recordingDecision = { _ in .save }
            actions.save = { item, _ in
                step += 1
                if step == 1 { return .cancelled }
                return (try? save?(item)) ?? .cancelled
            }
        }) { cards, history, make in
            let entry = try history.add(data: Data([1]), fileExtension: "mov", kind: .recording,
                                        pixelWidth: 1, pixelHeight: 1, appName: nil)
            let item = QuickAccessItem(entry, fileURL: history.fileURL(for: entry), thumbnail: make.thumbnail, displayID: 0)
            cards.insertIntoStack(item)
            cards.holdForRecovery(item.id) { resolved += 1 }
            cards.dismiss(item.id)
            try await requireEventually { step == 1 }
            #expect(resolved == 0 && !cards.isEmpty)
            save = { _ in
                let saved = history.directory.appending(path: "saved.mov")
                try Data([1]).write(to: saved)
                if changeRevision {
                    let edited = history.directory.appending(path: "edited.mov")
                    try Data([9]).write(to: edited)
                    try history.replaceRecording(of: entry, withFileAt: edited, pixelWidth: 2, pixelHeight: 2, duration: 2)
                }
                return .saved(saved)
            }
            cards.dismissAll()
            try await requireEventually { step == 2 }
            #expect(cards.isEmpty == !changeRevision && resolved == (changeRevision ? 0 : 1))
        }
    }

    @Test func trashUndoAndShutdownLeaveUnsavedRecoveryAvailable() async throws {
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.preferences = { QuickAccessPreferences(closeAfter: 10) }
        }) { cards, make in
            cards.clock = { 0 }
            let item = try make()
            cards.insertIntoStack(item)
            var resolved = 0
            cards.holdForRecovery(item.id) { resolved += 1 }
            cards.perform(.moveToTrash, on: item, keyed: false)
            #expect(cards.undoTrash(item.id))
            cards.closeDueCards(at: 100)
            cards.finishTrashingNow()
            #expect(cards.item(item.id) != nil)
            #expect(resolved == 0)

            cards.perform(.moveToTrash, on: item, keyed: false)
            cards.finishTrashingNow()
            #expect(resolved == 1)
            #expect(cards.item(item.id) == nil)
        }
    }
}
