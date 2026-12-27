import AppKit
import OMSCore
import Testing
@testable import OMSUI

/// Copy Text on a Quick Access card: the card says what it copied, and stays.
@MainActor
@Suite(.serialized)
struct QuickAccessCopyTextTests {
    private func item() throws -> QuickAccessItem {
        try QuickAccessWindowTests.inMemoryItem(fileURL: URL(filePath: "/tmp/copy-text.png"))
    }

    private func actions() -> QuickAccessController.Actions {
        QuickAccessController.Actions(
            copy: { _ in true }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in false }, moveToTrash: { _ in }, closed: { _ in }
        )
    }

    @Test(arguments: [TextCopy.copied(characters: 42), .noText], [false, true])
    func theCardSaysWhatItCopiedAndStays(copy: TextCopy, keyed: Bool) async throws {
        var actions = actions()
        var closed = 0
        actions.closed = { _ in closed += 1 }
        actions.copyText = { _ in copy }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        var pointer = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        controller.stackPointerLocation = { pointer }
        let capture = try item()
        controller.add(capture)
        let card = try card(in: controller)
        if !keyed {
            let frame = try #require(controller.screenFrame(ofCard: capture.id))
            pointer = CGPoint(x: frame.midX, y: frame.midY)
        }
        controller.stack?.updatePointerHover()
        controller.perform(.copyText, on: capture, keyed: keyed)
        let deadline = ContinuousClock.now + .seconds(2)
        while card.notice == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(card.notice != nil)
        #expect(card.notice == copy.message)
        try await Task.sleep(for: .seconds(1.1))
        #expect(controller.item(capture.id) != nil)
        #expect(closed == 0)
    }

    /// A reading another copy overtook says nothing.
    @Test func anOvertakenCopyTextSaysNothing() async throws {
        var actions = actions()
        actions.copyText = { _ in .superseded }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        let capture = try item()
        controller.add(capture)
        controller.perform(.copyText, on: capture, keyed: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(try card(in: controller).notice == nil)
        #expect(controller.item(capture.id) != nil)
    }

    /// Asked again before the first reading ends, the card says only what the newer one came to.
    @Test func onlyTheLastCopyTextOnACardIsSaid() async throws {
        var actions = actions()
        var resumes: [CheckedContinuation<TextCopy, Never>] = []
        actions.copyText = { _ in await withCheckedContinuation { resumes.append($0) } }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        let capture = try item()
        controller.add(capture)
        let card = try card(in: controller)
        controller.perform(.copyText, on: capture, keyed: false)
        controller.perform(.copyText, on: capture, keyed: false)
        for _ in 0..<20 { await Task.yield() }
        try #require(resumes.count == 2)
        resumes[1].resume(returning: .noText)
        for _ in 0..<20 { await Task.yield() }
        #expect(card.notice == TextCopy.noText.message)
        resumes[0].resume(returning: .copied(characters: 3))
        for _ in 0..<20 { await Task.yield() }
        #expect(card.notice == TextCopy.noText.message)
    }

    /// Reading holds the card until the result, including across a trip to the Trash and back.
    @Test(arguments: [false, true])
    func aCardIsNotClosedByItselfWhileItsTextIsRead(undoTrash: Bool) async throws {
        let (started, announce) = AsyncStream<UUID>.makeStream()
        let (replies, reply) = AsyncStream<TextCopy>.makeStream()
        defer { announce.finish(); reply.finish() }
        var actions = actions()
        actions.copyText = { item in
            announce.yield(item.id)
            var iterator = replies.makeAsyncIterator()
            return await iterator.next() ?? .superseded
        }
        actions.preferences = { QuickAccessPreferences(closeAfter: 3, closeAction: .close) }
        let controller = QuickAccessController(actions: actions)
        QuickAccessWindowTests.fixLayout(of: controller)
        defer { controller.dismissAll() }
        let capture = try item()
        controller.add(capture)
        controller.perform(.copyText, on: capture, keyed: false)
        try #require(await waitForEvent(from: AsyncEventReader(started)) == capture.id)
        if undoTrash {
            controller.perform(.moveToTrash, on: capture, keyed: false)
            #expect(try card(in: controller).notice == CaptureDeletionWording(immediately: false).done)
            try #require(controller.undoTrash(capture.id))
            #expect(try card(in: controller).notice == nil)
        }
        controller.closeDueCards(at: .greatestFiniteMagnitude)
        #expect(controller.item(capture.id) != nil)
        let card = try card(in: controller)
        reply.yield(.copied(characters: 1))
        try await requireEventually { card.notice != nil }
        #expect(card.notice == TextCopy.copied(characters: 1).message)
        controller.closeDueCards(at: .greatestFiniteMagnitude)
        #expect(controller.item(capture.id) == nil)
    }
}
