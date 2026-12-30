import AppKit
import CoreGraphics
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// Settings › Quick Access › Customize Buttons…: a card shows the buttons chosen, in the order chosen, where
/// `CardControlLayout` puts them, and the stack gives every card what Settings chose.
@MainActor
struct QuickAccessCardButtonsTests {
    private func item(kind: HistoryItem.Kind = .screenshot) throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: UUID(), kind: kind, fileURL: URL(filePath: "/tmp/none.png"), thumbnail: try #require(context.makeImage()),
            pixelWidth: 1200, pixelHeight: 800, displayID: 0
        )
    }

    /// A card 172 pt tall, with room for four buttons a side and a destination to upload to, under the pointer.
    private func card(_ buttons: ItemLayout, kind: HistoryItem.Kind = .screenshot) throws -> CaptureCardView {
        let card = CaptureCardView(item: try item(kind: kind), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 172)
        card.uploadMenu = { .upload }
        card.buttons = buttons
        card.setHovering(true)
        card.layout()
        return card
    }

    /// The side buttons showing, below the corner buttons, from the top.
    private func sideButtons(of card: CaptureCardView) -> [CardButton] {
        card.subviews.compactMap { $0 as? CardButton }
            .filter { !$0.isHidden && $0.frame.minY > CardControlLayout.inset }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    /// Their names down the side under Close, and down the side under More.
    private func sides(of card: CaptureCardView) -> (underClose: [String], underMore: [String]) {
        let shown = sideButtons(of: card)
        return (shown.filter { $0.frame.midX < card.bounds.midX }.map(\.title), shown.filter { $0.frame.midX > card.bounds.midX }.map(\.title))
    }

    /// The capsules showing in the middle, from the top.
    private func capsules(of card: CaptureCardView) -> [String] {
        card.actions.arrangedSubviews.compactMap { $0 as? CardButton }.filter { !$0.isHidden }.map(\.title)
    }

    @Test(arguments: ["mp4", "mov", "gif", "m4a", "png"])
    func onlyMovieThumbnailsOfferContinuation(suffix: String) throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString).appendingPathExtension(suffix)
        try Data("first version".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let capture = QuickAccessItem(id: UUID(), kind: suffix == "png" ? .screenshot : .recording,
                                      fileURL: url, thumbnail: try item().thumbnail,
                                      pixelWidth: 320, pixelHeight: 180, displayID: 0)
        let card = CaptureCardView(item: capture, size: .medium)
        let menu = try #require(card.menu(for: try rightClick()))
        let resume = menu.items.first { $0.title == "Continue Recording…" }
        #expect((resume != nil) == (capture.media == .movie))
        guard let resume, let action = resume.action else { return }
        var calls = 0
        card.onCommand = { _ in calls += 1 }
        #expect(NSApplication.shared.sendAction(action, to: resume.target, from: resume))
        #expect(calls == 1)
        try Data("replacement".utf8).write(to: url, options: .atomic)
        #expect(NSApplication.shared.sendAction(action, to: resume.target, from: resume))
        #expect(calls == 1, "A menu opened on the original must not continue a replacement")
    }

    @Test func untouchedACardShowsTheButtonsItAlwaysHad() throws {
        let card = try card(ItemLayout())
        #expect(capsules(of: card) == ["Copy", "Save"])
        let sides = sides(of: card)
        #expect(sides.underClose == ["Annotate", "Pin to Screen", "Upload"])
        #expect(sides.underMore == ["Recognize Text", "Move to Trash"])
        // Copy says it copied itself, under the pointer.
        card.showCopied()
        #expect(card.notice == nil)
    }

    @Test func aCardShowsTheButtonsChosenInTheOrderChosen() throws {
        let card = try card(ItemLayout(order: ["save", "copy", "share", "annotate"], hidden: ["pin"], shown: ["share", "airDrop"]))
        #expect(capsules(of: card) == ["Save", "Copy"])
        let sides = sides(of: card)
        #expect(sides.underClose == ["Share…", "Annotate", "Upload"])
        #expect(sides.underMore == ["Recognize Text", "Move to Trash", "AirDrop"])
        // Each names itself beside it, into the card.
        for button in sideButtons(of: card) {
            #expect(button.hoverTagEdge == (button.frame.midX < card.bounds.midX ? .maxX : .minX))
        }
        let airDrop = try #require(sideButtons(of: card).first { $0.title == "AirDrop" })
        #expect(airDrop.action.map(NSStringFromSelector) == "airDropClicked")
        let share = try #require(sideButtons(of: card).first { $0.title == "Share…" })
        #expect(share.action.map(NSStringFromSelector) == "shareClicked")
    }

    /// A recording has no Pin or Recognize Text, but can be shared.
    @Test func aRecordingHasItsOwnButtons() throws {
        let card = try card(ItemLayout(shown: ["airDrop"]), kind: .recording)
        let sides = sides(of: card)
        #expect(sides.underClose == [card.item.openTitle, "Upload"])
        #expect(sides.underMore == ["Move to Trash", "AirDrop"])
    }

    /// Buttons chosen while the pointer is over the card show at once.
    @Test func buttonsChosenUnderThePointerShowAtOnce() throws {
        let card = try card(ItemLayout())
        card.buttons = ItemLayout(hidden: ["save", "recognizeText"], shown: ["share"])
        card.layout()
        #expect(capsules(of: card) == ["Copy"])
        let sides = sides(of: card)
        #expect(sides.underClose == ["Annotate", "Pin to Screen", "Upload"])
        #expect(sides.underMore == ["Move to Trash", "Share…"])
    }

    /// Without Copy on the card, a copy is said in the notice under the pointer, the capsules making way for it.
    @Test func aCardWithoutCopyStillSaysItCopied() throws {
        let card = try card(ItemLayout(hidden: ["copy"]))
        #expect(capsules(of: card) == ["Save"])
        card.showCopied()
        #expect(card.notice == "Copied")
        #expect(card.actions.isHidden)
    }

    @Test(arguments: [false, true])
    func aFailureReplacingCopyFeedbackRestoresTheHoveredControls(copyHidden: Bool) throws {
        let card = try card(ItemLayout(hidden: copyHidden ? ["copy"] : []))
        let failure = ExportFailure(cause: .diskFull, summary: "Full", detail: "Disk full")
        if copyHidden { card.showCopied() } else { card.showTextCopy(.copied(characters: 8)) }
        #expect(card.actions.isHidden && card.notice != nil)
        card.failure = failure
        #expect(!card.actions.isHidden && card.notice == nil)
        #expect(card.saveButton.toolTip == failure.detail)
        #expect(card.copyButton.isHidden == copyHidden)
        #expect(card.accessibilityValue() as? String == failure.summary)

        card.showTextCopy(.noText)
        #expect(card.actions.isHidden)
        card.failure = nil
        #expect(!card.actions.isHidden && card.notice == nil)
        #expect(card.saveButton.toolTip == nil)

        card.showTextCopy(.noText)
        card.isTrashing = true
        card.failure = failure
        #expect(card.actions.isHidden)
        #expect(card.notice == CaptureDeletionWording(immediately: false).done)
        #expect(card.accessibilityCustomActions()?.map(\.name) == [String(localized: "Undo", bundle: .module)])
        card.isTrashing = false
        #expect(card.notice == failure.summary)
        card.setHovering(true)
        #expect(!card.actions.isHidden && card.notice == nil)
    }

    /// The menu has AirDrop beside Share…, so a button a short card has no room for is still at hand.
    @Test func theMenuOffersAirDropBesideShare() throws {
        let card = try card(ItemLayout())
        let click = try rightClick()
        let titles = try #require(card.menu(for: click)).items.map(\.title)
        let share = try #require(titles.firstIndex(of: "Share…"))
        #expect(titles[share + 1] == "AirDrop")
    }

    @Test func editingReplacesCopyLinkWithUploadCurrentVersionInTheMenuAndVoiceOver() throws {
        let card = try card(ItemLayout())
        let click = try rightClick()
        card.hasLink = { true }
        #expect(card.menu(for: click)?.items.contains { $0.title == "Copy Link" } == true)
        card.hasLink = { false }
        card.offersCurrentVersion = { true }
        let menu = try #require(card.menu(for: click)).items.map(\.title)
        let spoken = try #require(card.accessibilityCustomActions()).map(\.name)
        for titles in [menu, spoken] {
            #expect(titles.contains("Upload Current Version"))
            #expect(!titles.contains("Copy Link"))
        }
    }

    /// The buttons Settings choose reach every card, those showing and those to come.
    @Test func theStackGivesEveryCardTheButtonsChosen() throws {
        let stack = CardStackView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let first = try item()
        stack.show([first], entering: nil)
        let chosen = ItemLayout(hidden: ["save"], shown: ["share"])
        stack.buttons = chosen
        stack.show([first, try item()], entering: nil)
        let cards = stack.subviews.compactMap { $0 as? CaptureCardView }
        #expect(cards.count == 2)
        #expect(cards.allSatisfy { $0.buttons == chosen })
    }

    /// Customize Buttons… is found by its name, and by the buttons people look for.
    @Test func customizeButtonsIsFound() {
        #expect(SettingsTab.found("Customize Buttons").first?.tab == .quickAccess)
        #expect(SettingsTab.quickAccess.row(matching: "Customize Buttons") == "Buttons")
        #expect(SettingsTab.quickAccess.row(matching: "AirDrop") == "Buttons")
        #expect(SettingsTab.quickAccess.row(matching: "share") == "Buttons")
    }

    /// A card with its buttons put spot by spot, under the pointer.
    private func card(
        _ spots: [CardSpots.Spot: CardSpots.Tool], kind: HistoryItem.Kind = .screenshot, width: CGFloat = 220, height: CGFloat = 172
    ) throws -> CaptureCardView {
        let card = CaptureCardView(item: try item(kind: kind), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: width, height: height)
        card.uploadMenu = { .upload }
        card.spots = CardSpots(spots)
        card.setHovering(true)
        card.layout()
        card.actions.layoutSubtreeIfNeeded()
        return card
    }

    private func button(_ title: String, of card: CaptureCardView) -> CardButton? {
        (card.subviews + card.actions.arrangedSubviews).compactMap { $0 as? CardButton }.first { $0.title == title }
    }

    /// A click on the picture does what Settings chose, a second one no more, and gives the card the keys where the capture
    /// has no such tool or nothing was chosen.
    @Test func aClickOnThePictureDoesWhatWasChosen() throws {
        for (picture, kind, commands, focuses) in [
            (CardSpots.Tool.annotate, HistoryItem.Kind.screenshot, [CardCommand.annotate], 0),
            (.pin, .recording, [.annotate], 1), (nil, .screenshot, [.annotate], 1),
        ] as [(CardSpots.Tool?, HistoryItem.Kind, [CardCommand], Int)] {
            let card = try card([.leading1: .close], kind: kind)
            card.spots?.picture = picture
            var sent: [CardCommand] = [], focused = 0
            card.onCommand = { sent.append($0) }
            card.onFocus = { focused += 1 }
            try clickPicture(of: card, clicks: 1)
            try clickPicture(of: card, clicks: 2)
            #expect(sent == commands && focused == focuses)
        }
    }

    private func clickPicture(of card: CaptureCardView, clicks: Int) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 110, y: 40), modifierFlags: [], timestamp: Double(clicks), windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            ))
            if type == .leftMouseDown { card.mouseDown(with: event) } else { card.mouseUp(with: event) }
        }
    }

    @Test func theSheetFitsAllButtonSizesAndNamesEveryTool() throws {
        let scratch = UITestPreferences()
        let settings = SettingsStore(defaults: try scratch.make())
        for size in CardSpots.ButtonSize.allCases {
            var spots = CardSpots.standard(for: ItemLayout())
            spots.buttonSize = size
            settings.quickAccessSpots = spots
            let host = NSHostingView(rootView: QuickAccessButtonsSheet(settings: settings))
            let fit = host.fittingSize
            #expect(fit.height > 350 && fit.height < 690)
            #expect(fit.width > 380 && fit.width < 650)
            host.setFrameSize(fit)
            host.layoutSubtreeIfNeeded()
        }
        for term in ["Button Size", "Button Color", "Button Background", "Click on Picture"] {
            #expect(SettingsTab.quickAccess.row(matching: term) == "Buttons")
        }
        for tool in CardSpots.Tool.allCases {
            #expect(!tool.title().isEmpty)
            #expect(tool.symbol() != "questionmark")
        }
    }

    @Test func aToolIsACapsuleInTheMiddleAndRoundOnAnEdge() throws {
        let card = try card([.middle1: .pin, .leading3: .copy, .topCenter: .print, .trailing1: .close])
        let pin = try #require(button("Pin to Screen", of: card))
        #expect(pin.style == .pill)
        #expect(pin.shortTitle == "Pin")
        #expect(pin.superview === card.actions)
        #expect(!pin.isHidden)
        #expect(card.actions.frame.midX == card.bounds.midX)
        let copy = try #require(button("Copy", of: card))
        #expect(copy.style == .round)
        #expect(copy.superview === card)
        #expect(!copy.isHidden)
        #expect(copy.frame.minX == CardControlLayout.inset)
        #expect(try #require(button("Close", of: card)).frame.maxX == card.bounds.maxX - CardControlLayout.inset)
        let print = try #require(button("Print…", of: card))
        #expect(print.frame.midX == card.bounds.midX && print.action.map(NSStringFromSelector) == "printClicked")
        // Copy says it copied itself, on whichever spot it stands.
        card.showCopied()
        #expect(card.notice == nil && copy.title == "Copied")

        // Moved while the pointer is over the card, each takes its new shape at once.
        card.spots = CardSpots([.middle1: .copy, .leading1: .pin])
        card.layout()
        #expect(copy.style == .pill)
        #expect(copy.superview === card.actions)
        #expect(!copy.isHidden)
        #expect(pin.style == .round)
        #expect(pin.superview === card)
        #expect(!pin.isHidden)
        #expect(pin.shortTitle == nil)
        #expect(print.isHidden)
    }

    @Test func closeAndMoreCanBeMovedOrLeftOff() throws {
        let card = try card([.middle1: .copy])
        for title in ["Close", "More", "Save"] {
            #expect(button(title, of: card)?.isHidden != false)
        }
        card.setCountdown((remaining: 4, interval: 8))
        #expect(!card.isCountdownRingVisible)
        // The menu still has what was left off.
        let titles = try #require(card.menu(for: try rightClick())).items.map(\.title)
        #expect(titles.contains("Close") && titles.contains("Save"))

        card.spots = CardSpots([.bottomCenter: .close])
        card.layout()
        #expect(card.isCountdownRingVisible)
        card.spots = CardSpots([.middle2: .close])
        card.layout()
        #expect(!card.isCountdownRingVisible)
    }

    @Test func aRecordingLeavesOffWhatItHasNot() throws {
        let card = try card([.middle1: .pin, .leading1: .recognizeText, .leading2: .print, .leading3: .copyText, .leading4: .upload], kind: .recording)
        for title in ["Pin to Screen", "Recognize Text", "Print…", "Copy Text"] {
            #expect(button(title, of: card)?.isHidden != false)
        }
        #expect(button("Upload", of: card)?.isHidden == false)
        card.upload = .uploading(fraction: 0.5)
        card.layout()
        #expect(button("Upload", of: card)?.isHidden == true)
    }

    @Test func resettingWhileAwayRestoresBothCapsules() throws {
        let card = try card([.leading1: .copy, .middle2: .save])
        card.spots?.buttonSize = .extraLarge
        card.layout()
        card.setHovering(false)
        card.spots = nil
        card.layout()
        card.setHovering(true)
        card.layout()
        for button in [card.copyButton, card.saveButton] {
            #expect(button.alphaValue == 1)
            #expect(!button.isHidden)
            #expect(button.pillHeight == 30)
            #expect(button.superview === card.actions)
        }
    }

    @Test func aResizedUploadBadgeYieldsItsSpotWhenItFades() async throws {
        let card = try card([.topCenter: .close])
        card.setCountdown((remaining: 4, interval: 8))
        card.upload = .finished(linkCopied: true)
        card.layout()
        let close = try #require(button("Close", of: card))
        let badge = try #require(card.subviews.compactMap { $0 as? CardUploadBadge }.first)
        card.frame.size.width = 400
        card.layout()
        #expect(close.isHidden)
        #expect(!card.isCountdownRingVisible)
        card.upload = nil
        card.layoutSubtreeIfNeeded()
        try await requireEventually { badge.isHidden }
        card.layoutSubtreeIfNeeded()
        #expect(!close.isHidden)
        #expect(card.isCountdownRingVisible)
    }

    /// Taken back, the spots give way to the card's own arrangement.
    @Test func withoutSpotsTheCardArrangesItself() throws {
        let card = try card([.middle1: .pin, .leading1: .copy, .trailing5: .close, .middle2: .quickLook])
        card.spots = nil
        card.layout()
        card.actions.layoutSubtreeIfNeeded()
        #expect(capsules(of: card) == ["Copy", "Save"])
        let sides = sides(of: card)
        #expect(sides.underClose == ["Annotate", "Pin to Screen", "Upload"])
        #expect(sides.underMore == ["Recognize Text", "Move to Trash"])
        #expect(button("Quick Look", of: card)?.isHidden == true)
        #expect(button("Close", of: card)?.frame.origin == CGPoint(x: 8, y: 8))
    }
}
