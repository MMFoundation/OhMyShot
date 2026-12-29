import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

/// Where a person put a Quick Access card's buttons, and where those spots stand on cards of every size.
struct CardSpotsTests {
    @Test func assigningAToolThatStandsElsewhereSwapsTheSpots() {
        var spots = CardSpots([.leading1: .close, .trailing1: .more])
        spots.assign(.more, to: .leading1)
        #expect(spots == CardSpots([.leading1: .more, .trailing1: .close]))
        spots.assign(.close, to: .middle1)
        #expect(spots == CardSpots([.leading1: .more, .middle1: .close]))
        spots.assign(.pin, to: .middle1)
        #expect(spots == CardSpots([.leading1: .more, .middle1: .pin]))
        spots.assign(nil, to: .leading1)
        #expect(spots == CardSpots([.middle1: .pin]))
    }

    @Test func aToolStandsInOneSpotAndUnknownNamesArePassedOver() {
        #expect(CardSpots([.leading1: .copy, .middle1: .copy]).tools == [.leading1: .copy])
        let spots = CardSpots(rawValues: ["topCenter": "save", "nowhere": "copy", "middle1": "nothing"])
        #expect(spots == CardSpots([.topCenter: .save]))
        #expect(CardSpots(rawValues: spots.rawValues) == spots)
    }

    @Test func theClickOnThePictureIsKeptBesideTheSpots() {
        let spots = CardSpots([.middle1: .annotate], picture: .annotate, buttonSize: .large)
        #expect(spots[.middle1] == .annotate && spots.picture == .annotate)
        #expect(CardSpots(rawValues: spots.rawValues) == spots)
        #expect(CardSpots(picture: .more).picture == nil && CardSpots(rawValues: ["picture": "nothing"]).picture == nil)
    }

    @Test func theButtonsLookIsKeptBesideTheSpots() {
        var spots = CardSpots([.leading1: .close])
        #expect(spots.rawValues == ["leading1": "close"])
        spots.hasLightButtons = true
        spots.hasSolidButtons = true
        #expect(CardSpots(rawValues: spots.rawValues) == spots)
    }

    @Test func theStartingSpotsAreTheCardsOwnLook() {
        #expect(CardSpots.standard(for: ItemLayout()) == CardSpots([
            .leading1: .close, .leading2: .annotate, .leading4: .pin, .leading5: .upload,
            .trailing1: .more, .trailing3: .recognizeText, .trailing5: .trash,
            .middle1: .copy, .middle2: .save,
        ]))
        let chosen = CardSpots.standard(for: ItemLayout(order: ["save", "copy"], hidden: ["pin"], shown: ["airDrop", "share"]))
        #expect(chosen[.middle1] == .save && chosen[.middle2] == .copy)
        #expect(Set(chosen.tools.values) == [.close, .more, .copy, .save, .annotate, .upload, .recognizeText, .trash, .airDrop, .share])
    }

    @Test @MainActor func settingsKeepTheSpots() throws {
        let suite = "CardSpotsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.quickAccessSpots == nil && settings.quickAccessPreferences.spots == nil)
        let spots = CardSpots([.topCenter: .close, .middle1: .copyText])
        settings.quickAccessSpots = spots
        #expect(SettingsStore(defaults: defaults).quickAccessSpots == spots)
        #expect(settings.quickAccessPreferences.spots == spots)
        // Every spot emptied stays chosen.
        settings.quickAccessSpots = CardSpots()
        #expect(SettingsStore(defaults: defaults).quickAccessSpots == CardSpots())
        settings.quickAccessSpots = nil
        #expect(SettingsStore(defaults: defaults).quickAccessSpots == nil)
    }

    @Test func noButtonsOverlapOrLeaveTheCard() {
        var generator = SeededGenerator(state: 7)
        var arrangements: [Set<CardSpots.Spot>] = [Set(CardSpots.Spot.allCases), []]
        arrangements += (0..<20).map { _ in Set(CardSpots.Spot.allCases.filter { _ in Bool.random(using: &generator) }) }
        let tallest = QuickAccessSize(width: QuickAccessSize.widest).tallest
        for width in stride(from: CGFloat(180), through: 400, by: 11) {
            for height in Array(stride(from: CGFloat(100), through: tallest, by: 3)) + [tallest] {
                let card = CGRect(x: 0, y: 0, width: width, height: height)
                for (index, occupied) in arrangements.enumerated() {
                    let scale = CardSpots.ButtonSize.allCases[(index + Int(height)) % 4].scale
                    let frames = CardSpotLayout.frames(in: card.size, occupied: occupied, pillWidth: width < 210 ? 96 : 112, scale: scale)
                    let list = Array(frames.values)
                    let overlaps = list.indices.contains { index in list[(index + 1)...].contains { list[index].intersects($0) } }
                    #expect(!overlaps && list.allSatisfy(card.contains), "\(width)×\(height) ×\(scale) \(occupied) \(frames)")
                    #expect(Set(frames.keys).isSubset(of: occupied))
                    #expect(occupied.isDisjoint(with: CardSpots.Spot.middle) || frames.keys.contains { CardSpots.Spot.middle.contains($0) })
                }
            }
        }
    }

    @Test func sparseMiddlePositionsFollowThePreviewWhenTheyFit() {
        let size = CGSize(width: 240, height: 172)
        let preview = CardSpotLayout.frames(in: size, occupied: Set(CardSpots.Spot.allCases), pillWidth: 112)
        for spot in CardSpots.Spot.middle {
            let actual = CardSpotLayout.frames(in: size, occupied: [spot], pillWidth: 112)
            #expect(actual[spot]?.midY == preview[spot]?.midY)
        }
    }

    @Test func pictureClicksCannotDeleteOrUploadCaptures() {
        for tool in [CardSpots.Tool.trash, .upload, .close] {
            #expect(!CardSpots.pictureTools.contains(tool))
            #expect(CardSpots(rawValues: ["picture": tool.rawValue]).picture == nil)
            var spots = CardSpots()
            spots.picture = tool
            #expect(spots.picture == nil)
        }
    }

    @Test func aShortCardKeepsTheCorners() {
        let all = Set(CardSpots.Spot.allCases)
        let short = CardSpotLayout.frames(in: CGSize(width: 180, height: 100), occupied: all, pillWidth: 96)
        #expect(CardSpots.Spot.leading.filter { short[$0] != nil } == [.leading1, .leading3, .leading5])
        let tall = CardSpotLayout.frames(in: CGSize(width: 240, height: 172), occupied: all, pillWidth: 112)
        #expect(tall.count == all.count)
        #expect(tall[.leading1]?.minY == 8 && tall[.leading5]?.maxY == 164)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 33)
    }
}
