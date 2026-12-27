import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct QuickAccessTransactionTests {
    private let fixture = QuickAccessHistoryFixture()

    enum Commit: CaseIterable {
        case immediate, timer, quit, dismissAll
    }

    @Test(arguments: Commit.allCases, [false, true])
    func removalUsesTheRequestedModeForBothFiles(commit: Commit, immediately: Bool) async throws {
        var preferences = QuickAccessPreferences(deletesImmediately: immediately, undoTime: commit == .immediate ? 0 : 5)
        var removals: [(UUID, Bool, URL?)] = []
        try await fixture(configure: { actions in
            actions.preferences = { preferences }
            actions.moveToTrash = { removals.append(($0.id, false, $0.validatedOwnSavedURL)) }
            actions.deleteImmediately = { removals.append(($0.id, true, $0.validatedOwnSavedURL)) }
            if commit == .immediate { actions.sharing.cancel = { _ in preferences.deletesImmediately.toggle() } }
        }) { cards, make in
            let first = try make(), second = try make()
            let copy = first.fileURL.deletingLastPathComponent().appending(path: "export.png")
            try FileManager.default.copyItem(at: first.fileURL, to: copy)
            cards.waitUnderUndo = { _ in }
            cards.insertIntoStack(first)
            cards.markSaved(first.id, at: copy, byCard: true)
            // Even an old command snapshot must resolve the current owned file.
            cards.perform(.moveToTrash, on: first, keyed: false)
            preferences.deletesImmediately.toggle()
            if commit != .immediate { #expect(removals.isEmpty) }
            switch commit {
            case .immediate: break
            case .timer:
                let sender = try #require(cards.trashing.first?.sender)
                await sender.value
            case .quit, .dismissAll:
                cards.insertIntoStack(second)
                cards.perform(.moveToTrash, on: second, keyed: false)
                preferences.deletesImmediately.toggle()
                if commit == .quit { cards.finishTrashingNow() } else { cards.dismissAll() }
                #expect(removals.last?.0 == second.id)
                #expect(removals.last?.1 == !immediately)
            }
            #expect(cards.isEmpty && cards.trashing.isEmpty)
            #expect(removals.count == (commit == .quit || commit == .dismissAll ? 2 : 1))
            #expect(removals.first?.0 == first.id)
            #expect(removals.first?.1 == immediately)
            #expect(removals.first?.2 == copy)
            #expect(FileManager.default.fileExists(atPath: copy.path))
        }
    }

    @Test func missingPermanentRemovalHandlerFallsBackToTrash() async throws {
        var trashed: UUID?
        try await fixture(configure: { actions in
            actions.preferences = { QuickAccessPreferences(deletesImmediately: true) }
            actions.moveToTrash = { trashed = $0.id }
        }) { cards, make in
            let item = try make()
            cards.insertIntoStack(item)
            cards.perform(.moveToTrash, on: item, keyed: false)
            #expect(cards.trashing.first?.immediately == false)
            cards.finishTrashingNow()
            #expect(trashed == item.id)
        }
    }

    @Test func undoCancelsRemovalAndFailureUsesOriginalWording() async throws {
        var preferences = QuickAccessPreferences(deletesImmediately: true)
        var deleted = 0
        try await fixture(configure: { actions in
            actions.preferences = { preferences }
            actions.moveToTrash = { _ in Issue.record("Unexpected Trash request") }
            actions.deleteImmediately = { _ in
                deleted += 1
                throw CocoaError(.fileWriteNoPermission)
            }
        }) { cards, make in
            let item = try make()
            var notices: [String] = []
            cards.showTrashFailure = { notices.append($0) }
            cards.insertIntoStack(item)
            cards.perform(.moveToTrash, on: item, keyed: false)
            let cancelled = try #require(cards.trashing.first?.sender)
            #expect(cards.undoTrash(item.id))
            await cancelled.value
            #expect(deleted == 0)
            cards.perform(.moveToTrash, on: item, keyed: false)
            preferences.deletesImmediately = false
            cards.finishTrashingNow()
            #expect(deleted == 1 && cards.item(item.id) != nil)
            #expect(notices == [CaptureDeletionWording(immediately: true).failed])
        }
    }

    @Test(arguments: [0, 5])
    func trashLeavesAnExportEditedInPlaceWithTheSameDateAndSize(undoTime: Int) async throws {
        var removed: QuickAccessItem?
        try await fixture(configure: { actions in
            actions.preferences = { QuickAccessPreferences(deletesImmediately: true, undoTime: undoTime) }
            actions.deleteImmediately = { removed = $0 }
        }) { cards, make in
            let item = try make()
            let file = item.fileURL.deletingLastPathComponent().appending(path: "export.png")
            let date = Date(timeIntervalSince1970: 1_600_000_000)
            try Data([1]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            cards.insertIntoStack(item)
            cards.markSaved(item.id, at: file, byCard: true)
            #expect(cards.item(item.id)?.validatedOwnSavedURL == file)
            if undoTime > 0 { cards.perform(.moveToTrash, on: item, keyed: false) }
            let writer = try FileHandle(forWritingTo: file)
            try writer.write(contentsOf: Data([2]))
            try writer.close()
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            if undoTime == 0 { cards.perform(.moveToTrash, on: item, keyed: false) }
            else { cards.finishTrashingNow() }
            let capture = try #require(removed)
            #expect(capture.id == item.id)
            #expect(capture.validatedOwnSavedURL == nil && capture.validatedSavedURL == nil)
            #expect(try Data(contentsOf: file) == Data([2]))
        }
    }

    @Test(arguments: [0, 5], [false, true])
    func pointerTrashUsesFreshOwnershipAfterSaveAs(undoTime: Int, externalOverwrite: Bool) async throws {
        var preferences = QuickAccessPreferences(closeAfter: 60, closesAfterAction: false, undoTime: undoTime)
        var received: QuickAccessItem?
        try await fixture(configure: { actions in
            actions.preferences = { preferences }
            actions.saveAs = { .saved($0.fileURL.deletingLastPathComponent().appending(path: "b.png")) }
            actions.moveToTrash = { received = $0 }
            actions.deleteImmediately = { _ in Issue.record("Unexpected permanent deletion") }
        }) { cards, make in
            let item = try make()
            let folder = item.fileURL.deletingLastPathComponent()
            let first = folder.appending(path: "a.png"), second = folder.appending(path: "b.png")
            try Data([1]).write(to: first)
            try Data([2]).write(to: second)
            cards.insertIntoStack(item)
            cards.markSaved(item.id, at: first, byCard: true)
            cards.preferencesChanged() // Lay out the stack without ordering its panel on screen.
            let card = try #require(cards.stack?.subviews.compactMap { $0 as? CaptureCardView }.first)
            #expect(card.item.validatedOwnSavedURL == first)
            card.onCommand?(.saveAs)
            try await requireEventually { cards.item(item.id)?.validatedSavedURL == second }
            #expect(card.item.validatedOwnSavedURL == second)
            if externalOverwrite {
                try Data([3]).write(to: second, options: .atomic)
                cards.markSaved(item.id, at: second)
                #expect(card.item.validatedOwnSavedURL == nil)
            }
            card.setHovering(true)
            #expect(card.isCountdownRingVisible)
            card.onCommand?(.moveToTrash)
            if undoTime > 0 {
                #expect(!card.isCountdownRingVisible)
                preferences.deletesImmediately = true
                cards.preferencesChanged()
                #expect(card.notice == CaptureDeletionWording(immediately: false).done)
                let recreated = CaptureCardView(item: item, size: .medium)
                cards.restoreCardPresentation(recreated, for: item)
                #expect(recreated.notice == card.notice && !recreated.isCountdownRingVisible)
                #expect(cards.undoTrash(item.id))
                #expect(card.isCountdownRingVisible && card.deletesImmediately)
                preferences.deletesImmediately = false
                cards.preferencesChanged()
                card.onCommand?(.moveToTrash)
                cards.finishTrashingNow()
            }
            #expect(received?.id == item.id)
            #expect(received?.validatedOwnSavedURL == (externalOverwrite ? nil : second))
            #expect(received?.validatedSavedURL == second)
        }
    }

    @Test(arguments: [-1, 1], [false, true])
    func deniedPreviewCannotStealSelection(direction: Int, overflow: Bool) async throws {
        var allowed = false
        try await fixture(configure: { actions in
            actions.canPreview = { _ in allowed }
        }) { cards, make in
            let older = try make(), newer = try make()
            cards.maximumCards = overflow ? 1 : 2
            cards.insertIntoStack(older)
            cards.insertIntoStack(newer)
            cards.preferencesChanged()
            let origin = direction < 0 ? newer : older
            let target = direction < 0 ? older : newer
            cards.select(origin.id)
            let preview = try #require(cards.stack?.quickLook)
            let before = cards.visibleItems.map(\.id)
            #expect(cards.beginStackQuickLookFocusReturn(for: origin.id))
            let session = preview.beginPresentation(for: origin.fileURL)
            preview.finishPresentation(for: session, isVisible: true)
            #expect(preview.onMove?(direction) == nil)
            #expect(preview.url == origin.fileURL && cards.selectedID == origin.id)
            #expect(cards.visibleItems.map(\.id) == before)
            allowed = true
            #expect(preview.onMove?(direction) == target.fileURL)
            #expect(cards.selectedID == target.id)
            #expect(cards.visibleItems.contains { $0.id == target.id })
            preview.detach()
        }
    }

    @Test(arguments: [false, true], [false, true])
    func preEditSaveCannotReplaceEditedBytes(automatic: Bool, retryBeforeFirstCompletes: Bool) async throws {
        var attempts = 0
        var firstReturned = false
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var closed: QuickAccessItem?
        try await fixture.withHistory(configure: { actions in
            actions.preferences = {
                QuickAccessPreferences(closeAfter: 60, closeAction: .saveAndClose, closesAfterAction: !retryBeforeFirstCompletes)
            }
            actions.closed = { closed = $0 }
            actions.reveal = { _ in Issue.record("Revealed an outdated save") }
            actions.save = { item, asks in
                attempts += 1
                let first = attempts == 1
                #expect(asks == (!first || !automatic))
                let output = item.fileURL.deletingLastPathComponent().appending(path: first ? "before.png" : "after.png")
                let result = await AtomicFileCopy.save(item.fileURL, as: output)
                if first {
                    for await _ in gate {}
                    firstReturned = true
                }
                return result
            }
        }) { cards, history, make in
            let item = try make(pixelValue: 1)
            let original = try #require(history.item(id: item.id))
            let output = item.fileURL.deletingLastPathComponent().appending(path: "before.png")
            cards.insertIntoStack(item)
            if automatic {
                let trigger = try make()
                cards.insertIntoStack(trigger)
                cards.remove(trigger.id)
                cards.closeDueCards(at: .greatestFiniteMagnitude)
            } else {
                cards.perform(.save, on: item, keyed: true)
            }
            try await requireEventually { FileManager.default.fileExists(atPath: output.path) }
            let latest = try history.replacePicture(of: original, with: Data([2]), pixelWidth: 1, pixelHeight: 1)
            await cards.pictureChanged(latest, savedCopyIsStale: true) { make.thumbnail }?.value
            if !retryBeforeFirstCompletes {
                release.finish()
                try await requireEventually { cards.item(item.id)?.validatedOwnSavedURL == output }
            }
            #expect(closed == nil && cards.item(item.id)?.savedURL == nil)
            #expect(try Data(contentsOf: output) == Data([1]))
            cards.perform(.save, on: item, keyed: true)
            if retryBeforeFirstCompletes {
                try await requireEventually { cards.item(item.id)?.validatedSavedURL != nil }
                release.finish()
                try await requireEventually { firstReturned }
            } else {
                try await requireEventually { closed != nil }
            }
            let latestCard = try #require(closed ?? cards.item(item.id))
            let saved = try #require(latestCard.validatedSavedURL)
            #expect(latestCard.validatedOwnSavedURL == saved)
            #expect(attempts == 2)
            #expect(try Data(contentsOf: saved) == Data([2]))
        }
    }

    @Test func quietSaveCannotReleaseACopyStillReadingTheSource() async throws {
        let (saving, finishSave) = AsyncStream<Void>.makeStream()
        let (copying, finishCopy) = AsyncStream<Void>.makeStream()
        defer { finishSave.finish(); finishCopy.finish() }
        var saveStarted = false, copyStarted = false, copied = false
        try await fixture(configure: { actions in
            actions.preferences = { QuickAccessPreferences(closeAfter: 60, closeAction: .saveAndClose, closesAfterAction: false) }
            actions.save = { item, _ in
                saveStarted = true
                for await _ in saving {}
                return await AtomicFileCopy.save(item.fileURL, as: item.fileURL.deletingLastPathComponent().appending(path: "export.png"))
            }
            actions.copy = { item in
                copyStarted = true
                for await _ in copying {}
                copied = FileManager.default.fileExists(atPath: item.fileURL.path)
                return copied
            }
        }) { cards, make in
            let item = try make(), trigger = try make()
            cards.insertIntoStack(item)
            cards.insertIntoStack(trigger)
            cards.remove(trigger.id)
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            try await requireEventually { saveStarted }
            cards.copyLatest()
            try await requireEventually { copyStarted }
            finishSave.finish()
            try await requireEventually { cards.item(item.id)?.validatedSavedURL != nil }
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            #expect(cards.heldCaptureIDs(for: .never) == [item.id])
            finishCopy.finish()
            try await requireEventually { copied }
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            #expect(cards.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func expiredSaveCannotReleaseOrKeepARestoredCard(succeeds: Bool) async throws {
        var preferences = QuickAccessPreferences(closeAfter: 60, closeAction: .saveAndClose)
        let (saving, finishSave) = AsyncStream<Void>.makeStream()
        let (copying, finishCopy) = AsyncStream<Void>.makeStream()
        defer { finishSave.finish(); finishCopy.finish() }
        var saveStarted = false, saveReturned = false, copyStarted = false, copyReturned = false
        try await fixture(configure: { actions in
            actions.preferences = { preferences }
            actions.closed = { _ in }
            actions.save = { item, _ in
                saveStarted = true
                for await _ in saving {}
                defer { saveReturned = true }
                if !succeeds { return .failed(.init(cause: .diskFull, summary: "Full", detail: "Full")) }
                return await AtomicFileCopy.save(item.fileURL, as: item.fileURL.deletingLastPathComponent().appending(path: "old.png"))
            }
            actions.copy = { _ in
                copyStarted = true
                for await _ in copying {}
                copyReturned = true
                return false
            }
        }) { cards, make in
            let item = try make()
            cards.showExportFailure = { _ in Issue.record("A stale failure was reported on the new card") }
            cards.insertIntoStack(item)
            cards.preferencesChanged()
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            try await requireEventually { saveStarted }
            cards.dismiss(item.id)
            preferences.closeAction = .close
            cards.insertIntoStack(item)
            cards.preferencesChanged()
            cards.copyLatest()
            try await requireEventually { copyStarted }
            finishSave.finish()
            try await requireEventually { saveReturned }
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            #expect(cards.item(item.id) != nil && cards.failure(for: item.id) == nil)
            finishCopy.finish()
            try await requireEventually { copyReturned }
            cards.closeDueCards(at: .greatestFiniteMagnitude)
            #expect(cards.isEmpty)
        }
    }
}
