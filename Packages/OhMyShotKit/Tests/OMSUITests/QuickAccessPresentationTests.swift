import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite
    struct QuickAccessPresentationTests {
        @Test(arguments: [false, true])
        func historyRestoreReinstatesPendingHolds(reading: Bool) async throws {
            let (gate, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            try await QuickAccessHistoryFixture().withHistory(configure: { actions in
                actions.preferences = { QuickAccessPreferences(closeAfter: 30) }
                actions.copyText = { _ in
                    for await _ in gate {}
                    return .copied(characters: 1)
                }
            }) { cards, history, make in
                defer { cards.dismissAll() }
                let item = try make()
                let entry = try #require(history.item(id: item.id))
                cards.add(item)
                if reading {
                    cards.perform(.copyText, on: item, keyed: false)
                } else {
                    #expect(cards.showFailure(.init(cause: .diskFull, summary: "Full", detail: "Full"), for: item.id))
                }
                cards.perform(.moveToTrash, on: item, keyed: false)
                cards.restore(entry, on: 0)
                cards.closeDueCards(at: .greatestFiniteMagnitude)
                #expect(cards.trashing.isEmpty && cards.item(item.id) != nil)
                if reading {
                    let card = try card(in: cards)
                    #expect(card.notice == nil)
                    release.finish()
                    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                    while card.notice == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                    #expect(card.notice == TextCopy.copied(characters: 1).message)
                } else {
                    #expect(try card(in: cards).notice == "Full")
                    cards.clearFailure(for: item.id)
                }
                cards.closeDueCards(at: .greatestFiniteMagnitude)
                #expect(cards.isEmpty)
            }
        }

        @Test func undoDiscardsTheTrashNoticeAndKeepsNewFeedbackThroughTheFade() async throws {
            let fixture = QuickAccessHistoryFixture()
            try await fixture { cards, make in
                defer { cards.dismissAll() }
                let item = try make()
                cards.add(item)
                let card = try card(in: cards)
                cards.perform(.moveToTrash, on: item, keyed: false)
                #expect(card.notice == CaptureDeletionWording(immediately: false).done)
                try #require(cards.undoTrash(item.id))
                #expect(card.notice == nil)
                #expect(cards.showFailure(.init(cause: .diskFull, summary: "Full", detail: "Full"), for: item.id))
                #expect(card.notice == "Full")
                try await Task.sleep(for: .milliseconds(250))
                #expect(card.notice == "Full")
            }
        }

        @Test func edgeSlidesCannotRestoreAnOutdatedFrame() async throws {
            var preferences = QuickAccessPreferences(corner: .bottomRight, autoHidesAtEdge: true)
            try await QuickAccessHistoryFixture()(configure: { actions in
                actions.preferences = { preferences }
            }) { cards, make in
                defer { cards.dismissAll() }
                cards.edgeSlideDuration = 0.05
                cards.edgeHideInitialDelay = .seconds(60)
                cards.edgeHideLeaveDelay = .seconds(60)
                cards.add(try make())
                let stack = try #require(cards.stack)
                let panel = try #require(stack.window)
                cards.tuckToEdge(animated: true)
                preferences.size = .large
                cards.preferencesChanged()
                let tucked = panel.frame
                try await Task.sleep(for: .milliseconds(120))
                #expect(cards.isTuckedAtEdge && stack.clipsToBounds)
                #expect(panel.frame == tucked)
                cards.untuckFromEdge(animated: true)
                cards.add(try make())
                let expanded = panel.frame
                try await Task.sleep(for: .milliseconds(120))
                #expect(!cards.isTuckedAtEdge && !stack.clipsToBounds)
                #expect(panel.frame == expanded)
                #expect(panel.frame.height == CardStackView.height(for: cards.visibleItems, size: .large))
            }
        }

        @Test func uploadFeedbackNeedsAnotherSurfaceUntilTheStackIsRevealed() async throws {
            try await QuickAccessHistoryFixture()(configure: { actions in
                actions.preferences = { QuickAccessPreferences(autoHidesAtEdge: true) }
            }) { cards, make in
                defer { cards.dismissAll() }
                let item = try make()
                cards.edgeSlideDuration = 0
                cards.edgeHideInitialDelay = .milliseconds(20)
                cards.add(item)
                cards.setUpload(.uploading(fraction: 0.5), for: item.id)
                let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                while !cards.isTuckedAtEdge, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                #expect(cards.isTuckedAtEdge)
                cards.setUpload(.failed(message: "Failed"), for: item.id)
                #expect(!cards.hasVisibleCard(for: item.id))
                cards.setUpload(.finished(linkCopied: false), for: item.id)
                #expect(!cards.hasVisibleCard(for: item.id))
                cards.untuckFromEdge(animated: false)
                #expect(cards.hasVisibleCard(for: item.id))
            }
        }
    }
}
