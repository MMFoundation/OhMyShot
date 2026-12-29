import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    /// Restore Recently Closed, called again and again: one more capture each time, further back.
    @MainActor
    @Suite(.serialized)
    struct QuickAccessRevealTests {
        private func item(_ age: TimeInterval) throws -> QuickAccessItem {
            let file = URL.temporaryDirectory.appending(path: "\(UUID()).png")
            try Data([1]).write(to: file)
            let base = try QuickAccessWindowTests.inMemoryItem(fileURL: file, width: 1_000, height: 100)
            return QuickAccessItem(
                id: base.id, fileURL: file, thumbnail: base.thumbnail, pixelWidth: 1_000, pixelHeight: 100, displayID: 0,
                createdAt: Date(timeIntervalSince1970: 1_000_000 - age)
            )
        }

        @Test func eachCallStacksAnOlderCaptureOnTopAndTheyLeaveTogether() throws {
            var actions = QuickAccessWindowTests.inertActions(succeeds: false)
            actions.preferences = { QuickAccessPreferences(closeAfter: 10) }
            let cards = QuickAccessController(actions: actions)
            cards.maximumCards = 2
            QuickAccessWindowTests.fixLayout(of: cards)
            defer { cards.dismissAll() }
            var now: TimeInterval = 0
            cards.clock = { now }
            let captures = try (0..<4).map { try item(TimeInterval($0)) }
            defer { for capture in captures { try? FileManager.default.removeItem(at: capture.fileURL) } }
            // The last closed card comes back first. Once visible, older captures sit above newer ones.
            for index in [2, 0, 3, 1] {
                cards.add(captures[index])
                cards.dismiss(captures[index].id)
            }
            let order = [1, 3, 0, 2]
            for shown in 1...4 {
                now += 6
                cards.restoreRecentlyClosed()
                let expected = order.prefix(shown).sorted(by: >).map { captures[$0].id }
                #expect(cards.visibleItems.map(\.id) == expected)
                #expect(cards.overflowItems.isEmpty)
            }
            now += 9
            cards.closeDueCards(at: now)
            #expect(cards.itemIDs.count == 4)
            now += 1
            cards.closeDueCards(at: now)
            #expect(cards.isEmpty)
            cards.restoreRecentlyClosed()
            #expect(cards.itemIDs == [captures[0].id])
        }

        @Test func restoreNeverRevealsACaptureThatHadNoCard() async throws {
            try await QuickAccessHistoryFixture().withHistory(configure: { $0.closed = { _ in } }) { cards, _, make in
                defer { cards.dismissAll() }
                let closed = try make()
                cards.add(closed)
                cards.dismiss(closed.id)
                _ = try make()
                cards.restoreRecentlyClosed()
                #expect(cards.itemIDs == [closed.id])
                #expect(!cards.canRestoreRecentlyClosed)
                cards.restoreRecentlyClosed()
                #expect(cards.itemIDs == [closed.id])
            }
        }

        @Test func restoringPendingTrashAlsoRenewsTheOtherCards() async throws {
            try await QuickAccessHistoryFixture()(configure: {
                $0.preferences = { QuickAccessPreferences(closeAfter: 10) }
            }) { cards, make in
                defer { cards.dismissAll() }
                var now: TimeInterval = 0
                cards.clock = { now }
                let first = try make(), second = try make()
                cards.add(first)
                cards.add(second)
                now = 9
                cards.perform(.moveToTrash, on: second, keyed: false)
                try #require(!cards.trashing.isEmpty)
                cards.restoreRecentlyClosed()
                #expect(cards.trashing.isEmpty)
                now = 11
                cards.closeDueCards(at: now)
                #expect(cards.itemIDs == [first.id, second.id])
                now = 19
                cards.closeDueCards(at: now)
                #expect(cards.isEmpty)
            }
        }

        @Test func aHeldCountdownStillHasItsFullIntervalWhenReleased() throws {
            var actions = QuickAccessWindowTests.inertActions(succeeds: false)
            actions.preferences = { QuickAccessPreferences(closeAfter: 10) }
            let cards = QuickAccessController(actions: actions)
            QuickAccessWindowTests.fixLayout(of: cards)
            defer { cards.dismissAll() }
            var now: TimeInterval = 0
            cards.clock = { now }
            let old = try item(1), fresh = try item(0)
            defer { for capture in [old, fresh] { try? FileManager.default.removeItem(at: capture.fileURL) } }
            cards.add(old)
            cards.dismiss(old.id)
            cards.add(fresh)
            now = 9
            cards.select(fresh.id)
            cards.restoreRecentlyClosed()
            now = 20
            cards.closeDueCards(at: now)
            #expect(cards.itemIDs == [fresh.id])
            cards.select(nil)
            now += 9
            cards.closeDueCards(at: now)
            #expect(cards.itemIDs == [fresh.id])
            now += 1
            cards.closeDueCards(at: now)
            #expect(cards.isEmpty)
        }

        @Test func theRestoredCardIsVisibleEvenOnAShortDisplay() throws {
            let cards = QuickAccessController(actions: QuickAccessWindowTests.inertActions(succeeds: false))
            QuickAccessWindowTests.fixLayout(of: cards)
            cards.availableStackHeight = { _ in 1 }
            let old = try item(1), fresh = try item(0)
            defer {
                cards.dismissAll()
                for capture in [old, fresh] { try? FileManager.default.removeItem(at: capture.fileURL) }
            }
            cards.add(old)
            cards.dismiss(old.id)
            cards.add(fresh)
            cards.restoreRecentlyClosed()
            #expect(cards.visibleItems.map(\.id) == [old.id])
            #expect(cards.overflowItems.map(\.id) == [fresh.id])
        }
    }
}
