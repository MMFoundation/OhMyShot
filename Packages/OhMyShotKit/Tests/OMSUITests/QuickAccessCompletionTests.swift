import AppKit
import CoreGraphics
import Darwin
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite
    struct QuickAccessCompletionTests {}
}

extension QuickAccessWindowTests.QuickAccessCompletionTests {
    private func item() throws -> QuickAccessItem {
        try QuickAccessWindowTests.inMemoryItem(fileURL: URL(filePath: "/tmp/completion.png"))
    }

    private func present(_ actions: QuickAccessController.Actions) throws -> (QuickAccessController, QuickAccessItem) {
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        let capture = try item()
        controller.add(capture)
        return (controller, capture)
    }

    private func exportDirectory() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "QuickAccessCompletion-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private nonisolated static func writeExport(in folder: URL, named name: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data([1]).write(to: url)
        return url
    }

    // A manual save reserves a write before returning. Wait through the completion handler
    // before checking the card, retrying the save or deleting the temporary export.
    private func waitForSave(_ controller: QuickAccessController) async throws {
        try #require(controller.hasPendingWrites)
        try await requireEventually { !controller.hasPendingWrites }
    }

    private func actions(succeeds: Bool) -> QuickAccessController.Actions {
        var actions = QuickAccessController.Actions(
            copy: { _ in succeeds }, save: { _, _ in succeeds ? .saved(URL(filePath: "/tmp/saved.png")) : .cancelled },
            saveAs: { _ in succeeds ? .saved(URL(filePath: "/tmp/saved-as.png")) : .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in succeeds }, moveToTrash: { _ in }, closed: { _ in }
        )
        actions.print = { _ in succeeds }
        return actions
    }

    @Test(arguments: [CardCommand.copy, .save, .saveAs, .pin, .print])
    func dismissesOnlyAfterSuccess(command: CardCommand) async throws {
        for succeeds in [false, true] {
            var actions = actions(succeeds: succeeds)
            let folder = try exportDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let valid = try Self.writeExport(in: folder, named: "verified.png")
            actions.save = { _, _ in succeeds ? .saved(valid) : .cancelled }
            actions.saveAs = { _ in succeeds ? .saved(valid) : .cancelled }
            var closed: [QuickAccessItem] = []
            actions.closed = { closed.append($0) }
            let (controller, capture) = try present(actions)
            defer { controller.dismissAll() }
            controller.perform(command, on: capture, keyed: false)
            if command == .save || command == .saveAs {
                try await waitForSave(controller)
            } else {
                for _ in 0..<20 { await Task.yield() }
            }
            if succeeds, command == .copy {
                #expect(controller.item(capture.id) != nil)
                #expect(closed.isEmpty)
                try await Task.sleep(for: .seconds(1.1))
            }
            #expect(controller.isEmpty == succeeds)
            #expect(closed.count == (succeeds ? 1 : 0))
            if succeeds, command == .save || command == .saveAs {
                #expect(closed.first?.savedURL != nil)
            }
        }
    }

    @Test func copyLatestWaitsForClipboardBeforeClosing() async throws {
        var actions = actions(succeeds: true)
        var resume: CheckedContinuation<Bool, Never>?
        actions.copy = { _ in await withCheckedContinuation { resume = $0 } }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.copyLatest()
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.item(capture.id) != nil)
        let continuation = try #require(resume)
        continuation.resume(returning: true)
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.item(capture.id) != nil)
        try await Task.sleep(for: .seconds(1.1))
        #expect(controller.isEmpty)
    }

    @Test(arguments: [false, true])
    func copyConfirmsSuccessBeforeClosing(keyed: Bool) async throws {
        var actions = actions(succeeds: true)
        var resume: CheckedContinuation<Bool, Never>?
        var copies = 0
        actions.copy = { _ in
            copies += 1
            return await withCheckedContinuation { resume = $0 }
        }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        card.setHovering(!keyed)
        let originalTitle = card.copyButton.title
        controller.perform(.copy, on: capture, keyed: keyed)
        for _ in 0..<20 { await Task.yield() }
        #expect(card.copyButton.title == originalTitle)
        let continuation = try #require(resume)
        continuation.resume(returning: true)
        for _ in 0..<20 { await Task.yield() }
        #expect(card.copyButton.title == String(localized: "Copied", bundle: .module))
        #expect(card.copyButton.symbolName == "checkmark")
        #expect(controller.item(capture.id) != nil)
        controller.perform(.copy, on: capture, keyed: keyed)
        try await Task.sleep(for: .milliseconds(400))
        #expect(copies == 1)
        #expect(controller.item(capture.id) != nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(controller.isEmpty)
    }

    /// Copy with Option (⌥⌘C, or Copy clicked with Option) says "Copied" as Copy does, and the card stays, to be
    /// copied again.
    @Test(arguments: [false, true])
    func copyWithOptionConfirmsAndKeepsTheCard(keyed: Bool) async throws {
        var actions = actions(succeeds: true)
        var copies = 0, closed = 0
        actions.copy = { _ in
            copies += 1
            return true
        }
        actions.closed = { _ in closed += 1 }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        card.setHovering(!keyed)
        controller.perform(.copyAndKeep, on: capture, keyed: keyed)
        for _ in 0..<20 { await Task.yield() }
        #expect(copies == 1)
        #expect(card.copyButton.title == String(localized: "Copied", bundle: .module))
        try await Task.sleep(for: .seconds(1.1))
        #expect(controller.item(capture.id) != nil)
        #expect(closed == 0)
        controller.perform(.copyAndKeep, on: capture, keyed: keyed)
        for _ in 0..<20 { await Task.yield() }
        #expect(copies == 2)
    }

    @Test func failedCopyDoesNotConfirmAndCanBeRetried() async throws {
        var actions = actions(succeeds: false)
        var succeeds = false
        actions.copy = { _ in succeeds }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        let originalTitle = card.copyButton.title
        controller.copyLatest()
        for _ in 0..<20 { await Task.yield() }
        #expect(card.copyButton.title == originalTitle)
        #expect(controller.item(capture.id) != nil)
        succeeds = true
        controller.copyLatest()
        for _ in 0..<20 { await Task.yield() }
        #expect(card.copyButton.symbolName == "checkmark")
        try await Task.sleep(for: .seconds(1.1))
        #expect(controller.isEmpty)
    }

    @Test(arguments: [false, true])
    func oldCopyConfirmationDoesNotCloseRestoredCard(trashed: Bool) async throws {
        let (controller, capture) = try present(actions(succeeds: true))
        defer { controller.dismissAll() }
        controller.copyLatest()
        for _ in 0..<20 { await Task.yield() }
        if trashed {
            controller.perform(.moveToTrash, on: capture, keyed: false)
            #expect(controller.undoTrash(capture.id))
        } else {
            controller.dismiss(capture.id)
            controller.add(capture)
        }
        try await Task.sleep(for: .seconds(1.1))
        #expect(controller.item(capture.id) != nil)
    }

    @Test func saveAllClosesSavedCardsAndKeepsFailures() async throws {
        var actions = actions(succeeds: true)
        let successful = try item(), failed = try item()
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let valid = try Self.writeExport(in: folder, named: "batch.png")
        var batches = [[URL]]()
        actions.didSave = { _ in Issue.record("A batch should show one receipt") }
        actions.didSaveBatch = { urls, attempted in
            #expect(attempted == 2)
            batches.append(urls)
        }
        actions.save = { item, asks in
            #expect(!asks)
            return item.id == successful.id ? .saved(valid) : .failed(Self.diskFull)
        }
        let controller = QuickAccessController(actions: actions)
        controller.add(successful)
        controller.add(failed)
        controller.saveAll()
        try await requireEventually { !controller.hasPendingWrites }
        #expect(controller.itemIDs == [failed.id])
        #expect(batches == [[valid]])
        controller.dismissAll()
    }

    @Test func batchReceiptLeavesOutAReplacementAtTheSameName() async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try item(), second = try item()
        let oldURL = try Self.writeExport(in: folder, named: "first.png")
        let lastURL = try Self.writeExport(in: folder, named: "last.png")
        var configured = actions(succeeds: true)
        var results = [[URL]]()
        configured.save = { capture, _ in
            if capture.id == first.id { return .saved(oldURL) }
            try! Data([0x2A]).write(to: oldURL, options: .atomic)
            return .saved(lastURL)
        }
        configured.didSaveBatch = { urls, count in
            #expect(count == 2)
            results.append(urls)
        }
        let controller = QuickAccessController(actions: configured)
        controller.add(first)
        controller.add(second)
        controller.saveAll()
        try await requireEventually { !controller.hasPendingWrites }
        #expect(results == [[lastURL]])
        controller.dismissAll()
    }

    @Test func saveAllUsesCurrentStateAfterAnEarlierSaveWaits() async throws {
        let first = try item(), savedElsewhere = try item(), removed = try item(), trashing = try item()
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (startedEvents, announceStarted) = AsyncStream<Void>.makeStream()
        let (closedEvents, announceClosed) = AsyncStream<UUID>.makeStream()
        let startedReader = AsyncEventReader(startedEvents)
        let closedReader = AsyncEventReader(closedEvents)
        var resumeFirstSave: CheckedContinuation<SaveOutcome, Never>?
        var savedIDs: [UUID] = []
        var configured = actions(succeeds: true)
        configured.closed = { announceClosed.yield($0.id) }
        configured.save = { item, _ in
            savedIDs.append(item.id)
            if item.id == first.id {
                return await withCheckedContinuation { continuation in
                    resumeFirstSave = continuation
                    announceStarted.yield(())
                }
            }
            return await SaveOutcome.saving(into: folder) { try Self.writeExport(in: folder, named: "\(item.id).png") }
        }
        let controller = QuickAccessController(actions: configured)
        controller.maximumCards = 4
        defer {
            if let continuation = resumeFirstSave {
                resumeFirstSave = nil
                continuation.resume(returning: .cancelled)
            }
            controller.undoTrash(trashing.id)
            controller.dismissAll()
            announceStarted.finish()
            announceClosed.finish()
        }
        [first, savedElsewhere, removed, trashing].forEach { controller.add($0) }
        controller.saveAll()
        guard let _ = await waitForEvent(from: startedReader) else {
            #expect(Bool(false), "Timed out waiting for Save All to start")
            return
        }

        controller.markSaved(savedElsewhere.id, at: try Self.writeExport(in: folder, named: "history-export.png"))
        controller.remove(removed.id)
        controller.perform(.moveToTrash, on: trashing, keyed: false)
        let continuation = try #require(resumeFirstSave)
        let firstExport = try Self.writeExport(in: folder, named: "first-export.png")
        resumeFirstSave = nil
        continuation.resume(returning: .saved(firstExport))
        guard let firstClosed = await waitForEvent(from: closedReader), let nextClosed = await waitForEvent(from: closedReader) else {
            #expect(Bool(false), "Timed out waiting for Save All cards to close")
            return
        }

        #expect(firstClosed == first.id)
        #expect(nextClosed == savedElsewhere.id)
        #expect(savedIDs == [first.id])
        #expect(controller.item(savedElsewhere.id) == nil)
        #expect(controller.item(removed.id) == nil)
        #expect(controller.item(trashing.id) != nil)
    }

    private static let diskFull = ExportFailure(cause: .diskFull, summary: "Couldn’t save: the disk is full", detail: "The disk is full.")

    @Test(arguments: [CardCommand.save, .saveAs])
    func failedSaveSaysWhyAndHoldsTheCardUntilASaveWorks(command: CardCommand) async throws {
        var actions = actions(succeeds: false)
        var outcome = SaveOutcome.failed(Self.diskFull)
        actions.save = { _, _ in outcome }
        actions.saveAs = { _ in outcome }
        actions.preferences = { QuickAccessPreferences(closeAfter: 3) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.perform(command, on: capture, keyed: false)
        try await waitForSave(controller)
        let card = try card(in: controller)
        #expect(card.failure == Self.diskFull)
        #expect(card.accessibilityValue() as? String == Self.diskFull.summary)
        #expect(card.saveButton.toolTip == Self.diskFull.detail)
        // Long past its time, the card is still held.
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.item(capture.id) != nil)

        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        outcome = .saved(try Self.writeExport(in: folder, named: "retried.png"))
        controller.perform(command, on: capture, keyed: false)
        try await waitForSave(controller)
        #expect(controller.isEmpty)
    }

    @Test func aCancelledSaveIsNoFailure() async throws {
        var actions = actions(succeeds: false)
        actions.preferences = { QuickAccessPreferences(closeAfter: 3) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.perform(.save, on: capture, keyed: false)
        try await waitForSave(controller)
        #expect(try card(in: controller).failure == nil)
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.isEmpty)
    }

    private static let cannotPrepare = ExportFailure(
        step: .converting, cause: .diskFull, summary: "Couldn’t prepare the picture: the disk is full", detail: "The disk is full."
    )

    @Test(arguments: [false, true])
    func hiddenQuietSaveFailureReportsByPointerAndSurvivesPromotion(automatic: Bool) async throws {
        let hidden = try item(), visible = try item()
        var actions = actions(succeeds: false)
        actions.preferences = { QuickAccessPreferences(closeAfter: 30, closeAction: .saveAndClose) }
        actions.save = { item, asks in
            #expect(!asks)
            return item.id == hidden.id ? .failed(Self.diskFull) : .cancelled
        }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.maximumCards = 1
        let (notices, sender) = AsyncStream<String>.makeStream()
        controller.showExportFailure = { sender.yield($0) }
        defer { sender.finish(); controller.dismissAll() }
        controller.add(hidden)
        controller.add(visible)
        controller.setEditing(true, for: visible.id)
        #expect(!controller.hasVisibleCard(for: hidden.id))

        if automatic {
            controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        } else {
            controller.saveAll()
        }
        let notice = await waitForEvent(from: AsyncEventReader(notices))
        #expect(notice == Self.diskFull.summary)
        #expect(controller.failure(for: hidden.id) == Self.diskFull)
        #expect(controller.selectOverflowItem(hidden.id))
        #expect(controller.hasVisibleCard(for: hidden.id))
        let promoted = controller.stack?.subviews.compactMap { $0 as? CaptureCardView }.last { $0.item.id == hidden.id }
        #expect(promoted?.failure == Self.diskFull)
    }

    @Test func hiddenConversionFailureReportsByPointerAndHoldsCard() throws {
        var actions = actions(succeeds: false)
        actions.preferences = { QuickAccessPreferences(closeAfter: 30) }
        actions.fileToHandOver = { _ in .failure(Self.cannotPrepare) }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.maximumCards = 1
        var notices: [String] = []
        controller.showExportFailure = { notices.append($0) }
        defer { controller.dismissAll() }
        let hidden = try item()
        controller.add(hidden)
        controller.add(try item())
        #expect(!controller.showFailure(Self.cannotPrepare, for: hidden.id))
        #expect(controller.handover(hidden, forDrag: false) == nil)
        #expect(notices == [Self.cannotPrepare.summary])
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.hasVisibleCard(for: hidden.id))
        #expect(controller.failure(for: hidden.id) == Self.cannotPrepare)
    }

    @Test func promotedUploadFailureOffersRetryWithoutChangingChronology() throws {
        let hidden = try item(), newest = try item()
        var state: CardUpload?, retried: [UUID] = []
        var actions = actions(succeeds: true)
        actions.sharing.current = { $0.id == hidden.id ? state : nil }
        actions.sharing.retry = { retried.append($0.id) }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.maximumCards = 1
        defer { controller.dismissAll() }
        controller.add(hidden)
        controller.add(newest)
        state = .failed(message: "Upload failed")
        controller.setUpload(state, for: hidden.id)
        #expect(!controller.hasVisibleCard(for: hidden.id))

        #expect(controller.selectOverflowItem(hidden.id))
        #expect(controller.hasVisibleCard(for: hidden.id))
        #expect(controller.items.map(\.id) == [hidden.id, newest.id])
        let promoted = try #require(controller.stack?.subviews.compactMap { $0 as? CaptureCardView }.last { $0.item.id == hidden.id })
        #expect(promoted.upload == state)
        let badge = try #require(promoted.subviews.compactMap { $0 as? CardUploadBadge }.first)
        badge.onAction?()
        #expect(retried == [hidden.id])
    }

    @Test func aCopyToHandOverThatCannotBeMadeLeavesNothingAndSaysWhy() throws {
        var actions = actions(succeeds: true)
        var handOver = Result<URL, ExportFailure>.failure(Self.cannotPrepare)
        actions.fileToHandOver = { _ in handOver }
        actions.preferences = { QuickAccessPreferences(closeAfter: 3) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        let fileToHandOver = try #require(card.fileToHandOver)
        // Not the capture's own file in its place: nothing at all.
        #expect(fileToHandOver() == nil)
        #expect(card.failure == Self.cannotPrepare)
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.item(capture.id) != nil)
        // Made after all: the card no longer says it, and closes in its time.
        let converted = URL(filePath: "/tmp/converted.jpg")
        handOver = .success(converted)
        #expect(fileToHandOver() == converted)
        #expect(card.failure == nil)
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.isEmpty)
    }

    @Test func aCopyHandedOverLeavesAFailedSaveSaid() throws {
        let (controller, capture) = try present(actions(succeeds: true))
        defer { controller.dismissAll() }
        controller.showFailure(Self.diskFull, for: capture.id)
        let card = try card(in: controller)
        #expect(card.fileToHandOver?() == capture.fileURL)
        #expect(card.failure == Self.diskFull)
    }

    /// A copy to hand over that can't be made while the card says a copy couldn't be saved is said by the pointer, and the
    /// save's failure stays on the card and holds it, through a later hand-over that works (which saves nothing).
    @Test func aFailedHandOverNeverTakesTheCardFromAFailedSave() throws {
        var actions = actions(succeeds: true)
        actions.preferences = { QuickAccessPreferences(closeAfter: 3) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        #expect(controller.showFailure(Self.diskFull, for: capture.id))
        #expect(!controller.showFailure(Self.cannotPrepare, for: capture.id))
        let card = try card(in: controller)
        #expect(card.failure == Self.diskFull)
        #expect(card.fileToHandOver?() == capture.fileURL)
        controller.clearHandOverFailure(for: capture.id)
        #expect(card.failure == Self.diskFull)
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.item(capture.id) != nil)
    }

    /// A drag, Share…, or Send by Email whose copy can't be made while the card says a save failed says why by the pointer,
    /// rather than nothing at all.
    @Test func aFailedHandOverUnderAFailedSaveIsSaidByThePointer() throws {
        var actions = actions(succeeds: true)
        actions.fileToHandOver = { _ in .failure(Self.cannotPrepare) }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        var said: [String] = []
        controller.showExportFailure = { said.append($0) }
        let capture = try item()
        controller.add(capture)
        #expect(controller.showFailure(Self.diskFull, for: capture.id))
        let card = try card(in: controller)
        #expect(card.fileToHandOver?() == nil)
        #expect(said == [Self.cannotPrepare.summary])
        #expect(card.failure == Self.diskFull)
    }

    /// An upload whose copy is made after all clears the card's earlier failure to make one.
    @Test func aCopyMadeForAnUploadClearsAFailureToMakeOne() throws {
        let (controller, capture) = try present(actions(succeeds: true))
        defer { controller.dismissAll() }
        #expect(controller.showFailure(Self.cannotPrepare, for: capture.id))
        controller.clearHandOverFailure(for: capture.id)
        #expect(try card(in: controller).failure == nil)
    }

    @Test func aFailureIsShownOnlyOnACardOnScreen() throws {
        let controller = QuickAccessController(actions: actions(succeeds: true))
        defer { controller.dismissAll() }
        let capture = try item()
        #expect(!controller.showFailure(Self.diskFull, for: capture.id))
        controller.add(capture)
        #expect(controller.showFailure(Self.diskFull, for: capture.id))
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        controller.markSaved(capture.id, at: folder.appending(path: "missing.png"))
        #expect(try card(in: controller).failure == Self.diskFull)
        controller.markSaved(capture.id, at: try Self.writeExport(in: folder, named: "saved.png"))
        #expect(try card(in: controller).failure == nil)
    }

    /// A capture saved from Capture History (or the editor) while its card is up is not saved again when the card closes by
    /// itself with Save and Close: the card goes with the copy saved there, and none of its own.
    @Test(arguments: [false, true])
    func saveAndCloseSavesNoSecondCopyOfACaptureSavedElsewhere(tagged: Bool) async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var actions = actions(succeeds: true)
        var saves = 0
        actions.save = { _, _ in
            saves += 1
            return await SaveOutcome.saving(into: folder) { try Self.writeExport(in: folder, named: "card-export.png") }
        }
        actions.preferences = { QuickAccessPreferences(closeAfter: 3, closeAction: .saveAndClose) }
        var closed: [QuickAccessItem] = []
        actions.closed = { closed.append($0) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let export = try Self.writeExport(in: folder, named: "history-export.png")
        controller.markSaved(capture.id, at: export)
        if tagged {
            try #require(setxattr(export.path(percentEncoded: false), "com.apple.lastuseddate#PS", [1, 2], 2, 0, 0) == 0)
        }
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        for _ in 0..<20 { await Task.yield() }
        #expect(saves == 0)
        #expect(closed.map(\.id) == [capture.id])
        #expect(closed.first?.savedURL == export)
        #expect(closed.first?.ownSavedURL == nil)
    }

    /// Moved to the Trash and brought back, a card whose copy could not be saved still says so and is still held.
    @Test func aCardThatFailedToSaveIsStillHeldAfterUndoingTheTrash() async throws {
        var actions = actions(succeeds: false)
        actions.save = { _, _ in .failed(Self.diskFull) }
        actions.preferences = { QuickAccessPreferences(closeAfter: 3) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.perform(.save, on: capture, keyed: false)
        try await waitForSave(controller)
        controller.perform(.moveToTrash, on: capture, keyed: false)
        #expect(controller.undoTrash(capture.id))
        controller.closeDueCards(at: ProcessInfo.processInfo.systemUptime + 3600)
        #expect(controller.item(capture.id) != nil)
        #expect(try card(in: controller).failure == Self.diskFull)
    }

    /// A card that failed to save and then went to the Trash leaves nothing of its failure behind.
    @Test func aCardSentToTheTrashTakesItsFailureWithIt() throws {
        let (controller, capture) = try present(actions(succeeds: true))
        defer { controller.dismissAll() }
        #expect(controller.showFailure(Self.diskFull, for: capture.id))
        controller.perform(.moveToTrash, on: capture, keyed: false)
        controller.finishTrashingNow()
        #expect(controller.isEmpty)
        #expect(controller.failure(for: capture.id) == nil)
    }

    @Test func trashFailureLeavesTheCardAvailableForRetry() throws {
        var actions = actions(succeeds: true)
        var attempts = 0
        actions.moveToTrash = { _ in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
        }
        let controller = QuickAccessController(actions: actions), capture = try item()
        var notices: [String] = []
        controller.showTrashFailure = { notices.append($0) }
        controller.insertIntoStack(capture)
        controller.perform(.moveToTrash, on: capture, keyed: false)
        controller.finishTrashingNow()
        #expect(controller.itemIDs == [capture.id])
        #expect(notices.count == 1)
        controller.perform(.moveToTrash, on: capture, keyed: false)
        controller.finishTrashingNow()
        #expect(controller.isEmpty)
        #expect(attempts == 2)
    }

    @Test func anEditorOpenedDuringTrashUndoProtectsTheCapture() throws {
        var actions = actions(succeeds: true)
        var editing = false
        actions.isBeingEdited = { _ in editing }
        var attempts = 0
        actions.moveToTrash = { _ in attempts += 1 }
        let controller = QuickAccessController(actions: actions), capture = try item()
        var notices: [String] = []
        controller.showTrashFailure = { notices.append($0) }
        controller.insertIntoStack(capture)
        controller.perform(.moveToTrash, on: capture, keyed: false)
        editing = true
        controller.finishTrashingNow()
        controller.perform(.moveToTrash, on: capture, keyed: false)
        #expect(!controller.undoTrash())
        #expect(controller.itemIDs == [capture.id])
        #expect(attempts == 0 && notices.count == 2)
    }

    @Test func copyLinkNeedsALinkAndEditingKeepsTheCard() throws {
        var actions = actions(succeeds: true)
        var hasLink = false
        actions.sharing.hasLink = { _ in hasLink }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.perform(.copyLink, on: capture, keyed: false)
        #expect(!controller.isEmpty)
        controller.perform(.annotate, on: capture, keyed: false)
        #expect(!controller.isEmpty)
        hasLink = true
        controller.perform(.copyLink, on: capture, keyed: false)
        #expect(controller.isEmpty)
    }

    /// Copy clicked sends Copy to the card's controller, and with Option held, Copy that keeps the card.
    @Test func copyClickedWithOptionKeepsTheCard() throws {
        let controller = QuickAccessController(actions: actions(succeeds: true))
        defer { controller.dismissAll() }
        controller.add(try item())
        let card = try card(in: controller)
        var sent: [CardCommand] = []
        card.onCommand = { sent.append($0) }
        let button = card.copyButton
        #expect(button.sendAction(button.action, to: button.target))
        #expect(sent == [.copy])
        #expect(CaptureCardView.copyCommand(with: .option) == .copyAndKeep)
        #expect(CaptureCardView.copyCommand(with: [.option, .shift]) == .copyAndKeep)
        #expect(CaptureCardView.copyCommand(with: .command) == .copy)
    }

    /// ⌥⌘C leaves the keyboard on the card, to be copied again or used further; ⌘C gives it back to the app in front.
    @Test(arguments: [(CardCommand.copyAndKeep, true), (.copy, false)])
    func copyWithOptionKeepsTheKeyboard(command: CardCommand, keepsKeyboard: Bool) throws {
        let (controller, capture) = try present(actions(succeeds: true))
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        controller.focusLatest()
        #expect(card.isSelected)
        controller.perform(command, on: capture, keyed: true)
        #expect(card.isSelected == keepsKeyboard)
    }

    @Test func keepsCardOpenAfterActionsWhenClosesAfterActionIsOff() async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var actions = actions(succeeds: true)
        let savedFile = try Self.writeExport(in: folder, named: "saved.png")
        actions.save = { _, _ in .saved(savedFile) }
        actions.preferences = { QuickAccessPreferences(closesAfterAction: false) }
        actions.sharing.hasLink = { _ in true }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)

        controller.perform(.copy, on: capture, keyed: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.item(capture.id) != nil)
        #expect(card.copyButton.title == String(localized: "Copied", bundle: .module))

        controller.perform(.save, on: capture, keyed: false)
        try await waitForSave(controller)
        #expect(controller.item(capture.id)?.savedURL != nil)
        #expect(card.saveButton.title == String(localized: "Saved", bundle: .module))

        controller.perform(.pin, on: capture, keyed: false)
        controller.perform(.copyLink, on: capture, keyed: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.item(capture.id) != nil)
    }

    @Test func multiCardScreenshotMenuOffersCollagePDFAndClearRevealLabels() throws {
        var actions = actions(succeeds: true)
        var combinedCount = 0
        var pdfCount = 0
        actions.combineIntoCollage = { combinedCount = $0.count }
        actions.exportAsPDF = { pdfCount = $0.count }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }

        let first = try item()
        controller.add(first)
        let click = try rightClick()
        let firstCard = try card(in: controller)
        let singleTitles = try #require(firstCard.menu(for: click)).items.map(\.title)
        #expect(singleTitles.contains("Show Original in Finder"))
        #expect(!singleTitles.contains("Combine All into Collage…"))
        #expect(!singleTitles.contains("Export All as PDF…"))

        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        controller.markSaved(first.id, at: try Self.writeExport(in: folder, named: "saved.png"))
        let savedTitles = try #require(firstCard.menu(for: click)).items.map(\.title)
        #expect(savedTitles.contains("Show in Finder"))

        let second = try item()
        controller.add(second)
        let multiMenu = try #require(firstCard.menu(for: click))
        let multiTitles = multiMenu.items.map(\.title)
        #expect(multiTitles.contains("Combine All into Collage…"))
        #expect(multiTitles.contains("Export All as PDF…"))
        if let collageItem = multiMenu.items.first(where: { $0.title == "Combine All into Collage…" }) {
            _ = collageItem.target?.perform(collageItem.action, with: collageItem)
        }
        if let pdfItem = multiMenu.items.first(where: { $0.title == "Export All as PDF…" }) {
            _ = pdfItem.target?.perform(pdfItem.action, with: pdfItem)
        }
        #expect(combinedCount == 2)
        #expect(pdfCount == 2)
    }

    @Test func preferencesChangedUpdatesCountdownAndCornerLive() throws {
        var prefs = QuickAccessPreferences(corner: .bottomLeft, size: .medium, closeAfter: 10)
        var actions = actions(succeeds: true)
        actions.preferences = { prefs }
        let (controller, _) = try present(actions)
        defer { controller.dismissAll() }
        let card = try card(in: controller)
        #expect(card.isCountdownRingVisible)

        prefs = QuickAccessPreferences(corner: .topRight, size: .large, closeAfter: 0)
        controller.preferencesChanged()
        #expect(!card.isCountdownRingVisible)
    }

    @Test func countdownRingFreezesOnHoverAndResumesWithoutJumpingBackward() throws {
        var now: TimeInterval = 100
        var actions = actions(succeeds: true)
        actions.preferences = { QuickAccessPreferences(corner: .bottomLeft, size: .medium, closeAfter: 10) }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.clock = { now }
        defer { controller.dismissAll() }

        let capture = try item()
        controller.add(capture)
        let card = try card(in: controller)
        #expect(card.isCountdownRingVisible)
        #expect(!card.isCountdownRingPaused)

        // Advance 7 seconds out of 10 (30% remaining) and hover to freeze the ring in place.
        now = 107
        card.setHovering(true)
        #expect(card.isCountdownRingVisible)
        #expect(card.isCountdownRingPaused)
        #expect(abs(card.countdownRingFraction - 0.3) < 0.02)

        // Leave hover after 5 seconds: grace extends remaining time, yet visual ring never jumps backward.
        now = 112
        card.setHovering(false)
        #expect(card.isCountdownRingVisible)
        #expect(!card.isCountdownRingPaused)
        if case .running(_, _, let startFraction) = card.countdownDisplay {
            let start = try #require(startFraction)
            #expect(start <= 0.31)
        } else {
            Issue.record("Expected running countdown display after hover exit")
        }
    }

    @Test func clickingSavedRevealsInFinderWithoutDismissingCard() throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var actions = actions(succeeds: true)
        var revealed: [UUID] = []
        var saveCalls = 0
        actions.reveal = { revealed.append($0.id) }
        actions.save = { _, _ in
            saveCalls += 1
            return await SaveOutcome.saving(into: folder) { try Self.writeExport(in: folder, named: "should-not-save-again.png") }
        }
        actions.preferences = { QuickAccessPreferences(closesAfterAction: true) }
        let (controller, capture) = try present(actions)
        defer { controller.dismissAll() }
        controller.markSaved(capture.id, at: try Self.writeExport(in: folder, named: "already-saved.png"))
        controller.perform(.save, on: capture, keyed: false)

        #expect(revealed == [capture.id])
        #expect(saveCalls == 0)
        #expect(controller.item(capture.id) != nil)
    }

    @Test func aMovedSavedFileChangesActionsWithoutSilentlySavingOrRevealingHistory() async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var configured = actions(succeeds: true)
        var writes = 0, reveals = 0
        let exported = try Self.writeExport(in: folder, named: "current.png")
        configured.save = { _, _ in writes += 1; return .cancelled }
        configured.reveal = { _ in reveals += 1 }
        let (controller, capture) = try present(configured)
        defer { controller.dismissAll() }
        controller.markSaved(capture.id, at: exported, byCard: true)
        let view = try card(in: controller)
        #expect(view.saveButton.title == String(localized: "Saved", bundle: .module))
        let first = try #require(view.menu(for: rightClick()))
        #expect(first.items.contains { $0.title == CaptureDeletionWording(immediately: false).action(including: exported.lastPathComponent) })
        try FileManager.default.removeItem(at: exported)
        controller.perform(.save, on: capture, keyed: true)
        #expect(reveals == 1 && writes == 0)
        view.setHovering(false)
        view.setHovering(true)
        let again = String(localized: "Save Again", bundle: .module)
        #expect(view.saveButton.title == again)
        #expect(view.saveButton.toolTip == String(localized: "The saved copy moved or changed.", bundle: .module))
        let second = try #require(view.menu(for: rightClick()))
        #expect(second.items.contains { $0.title == again })
        #expect(!second.items.contains { $0.title == String(localized: "Show in Finder", bundle: .module) })
        #expect(!second.items.contains { $0.title == String(localized: "Show Original in Finder", bundle: .module) })
        #expect(!second.items.contains { $0.title == CaptureDeletionWording(immediately: false).action(including: exported.lastPathComponent) })
        controller.perform(.save, on: capture, keyed: true)
        try await requireEventually { writes == 1 }
        #expect(reveals == 1)
    }

    private func fileAction(_ title: String, in view: CaptureCardView, voiceOver: Bool) throws -> () -> Void {
        if voiceOver {
            let action = try #require(view.accessibilityCustomActions()?.first { $0.name == title })
            return { _ = action.handler?() }
        }
        let menu = try #require(view.menu(for: rightClick()))
        let entry = try #require(menu.item(withTitle: title))
        let selector = try #require(entry.action)
        return { _ = NSApplication.shared.sendAction(selector, to: view, from: entry) }
    }

    enum MenuChange: CaseIterable { case differentExport, replacedExport, unreportedReplacement, noExport, replacedPrimary }

    @Test(arguments: MenuChange.allCases, [false, true])
    func oldFileActionsCannotRevealOrDeleteADifferentFile(change: MenuChange, voiceOver: Bool) throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let primary = try Self.writeExport(in: folder, named: "capture.png")
        let first = try Self.writeExport(in: folder, named: "A.png")
        var capture = try QuickAccessWindowTests.inMemoryItem(fileURL: primary)
        capture.savedURL = first
        capture.ownSavedURL = first
        let view = CaptureCardView(item: capture, size: .medium)
        var commands = [CardCommand]()
        view.onCommand = { commands.append($0) }
        let deletion = CaptureDeletionWording(immediately: false)
        let reveal = try fileAction("Show in Finder", in: view, voiceOver: voiceOver)
        let remove = try fileAction(deletion.action(including: "A.png"), in: view, voiceOver: voiceOver)
        switch change {
        case .differentExport:
            let second = try Self.writeExport(in: folder, named: "B.png")
            capture.savedURL = second
            capture.ownSavedURL = second
        case .replacedExport:
            try Data([2]).write(to: first, options: .atomic)
            capture.savedURL = first
            capture.ownSavedURL = first
        case .unreportedReplacement:
            try Data([2]).write(to: first, options: .atomic)
        case .noExport:
            capture.savedURL = nil
            capture.ownSavedURL = nil
        case .replacedPrimary:
            try Data([3]).write(to: primary, options: .atomic)
        }
        view.item = capture
        reveal()
        remove()
        #expect(commands.isEmpty)
        if change != .unreportedReplacement {
            let title = change == .noExport ? "Show Original in Finder" : "Show in Finder"
            try fileAction(title, in: view, voiceOver: voiceOver)()
        }
        try fileAction(deletion.action(including: capture.validatedOwnSavedURL?.lastPathComponent), in: view, voiceOver: voiceOver)()
        #expect(commands == (change == .unreportedReplacement ? [.moveToTrash] : [.reveal, .moveToTrash]))
    }

    @Test func manualSaveReceiptsAreNotShownForTimedSaves() async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try Self.writeExport(in: folder, named: "receipt.png")
        var configured = actions(succeeds: true)
        var receipts = [URL]()
        configured.preferences = { .init(closeAfter: 1, closeAction: .saveAndClose, closesAfterAction: false) }
        configured.save = { _, _ in .saved(saved) }
        configured.didSave = { receipts.append($0) }
        let (controller, capture) = try present(configured)
        defer { controller.dismissAll() }
        controller.perform(.save, on: capture, keyed: false)
        try await requireEventually { receipts == [saved] }
        let second = try item()
        controller.add(second)
        controller.closeDueCards(at: .greatestFiniteMagnitude)
        try await requireEventually { controller.item(second.id) == nil }
        #expect(receipts == [saved])
    }

    enum DeliveryWrite: CaseIterable { case save, saveAs, saveAll, timer }

    @Test(arguments: DeliveryWrite.allCases, [false, true])
    func pendingWritesVetoQuitAndMissingOrReplacedFilesCannotDismiss(_ route: DeliveryWrite, replaced: Bool) async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "missing.png")
        if replaced {
            try Data([1]).write(to: url)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        var resumes: CheckedContinuation<SaveOutcome, Never>?
        var receipts = 0, releases = 0
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.preferences = { .init(closeAfter: 5, closeAction: .saveAndClose) }
            actions.save = { _, _ in await withCheckedContinuation { resumes = $0 } }
            actions.saveAs = { _ in await withCheckedContinuation { resumes = $0 } }
            actions.didSave = { _ in receipts += 1 }
        }) { cards, make in
            cards.clock = { 0 }
            cards.showExportFailure = { _ in }
            let capture = try make(), trigger = try make()
            cards.insertIntoStack(capture)
            cards.insertIntoStack(trigger)
            cards.dismiss(trigger.id)
            switch route {
            case .save: cards.perform(.save, on: capture, keyed: true)
            case .saveAs: cards.perform(.saveAs, on: capture, keyed: true)
            case .saveAll: cards.saveAll()
            case .timer: cards.closeDueCards(at: 10)
            }
            #expect(cards.hasPendingWrites && !cards.canQuit())
            try await requireEventually { resumes != nil }
            cards.holdForRecovery(capture.id) { releases += 1 }
            #expect(cards.hasPendingWrites && !cards.canQuit())
            resumes?.resume(returning: .saved(url))
            try await requireEventually { !cards.hasPendingWrites }
            #expect(cards.item(capture.id) != nil && cards.failure(for: capture.id) != nil)
            #expect(receipts == 0 && releases == 0 && cards.item(capture.id)?.validatedSavedURL == nil)
        }
    }

    @Test(arguments: [false, true])
    func failedCopyHasOneAccessibleHoldUntilExplicitSuccessOrDiscard(save: Bool) async throws {
        let folder = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try Self.writeExport(in: folder, named: "explicit.png")
        var attempts = 0, writes = 0, prompts = 0
        var configured = actions(succeeds: false)
        configured.preferences = { .init(closeAfter: 1, closeAction: .saveAndClose, closesAfterAction: false) }
        configured.keepsHistory = { false }
        configured.copy = { _ in attempts += 1; return attempts == 2 }
        configured.save = { _, _ in writes += 1; return .saved(saved) }
        configured.unsavedCaptureDecision = { _ in prompts += 1; return .keepOpen }
        let (controller, capture) = try present(configured)
        let card = try card(in: controller)
        controller.holdForUnsavedScreenshot(capture.id, copyFailed: true)
        controller.holdForUnsavedScreenshot(capture.id, copyFailed: true)
        controller.closeDueCards(at: .greatestFiniteMagnitude)
        #expect(controller.pendingScreenshotRevisions == [capture.id: capture.contentRevision])
        #expect(!controller.hasPendingWrites && writes == 0 && !card.allowsToss())
        #expect(card.copyButton.title == String(localized: "Copy Again", bundle: .module))
        #expect((card.accessibilityValue() as? String)?.contains(String(localized: "Screenshot wasn’t copied", bundle: .module)) == true)
        #expect(card.accessibilityCustomActions()?.contains { $0.name == String(localized: "Copy Again", bundle: .module) } == true)
        controller.perform(.copy, on: capture, keyed: true)
        try await requireEventually { attempts == 1 }
        controller.dismissAll()
        #expect(!controller.canQuit() && prompts == 2 && !controller.isEmpty)
        controller.perform(save ? .save : .copy, on: capture, keyed: true)
        try await requireEventually { controller.pendingScreenshotRevisions.isEmpty && !controller.hasPendingWrites }
        #expect(controller.canQuit() && prompts == 2 && !card.copyFailed)
        controller.dismiss(capture.id)
        #expect(controller.isEmpty && prompts == 2 && writes == (save ? 1 : 0))
    }

    @Test func pendingUploadOrSaveKeepsTheOnlyCardWithoutClaimingAClipboardFailure() async throws {
        var prompts = 0
        var configured = actions(succeeds: false)
        configured.preferences = { .init(closeAfter: 1, closeAction: .close, closesAfterAction: false) }
        configured.keepsHistory = { false }
        configured.unsavedCaptureDecision = { _ in prompts += 1; return .keepOpen }
        let (controller, capture) = try present(configured)
        let card = try card(in: controller)
        controller.holdForUnsavedScreenshot(capture.id, copyFailed: false)
        controller.setUpload(.uploading(fraction: 0.5), for: capture.id)
        controller.dismissAll()
        #expect(!controller.canQuit() && prompts == 2 && !controller.isEmpty && !card.copyFailed)
        controller.setUpload(nil, for: capture.id)
        controller.closeDueCards(at: .greatestFiniteMagnitude)
        #expect(!controller.isEmpty && !card.allowsToss())
        controller.setUpload(.finished(linkCopied: false), for: capture.id)
        controller.dismiss(capture.id)
        #expect(controller.isEmpty && controller.canQuit() && prompts == 2)
    }

    @Test func cancellingASwipeRestoresTheOnlyCardAndItsControls() throws {
        var configured = actions(succeeds: false)
        var prompts = 0
        configured.keepsHistory = { false }
        configured.unsavedCaptureDecision = { _ in prompts += 1; return .keepOpen }
        let (controller, capture) = try present(configured)
        defer { controller.remove(capture.id) }
        controller.holdForUnsavedScreenshot(capture.id, copyFailed: true)
        let view = try card(in: controller)
        view.applySwipePhase(.began, deltaX: 0, at: 1)
        view.applySwipePhase(.changed, deltaX: view.bounds.width * (view.slidesFromLeft ? -1 : 1), at: 1.2)
        view.applySwipePhase(.ended, deltaX: 0, at: 1.3)
        #expect(prompts == 1 && controller.item(capture.id) != nil)
        #expect(view.swipeTranslation == 0 && view.layer?.shadowOffset.width == 0)
        #expect(view.flyOff(over: 300) == nil && view.copyFailed)
    }

    @Test func failedCopyHoldsAcrossUndoButNotAfterExplicitDiscard() async throws {
        var prompts = 0
        try await QuickAccessHistoryFixture()(configure: { actions in
            actions.keepsHistory = { false }
            actions.unsavedCaptureDecision = { _ in prompts += 1; return .discard }
        }) { cards, make in
            let capture = try make()
            cards.insertIntoStack(capture)
            cards.holdForUnsavedScreenshot(capture.id, copyFailed: true)
            cards.perform(.moveToTrash, on: capture, keyed: true)
            #expect(cards.undoTrash())
            #expect(cards.pendingScreenshotRevisions.count == 1)
            cards.dismiss(capture.id)
            #expect(prompts == 1 && cards.isEmpty && cards.pendingScreenshotRevisions.isEmpty)
        }
    }

    @Test func recentlyClosedPrunesDeletedFilesAndClearsMissingSavedCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "QuickAccessFreshness-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let aliveURL = dir.appending(path: "alive.png")
        let deletedURL = dir.appending(path: "deleted.png")
        let missingSavedURL = dir.appending(path: "gone-saved.png")
        try Data([1, 2, 3]).write(to: aliveURL)
        try Data([4, 5, 6]).write(to: deletedURL)

        let base = try item()
        let alive = QuickAccessItem(
            id: UUID(), kind: .screenshot, fileURL: aliveURL, thumbnail: base.thumbnail,
            pixelWidth: 1, pixelHeight: 1, displayID: 0, savedURL: missingSavedURL
        )
        let deleted = QuickAccessItem(
            id: UUID(), kind: .screenshot, fileURL: deletedURL, thumbnail: base.thumbnail,
            pixelWidth: 1, pixelHeight: 1, displayID: 0
        )

        let controller = QuickAccessController(actions: actions(succeeds: true))
        defer { controller.dismissAll() }
        controller.add(alive)
        controller.add(deleted)
        controller.dismiss(alive.id)
        controller.dismiss(deleted.id)
        #expect(controller.isEmpty)

        // Delete the newest closed file from disk; restoring must skip it and restore the surviving card.
        try FileManager.default.removeItem(at: deletedURL)
        #expect(controller.hasRecentlyClosed)
        controller.restoreRecentlyClosed()
        #expect(controller.itemIDs == [alive.id])
        #expect(controller.item(alive.id)?.savedURL == nil)

        // Once the remaining file is also gone from disk, hasRecentlyClosed reports false and restore does nothing.
        controller.dismiss(alive.id)
        try FileManager.default.removeItem(at: aliveURL)
        #expect(!controller.hasRecentlyClosed)
        controller.restoreRecentlyClosed()
        #expect(controller.isEmpty)
    }

    @Test func translateMenuItemAppearsOnScreenshotsAndNotRecordings() throws {
        let controller = QuickAccessController(actions: actions(succeeds: true))
        defer { controller.dismissAll() }
        var translated: [UUID] = []
        controller.onTranslate = { translated.append($0.id) }

        let screenshot = try item()
        let recording = QuickAccessItem(
            id: UUID(), kind: .recording, fileURL: URL(filePath: "/tmp/clip.mp4"),
            thumbnail: screenshot.thumbnail, pixelWidth: 100, pixelHeight: 100, displayID: 0, duration: 5
        )
        controller.add(screenshot)
        let click = try rightClick()
        let shotCard = try card(in: controller)
        let shotMenu = try #require(shotCard.menu(for: click))
        let translateItem = try #require(shotMenu.items.first { $0.title == "Translate…" })
        _ = translateItem.target?.perform(translateItem.action, with: translateItem)
        #expect(translated == [screenshot.id])

        controller.dismissAll()
        controller.add(recording)
        let recCard = try #require(
            controller.stack?.subviews.compactMap { $0 as? CaptureCardView }.first { $0.item.id == recording.id }
        )
        let recMenu = try #require(recCard.menu(for: click))
        #expect(!recMenu.items.contains { $0.title == "Translate…" })
    }
}
