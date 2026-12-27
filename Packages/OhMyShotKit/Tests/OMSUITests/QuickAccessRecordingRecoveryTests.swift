import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct QuickAccessRecordingRecoveryTests {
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
