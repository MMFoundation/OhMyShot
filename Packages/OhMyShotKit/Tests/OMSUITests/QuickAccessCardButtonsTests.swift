import AppKit
import CoreGraphics
import Foundation
import OMSCore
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

    /// Customize Buttons… lists every button once, by the name the layout keeps it under, in its own order.
    @Test func theSheetListsEveryButtonByItsName() {
        #expect(QuickAccessButtonsSheet.capsules.map(\.id) == CardControlLayout.Capsule.allCases.map(\.rawValue))
        let sides = QuickAccessButtonsSheet.sides(deletesImmediately: false)
        #expect(sides.map(\.id) == CardControlLayout.Extra.allCases.map(\.rawValue))
        #expect(sides.filter(\.hiddenByDefault).map(\.id) == ["airDrop", "share"])
        #expect(sides.first { $0.id == "trash" }?.title == "Move to Trash")
        #expect(QuickAccessButtonsSheet.sides(deletesImmediately: true).first { $0.id == "trash" }?.title == "Delete")
    }
}
