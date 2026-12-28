import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct QuickAccessTransactionTests {
    private let fixture = QuickAccessHistoryFixture()

    enum ClosingChange: CaseIterable { case none, queuedPrimary, savedPrimary, export, exportThenCancel }

    @Test(arguments: ClosingChange.allCases, [false, true])
    func savingOnCloseRevalidatesEveryInputAndReceipt(change: ClosingChange, quitting: Bool) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var writes = [UUID]()
        var receipts = [URL]()
        let pauseAt = change == .queuedPrimary ? 1 : 2
        try await fixture(configure: { actions in
            actions.keepsHistory = { false }
            actions.preferences = { .init(closeAfter: 5, closeAction: .close) }
            actions.unsavedCaptureDecision = { _ in .save }
            actions.save = { item, asks in
                #expect(asks)
                writes.append(item.id)
                if writes.count == pauseAt { for await _ in gate {} }
                if change == .exportThenCancel && writes.count == 2 { return .cancelled }
                let url = item.fileURL.deletingLastPathComponent().appending(path: "\(item.id)-copy.png")
                return await AtomicFileCopy.save(item.fileURL, as: url)
            }
            actions.didSave = { receipts.append($0) }
        }) { cards, make in
            cards.clock = { 0 }
            cards.showExportFailure = { _ in }
            let first = try make(pixelValue: 1), second = try make(pixelValue: 2)
            for item in [first, second] {
                cards.insertIntoStack(item)
                cards.holdForUnsavedScreenshot(item.id, copyFailed: true)
            }
            if quitting { #expect(!cards.canQuit()) }
            else { cards.dismissAll() }
            try await requireEventually { writes.count == pauseAt }
            #expect(cards.hasPendingWrites && !cards.canQuit())
            switch change {
            case .none: break
            case .queuedPrimary: try Data([9]).write(to: second.fileURL, options: .atomic)
            case .savedPrimary: try Data([9]).write(to: first.fileURL, options: .atomic)
            case .export, .exportThenCancel:
                let receipt = try #require(receipts.first)
                try Data([9]).write(to: receipt, options: .atomic)
            }
            release.finish()
            try await requireEventually { !cards.hasPendingWrites }
            if change == .none {
                #expect(cards.isEmpty == !quitting)
                #expect(cards.pendingScreenshotRevisions.isEmpty && cards.canQuit())
                try #require(receipts.count == 2)
                #expect(try Data(contentsOf: receipts[0]) == Data([1]))
                #expect(try Data(contentsOf: receipts[1]) == Data([2]))
                return
            }
            #expect(cards.itemIDs == [first.id, second.id])
            let failed = change == .queuedPrimary ? second : first
            #expect(cards.item(failed.id)?.validatedSavedURL == nil && cards.failure(for: failed.id) != nil)
            #expect(cards.pendingScreenshotRevisions[failed.id] == failed.contentRevision)
            if change == .queuedPrimary {
                #expect(writes == [first.id] && receipts.count == 1)
                #expect(try Data(contentsOf: second.fileURL) == Data([9]))
            } else if change == .exportThenCancel {
                #expect(cards.pendingScreenshotRevisions.count == 2)
            }
            cards.closeDueCards(at: 10)
            #expect(cards.item(failed.id) != nil && FileManager.default.fileExists(atPath: failed.fileURL.path))
        }
    }

    @Test(arguments: [false, true])
    func discardDoesNotApproveAReplacementDuringAnyQuitPrompt(quitting: Bool) async throws {
        var replace: URL?
        try await fixture(configure: { actions in
            actions.keepsHistory = { false }
            actions.unsavedCaptureDecision = { _ in
                if let replace { #expect(throws: Never.self) { try Data([2]).write(to: replace, options: .atomic) } }
                return .discard
            }
        }) { cards, make in
            let item = try make(pixelValue: 1)
            cards.insertIntoStack(item)
            cards.holdForUnsavedScreenshot(item.id, copyFailed: true)
            replace = item.fileURL
            if quitting { #expect(!cards.canQuit()) }
            else { cards.dismissAll() }
            #expect(cards.item(item.id) != nil)
            #expect(try Data(contentsOf: item.fileURL) == Data([2]))
            replace = nil
            #expect(cards.canQuit() && !cards.hasChangedQuitFiles)
            try Data([3]).write(to: item.fileURL, options: .atomic)
            #expect(cards.hasChangedQuitFiles)
            #expect(cards.canQuit() && !cards.hasChangedQuitFiles)
        }
    }

    @Test(arguments: [CardCommand.save, .saveAs])
    func manualSaveProtectsOnlyItsCardUntilTheWriteFinishes(command: CardCommand) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var started = false
        var receipts = [URL]()
        func write(_ item: QuickAccessItem) async -> SaveOutcome {
            started = true
            for await _ in gate {}
            let url = item.fileURL.deletingLastPathComponent().appending(path: "export.png")
            return await AtomicFileCopy.save(item.fileURL, as: url)
        }
        try await fixture(configure: { actions in
            actions.keepsHistory = { false }
            actions.preferences = { .init(closesAfterAction: false) }
            actions.save = { item, asks in
                #expect(asks && command == .save)
                return await write(item)
            }
            actions.saveAs = { item in
                #expect(command == .saveAs)
                return await write(item)
            }
            actions.didSave = { receipts.append($0) }
        }) { cards, make in
            let item = try make(pixelValue: 7), other = try make()
            cards.insertIntoStack(other)
            cards.insertIntoStack(item)
            cards.perform(command, on: item, keyed: true)
            cards.dismissLatest()
            cards.dismiss(other.id)
            #expect(cards.itemIDs == [item.id])
            try await requireEventually { started }
            cards.perform(.close, on: item, keyed: false)
            cards.dismissAll()
            #expect(cards.heldCaptureIDs(for: .never) == [item.id])
            #expect(try Data(contentsOf: item.fileURL) == Data([7]))
            release.finish()
            try await requireEventually { !cards.hasPendingWrites }
            let saved = try #require(cards.item(item.id)?.validatedSavedURL)
            #expect(receipts == [saved])
            cards.dismiss(item.id)
            #expect(cards.isEmpty && !FileManager.default.fileExists(atPath: item.fileURL.path))
            #expect(try Data(contentsOf: saved) == Data([7]))
        }
    }

    enum QueuedChange: CaseIterable { case none, edited, replaced, restored, restoredReplacement, restoredAfterSavingElsewhere }

    @Test(arguments: QueuedChange.allCases)
    func saveAllReservesEvenFoldedCardsAndDoesNotExportNewPixels(change: QueuedChange) async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var writes = [UUID]()
        var receipts = [[URL]]()
        try await fixture.withHistory(configure: { actions in
            actions.keepsHistory = { false }
            actions.preferences = { .init(closeAfter: 5, closeAction: .close) }
            actions.save = { item, asks in
                #expect(!asks)
                writes.append(item.id)
                if writes.count == 1 { for await _ in gate {} }
                let url = item.fileURL.deletingLastPathComponent().appending(path: "\(item.id)-export.png")
                return await AtomicFileCopy.save(item.fileURL, as: url)
            }
            actions.didSaveBatch = { urls, _ in receipts.append(urls) }
        }) { cards, history, make in
            cards.clock = { 0 }
            cards.maximumCards = 1
            cards.showExportFailure = { _ in }
            let first = try make(), queued = try make(pixelValue: 1), last = try make()
            let entry = try #require(history.item(id: queued.id))
            [first, queued, last].forEach(cards.insertIntoStack)
            cards.preferencesChanged()
            #expect(cards.overflowItems.contains { $0.id == queued.id })
            cards.saveAll()
            cards.closeDueCards(at: 10)
            try await requireEventually { writes == [first.id] }
            cards.dismiss(queued.id)
            cards.dismissAll()
            cards.closeDueCards(at: 20)
            #expect(cards.heldCaptureIDs(for: .never) == [first.id, queued.id, last.id])
            switch change {
            case .none: break
            case .edited:
                let revised = try history.replacePicture(of: entry, with: Data([2]), pixelWidth: 1, pixelHeight: 1)
                await cards.pictureChanged(revised, savedCopyIsStale: true) { make.thumbnail }?.value
            case .replaced, .restoredReplacement:
                try Data([2]).write(to: queued.fileURL, options: .atomic)
                if change == .restoredReplacement { cards.restore(entry, on: 0) }
            case .restored:
                cards.restore(entry, on: 0)
                cards.dismiss(queued.id)
                #expect(cards.item(queued.id) != nil)
            case .restoredAfterSavingElsewhere:
                let url = history.directory.appending(path: "external.png")
                try FileManager.default.copyItem(at: queued.fileURL, to: url)
                cards.markSaved(queued.id, at: url)
                cards.restore(entry, on: 0)
            }
            release.finish()
            try await requireEventually { !cards.hasPendingWrites }
            if change == .none || change == .restored {
                #expect(writes == [first.id, queued.id, last.id] && cards.isEmpty)
                let urls = try #require(receipts.first)
                try #require(receipts.count == 1 && urls.count == 3)
                #expect(try Data(contentsOf: urls[1]) == Data([1]))
            } else {
                #expect(writes == [first.id, last.id] && cards.itemIDs == [queued.id])
                if change == .restoredAfterSavingElsewhere {
                    #expect(cards.item(queued.id)?.validatedSavedURL?.lastPathComponent == "external.png")
                } else {
                    #expect(try Data(contentsOf: queued.fileURL) == Data([2]))
                }
            }
            cards.dismissAll()
        }
    }

    @Test(arguments: [false, true])
    func closingStackPreservesOriginalUndoDeadlineAndLease(restore: Bool) async throws {
        var releases = 0, removed = [UUID]()
        let undo = CaptureUndoController(acquireLease: { _ in { releases += 1 } })
        undo.showsNotice = false
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.moveToTrash = { removed.append($0.id) }
        }) { cards, _, make in
            let item = try make()
            cards.insertIntoStack(item)
            cards.perform(.moveToTrash, on: item, keyed: false)
            cards.dismissAll()
            #expect(undo.canUndo && cards.isEmpty && releases == 0 && removed.isEmpty)
            if restore {
                #expect(undo.undoLast())
                #expect(cards.item(item.id) != nil && releases == 1 && removed.isEmpty)
                cards.dismissAll()
            } else {
                undo.finishOnQuit()
                #expect(removed == [item.id] && releases == 1 && !undo.canUndo)
            }
            #expect(!undo.undoLast() && releases == 1)
        }
    }

    @Test func noDelayAndRecoveryDismissalCanBeVetoedWithoutSideEffects() async throws {
        var asked = 0, resolved = 0, confirmed = false, removed = 0
        try await fixture(configure: { actions in
            actions.preferences = { .init(undoTime: 0) }
            actions.confirmLoss = { _, _, _ in asked += 1; return confirmed }
            actions.recordingDecision = { _ in asked += 1; return confirmed ? .discard : .keepOpen }
            actions.moveToTrash = { _ in removed += 1 }
        }) { cards, make in
            let first = try make(), second = try make()
            cards.insertIntoStack(first)
            cards.insertIntoStack(second)
            cards.holdForRecovery(first.id) { resolved += 1 }
            cards.perform(.moveToTrash, on: first, keyed: false)
            cards.dismiss(first.id)
            cards.dismissAll()
            #expect(asked == 3 && resolved == 0 && removed == 0 && cards.itemIDs.count == 2)
            confirmed = true
            cards.dismissAll()
            #expect(asked == 4 && resolved == 1 && cards.isEmpty)
        }
    }

    @Test func quitFreezesUndoAndCanBeVetoedWithoutReleasingTheOnlyCopy() async throws {
        let undo = CaptureUndoController()
        undo.showsNotice = false
        var confirmations = 0, removed = [UUID]()
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.preferences = { .init(deletesImmediately: true, undoTime: 2) }
            actions.deleteImmediately = { removed.append($0.id) }
        }) { cards, _, make in
            let item = try make()
            cards.insertIntoStack(item)
            cards.perform(.moveToTrash, on: item, keyed: true)
            let first = try #require(cards.trashing.first)
            let pendingRevision = undo.revision
            undo.confirmQuit = { count in
                confirmations += 1
                #expect(first.sender.isCancelled && count == 1 && removed.isEmpty)
                return false
            }
            #expect(!undo.canQuit() && confirmations == 1)
            #expect(undo.revision == pendingRevision && undo.canUndo)
            let resumed = try #require(cards.trashing.first)
            #expect(resumed.sender != first.sender && !resumed.sender.isCancelled)
            #expect(ContinuousClock.now.duration(to: resumed.deadline) <= .seconds(2))
            undo.whilePaused {
                #expect(resumed.sender.isCancelled)
                undo.confirmQuit = { _ in true }
                #expect(undo.canQuit())
                #expect(undo.undoLast())
            }
            #expect(!undo.canUndo && undo.revision != pendingRevision)
            undo.finishOnQuit()
            #expect(removed.isEmpty && cards.item(item.id) != nil)
        }
    }

    @Test func ordinaryRecoverableTrashDoesNotAskOnQuitOrWithNoUndo() async throws {
        var removed = 0, asked = 0, wait = 5
        let undo = CaptureUndoController()
        undo.showsNotice = false
        undo.confirmQuit = { _ in asked += 1; return false }
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.preferences = { .init(undoTime: wait) }
            actions.moveToTrash = { _ in removed += 1 }
            actions.confirmLoss = { _, _, _ in asked += 1; return false }
        }) { cards, _, make in
            let first = try make(), second = try make()
            cards.insertIntoStack(first)
            cards.insertIntoStack(second)
            cards.perform(.moveToTrash, on: first, keyed: false)
            #expect(undo.canQuit() && asked == 0)
            wait = 0
            cards.perform(.moveToTrash, on: second, keyed: false)
            #expect(removed == 1 && asked == 0)
            undo.finishOnQuit()
            #expect(removed == 2 && asked == 0)
        }
    }

    @Test(arguments: [false, true])
    func editedCaptureDoesNotFollowAnOldCardToTrash(detached: Bool) async throws {
        let undo = CaptureUndoController()
        undo.showsNotice = false
        var removals = 0
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.moveToTrash = { _ in removals += 1 }
        }) { cards, store, make in
            cards.showTrashFailure = { _ in }
            let original = try make()
            let entry = try #require(store.item(id: original.id))
            cards.insertIntoStack(original)
            cards.perform(.moveToTrash, on: original, keyed: true)
            if detached { cards.dismissAll() }
            let changed = try store.replacePicture(of: entry, with: Data([4]), pixelWidth: 3, pixelHeight: 4)
            undo.finishOnQuit()
            #expect(removals == 0 && !undo.canUndo)
            #expect(cards.item(entry.id)?.contentRevision == changed.effectiveContentRevision)
            cards.dismissAll()
        }
    }

    @Test(arguments: [false, true])
    func aSaveDuringUndoDoesNotJoinTheOldDeletion(detached: Bool) async throws {
        let undo = CaptureUndoController()
        undo.showsNotice = false
        var removed: QuickAccessItem?
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.moveToTrash = { removed = $0 }
        }) { cards, store, make in
            let item = try make()
            let initial = store.directory.appending(path: "first.png")
            let replacement = store.directory.appending(path: "newer.png")
            try Data([1]).write(to: initial)
            try Data([2]).write(to: replacement)
            cards.insertIntoStack(item)
            cards.markSaved(item.id, at: initial, byCard: true)
            cards.perform(.moveToTrash, on: item, keyed: true)
            if detached { cards.dismissAll() }
            cards.markSaved(item.id, at: replacement, byCard: true)
            undo.finishOnQuit()
            #expect(removed?.id == item.id && removed?.validatedOwnSavedURL == nil)
            #expect(try Data(contentsOf: replacement) == Data([2]))
        }
    }

    @Test(arguments: [false, true], [false, true])
    func cardUndoProtectsAnExternalReplacement(detached: Bool, replaceInsideCallback: Bool) async throws {
        let undo = CaptureUndoController()
        undo.showsNotice = false
        var checked: ((QuickAccessItem, Bool, RegularFileStamp) throws -> Void)?
        var calls = 0, messages = 0
        try await fixture.withHistory(configure: { actions in
            actions.undo = undo
            actions.preferences = { .init(deletesImmediately: true, undoTime: 5) }
            actions.deleteImmediately = { _ in Issue.record("Bypassed the checked operation") }
            actions.removeChecked = { try checked?($0, $1, $2) }
            actions.closed = { _ in }
        }) { cards, store, make in
            cards.showTrashFailure = { _ in messages += 1 }
            let item = try make()
            let entry = try #require(store.item(id: item.id))
            let file = item.fileURL
            let stamp = try #require(RegularFileStamp(file))
            checked = { current, immediate, expected in
                calls += 1
                #expect(current.id == item.id && immediate && expected == stamp)
                if replaceInsideCallback { try Data([9]).write(to: file, options: .atomic) }
                try store.moveToTrash(entry, expectedPrimary: expected) { _ in Issue.record("Removed replacement") }
            }
            cards.insertIntoStack(item)
            cards.perform(.moveToTrash, on: item, keyed: true)
            if detached { cards.dismissAll() }
            if !replaceInsideCallback { try Data([9]).write(to: file, options: .atomic) }
            undo.finishOnQuit()
            #expect(calls == (replaceInsideCallback ? 1 : 0))
            #expect(messages == 1 && !undo.canUndo)
            #expect(cards.item(item.id) != nil)
            #expect(try Data(contentsOf: file) == Data([9]))
            cards.dismissAll()
        }
    }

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

    @Test func aReplacementWhileConfirmingDeletionDoesNotConsumeThePrimary() async throws {
        var replacement: URL?
        var prompts = 0
        try await fixture(configure: { actions in
            actions.preferences = { .init(deletesImmediately: true, undoTime: 0) }
            actions.deleteImmediately = { _ in Issue.record("Deleted after a named export changed") }
            actions.confirmLoss = { _, _, _ in
                prompts += 1
                if let replacement { #expect(throws: Never.self) { try Data([8]).write(to: replacement, options: .atomic) } }
                return true
            }
        }) { cards, make in
            let item = try make()
            let file = item.fileURL.deletingLastPathComponent().appending(path: "named.png")
            try Data([1]).write(to: file)
            replacement = file
            cards.insertIntoStack(item)
            cards.markSaved(item.id, at: file, byCard: true)
            cards.perform(.moveToTrash, on: item, keyed: true)
            #expect(prompts == 1 && cards.itemIDs == [item.id] && cards.trashing.isEmpty)
            #expect(try Data(contentsOf: file) == Data([8]))
            cards.dismissAll()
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
                #expect(card.notice == CaptureDeletionWording(immediately: false).done(including: externalOverwrite ? nil : "b.png"))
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

    enum PriorSave: CaseIterable { case manual, timed, batch }

    @Test(arguments: PriorSave.allCases, [false, true])
    func saveAsWaitsForItsOwnPanelAndResult(prior: PriorSave, cancel: Bool) async throws {
        let (saving, finishSave) = AsyncStream<Void>.makeStream()
        let (panel, finishPanel) = AsyncStream<Void>.makeStream()
        defer { finishSave.finish(); finishPanel.finish() }
        var writes = 0, panels = 0
        var receipts = [String]()
        try await fixture(configure: { actions in
            actions.keepsHistory = { false }
            actions.preferences = { .init(closeAfter: 5, closeAction: .saveAndClose, closesAfterAction: true) }
            actions.save = { item, asks in
                #expect(asks == (prior == .manual))
                writes += 1
                for await _ in saving {}
                return await AtomicFileCopy.save(item.fileURL, as: item.fileURL.deletingLastPathComponent().appending(path: "ordinary.png"))
            }
            actions.saveAs = { item in
                panels += 1
                #expect(item.validatedSavedURL?.lastPathComponent == "ordinary.png")
                for await _ in panel {}
                if cancel { return .cancelled }
                return await AtomicFileCopy.save(item.fileURL, as: item.fileURL.deletingLastPathComponent().appending(path: "chosen.png"))
            }
            actions.didSave = { receipts.append($0.lastPathComponent) }
        }) { cards, make in
            cards.clock = { 0 }
            let item = try make(pixelValue: 6)
            cards.insertIntoStack(item)
            switch prior {
            case .manual:
                cards.perform(.save, on: item, keyed: true)
                cards.perform(.save, on: item, keyed: true)
            case .timed:
                cards.preferencesChanged()
                cards.closeDueCards(at: 10)
            case .batch: cards.saveAll()
            }
            try await requireEventually { writes == 1 }
            cards.perform(.saveAs, on: item, keyed: true)
            cards.perform(.saveAs, on: item, keyed: true)
            cards.dismissAll()
            #expect(panels == 0 && cards.hasPendingWrites && cards.itemIDs == [item.id])
            finishSave.finish()
            try await requireEventually { panels == 1 }
            cards.dismissLatest()
            #expect(cards.hasPendingWrites && !cards.canQuit() && !cards.isEmpty)
            let expected = prior == .manual ? ["ordinary.png"] : []
            #expect(receipts == expected)
            finishPanel.finish()
            try await requireEventually { !cards.hasPendingWrites }
            #expect(writes == 1 && panels == 1)
            #expect(receipts == expected + (cancel ? [] : ["chosen.png"]))
            #expect(cards.isEmpty == !cancel)
            if cancel { #expect(cards.item(item.id)?.validatedSavedURL?.lastPathComponent == "ordinary.png") }
            let folder = item.fileURL.deletingLastPathComponent()
            #expect(try Data(contentsOf: folder.appending(path: "ordinary.png")) == Data([6]))
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "chosen.png").path) == !cancel)
            cards.dismissAll()
        }
    }

    @Test func aManualSaveAcceptedOnTheLastTurnOfATimedWriteDoesNotWriteTwice() async throws {
        var join: ((QuickAccessItem) -> Void)?
        var writes = 0, receipts = [URL]()
        try await fixture(configure: { actions in
            actions.preferences = { .init(closeAfter: 5, closeAction: .saveAndClose) }
            actions.save = { item, asks in
                #expect(!asks)
                writes += 1
                let url = item.fileURL.deletingLastPathComponent().appending(path: "last-turn.png")
                let outcome = await AtomicFileCopy.save(item.fileURL, as: url)
                if writes == 1 { join?(item) }
                return outcome
            }
            actions.didSave = { receipts.append($0) }
        }) { cards, make in
            cards.clock = { 0 }
            let item = try make()
            cards.insertIntoStack(item)
            cards.preferencesChanged()
            join = { [weak cards] item in cards?.perform(.save, on: item, keyed: true) }
            cards.closeDueCards(at: 10)
            try await requireEventually { !cards.hasPendingWrites }
            #expect(writes == 1 && receipts.map(\.lastPathComponent) == ["last-turn.png"])
            #expect(cards.isEmpty)
        }
    }

    @Test func aManualSaveJoiningATimedWriteGetsOneReceipt() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var started = false, writes = 0, receipts = [URL]()
        try await fixture(configure: { actions in
            actions.preferences = { .init(closeAfter: 5, closeAction: .saveAndClose) }
            actions.save = { item, asks in
                #expect(!asks)
                writes += 1
                started = true
                for await _ in gate {}
                let url = item.fileURL.deletingLastPathComponent().appending(path: "joined.png")
                return await AtomicFileCopy.save(item.fileURL, as: url)
            }
            actions.didSave = { receipts.append($0) }
        }) { cards, make in
            cards.clock = { 0 }
            let item = try make(), trigger = try make()
            cards.insertIntoStack(item)
            cards.insertIntoStack(trigger)
            cards.dismiss(trigger.id)
            cards.closeDueCards(at: 10)
            try await requireEventually { started }
            cards.perform(.save, on: item, keyed: true)
            release.finish()
            try await requireEventually { !cards.hasPendingWrites }
            #expect(writes == 1 && receipts.map(\.lastPathComponent) == ["joined.png"])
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
