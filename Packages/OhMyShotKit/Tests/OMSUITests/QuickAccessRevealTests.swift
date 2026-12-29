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
            // Closed in no order: what counts is when each was captured.
            for index in [2, 0, 3, 1] {
                cards.add(captures[index])
                cards.dismiss(captures[index].id)
            }
            for shown in 1...4 {
                now += 6
                cards.restoreRecentlyClosed()
                #expect(cards.visibleItems.map(\.id) == captures.prefix(shown).reversed().map(\.id))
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

        @Test func captureHistoryGoesOnWhereTheClosedCardsEnd() async throws {
            try await QuickAccessHistoryFixture().withHistory { cards, history, make in
                defer { cards.dismissAll() }
                let captures = try (1...3).map { try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100) }
                let newestFirst = history.items().map(\.id)
                #expect(Set(newestFirst) == Set(captures.map(\.id)))
                for shown in 1...3 {
                    #expect(cards.canRestoreRecentlyClosed)
                    cards.restoreRecentlyClosed()
                    #expect(cards.itemIDs == Set(newestFirst.prefix(shown)))
                }
                #expect(!cards.canRestoreRecentlyClosed)
            }
        }
    }
}
