import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

/// Settings › Quick Access › Customize Buttons…: which buttons a Quick Access card shows, and where those down its sides
/// stand.
struct CardButtonsLayoutTests {
    private typealias Layout = CardControlLayout
    private typealias Slot = CardControlLayout.Slot

    private let leading = (0..<4).map { Slot(side: .leading, row: $0) }
    private let trailing = (0..<4).map { Slot(side: .trailing, row: $0) }

    private func arrangement(_ layout: ItemLayout, onRecording: Bool = false, uploads: Bool = true) -> [Layout.Extra] {
        Layout.arrangement(of: Layout.available(onRecording: onRecording, uploads: uploads), in: layout)
    }

    private func places(_ arrangement: [Layout.Extra], onRecording: Bool = false) -> [Slot?] {
        arrangement.map { Layout.place(of: $0, onRecording: onRecording, arrangement: arrangement) }
    }

    /// Left as it is, a card has the buttons it always had, where it always had them: a screenshot's editor, Pin, and
    /// Upload under Close and Recognize Text and Trash under More; a recording's editor and Upload under Close and Trash
    /// under More. Without a destination only Upload goes.
    @Test func untouchedACardKeepsItsButtonsInTheirPlaces() {
        let screenshot = arrangement(ItemLayout())
        #expect(screenshot == [.annotate, .pin, .upload, .recognizeText, .trash])
        #expect(places(screenshot) == [leading[0], leading[1], leading[2], trailing[0], trailing[1]])
        #expect(screenshot == Layout.defaultArrangement(onRecording: false))

        let withoutDestination = arrangement(ItemLayout(), uploads: false)
        #expect(withoutDestination == [.annotate, .pin, .recognizeText, .trash])
        #expect(places(withoutDestination) == [leading[0], leading[1], trailing[0], trailing[1]])

        let recording = arrangement(ItemLayout(), onRecording: true)
        #expect(recording == [.annotate, .upload, .trash])
        #expect(places(recording, onRecording: true) == [leading[0], leading[1], trailing[0]])
        #expect(recording == Layout.defaultArrangement(onRecording: true))
        let plainRecording = arrangement(ItemLayout(), onRecording: true, uploads: false)
        #expect(places(plainRecording, onRecording: true) == [leading[0], trailing[0]])

        #expect(Layout.capsules(in: ItemLayout()) == [.copy, .save])
    }

    /// AirDrop and Share… are left out until chosen; chosen, they come after Trash, and seven buttons stand four under
    /// Close and three under More. A recording can share too.
    @Test func airDropAndShareShowOnceChosen() {
        var layout = ItemLayout()
        layout.set("airDrop", shown: true, hiddenByDefault: true)
        layout.set("share", shown: true, hiddenByDefault: true)
        let all = arrangement(layout)
        #expect(all == [.annotate, .pin, .upload, .recognizeText, .trash, .airDrop, .share])
        #expect(places(all) == Array(leading[0...3]) + Array(trailing[0...2]))
        #expect(arrangement(layout, onRecording: true, uploads: false) == [.annotate, .trash, .airDrop, .share])
        #expect(arrangement(ItemLayout(hidden: ["airDrop", "share"])) == Layout.defaultArrangement(onRecording: false))
    }

    /// The buttons take places in the order chosen, the first half under Close, and close up over those left out.
    @Test func theButtonsGoInTheOrderChosenAndCloseUpOverOnesLeftOut() {
        let layout = ItemLayout(
            order: ["copy", "save", "share", "annotate", "pin", "upload", "recognizeText", "trash", "airDrop"],
            hidden: ["pin"], shown: ["share"]
        )
        let chosen = arrangement(layout)
        #expect(chosen == [.share, .annotate, .upload, .recognizeText, .trash])
        #expect(places(chosen) == [leading[0], leading[1], leading[2], trailing[0], trailing[1]])
        // A name no button has any longer is passed over.
        #expect(arrangement(ItemLayout(order: ["gone", "trash"])) == [.trash, .annotate, .pin, .upload, .recognizeText])
    }

    @Test func copyAndSaveGoInTheOrderChosen() {
        #expect(Layout.capsules(in: ItemLayout(order: ["save", "copy"])) == [.save, .copy])
        #expect(Layout.capsules(in: ItemLayout(hidden: ["save"])) == [.copy])
        #expect(Layout.capsules(in: ItemLayout(hidden: ["copy", "save"])).isEmpty)
    }

    /// An upload that starts or ends moves no other button, whatever the order chosen: Upload keeps its place.
    @Test func uploadComingOrGoingMovesNoOtherButtonInAnOrderChosen() {
        let chosen = arrangement(ItemLayout(order: ["upload", "trash", "annotate"], shown: ["airDrop"]))
        #expect(chosen == [.upload, .trash, .annotate, .pin, .recognizeText, .airDrop])
        let with = Layout.slots(for: chosen, onRecording: false, height: 172, arrangement: chosen)
        let without = Layout.slots(for: chosen.filter { $0 != .upload }, onRecording: false, height: 172, arrangement: chosen)
        #expect(with.enumerated().filter { chosen[$0.offset] != .upload }.map(\.element) == without)
    }

    /// A card too short for every button leaves the last of each side to its menu.
    @Test func aShortCardLeavesTheLastOfEachSideToTheMenu() {
        let all = arrangement(ItemLayout(shown: ["airDrop", "share"]))
        // 100 pt: two places a side.
        let short = Layout.slots(for: all, onRecording: false, height: 100, arrangement: all)
        #expect(zip(all, short).filter { $0.1 != nil }.map(\.0) == [.annotate, .pin, .trash, .airDrop])
        #expect(Layout.slots(for: all, onRecording: false, height: 172, arrangement: all).allSatisfy { $0 != nil })
        // Four a side spread from the card's top to its bottom.
        let spacing = Layout.spacing(on: .leading, for: all, onRecording: false, height: 172, arrangement: all)
        #expect(Layout.top(of: leading[3], spacing: spacing) + Layout.buttonSize == 172 - Layout.inset)
    }

    /// The names Settings keep the buttons under stay the same from version to version.
    @Test func theButtonsKeepTheirNames() {
        #expect(Layout.Extra.allCases.map(\.rawValue) == ["annotate", "pin", "upload", "recognizeText", "trash", "airDrop", "share"])
        #expect(Layout.Capsule.allCases.map(\.rawValue) == ["copy", "save"])
        #expect(Layout.Extra.allCases.filter(\.isHiddenByDefault) == [.airDrop, .share])
    }

    /// Kept in three lists of names, read back as it was set, given to the cards with the rest of Quick Access's
    /// settings, and put back by Reset.
    @MainActor
    @Test func settingsKeepTheCardButtonsAndResetPutsThemBack() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.quickAccessButtons.isDefault)
        #expect(settings.quickAccessPreferences.buttons.isDefault)
        let chosen = ItemLayout(order: ["save", "copy", "share", "annotate"], hidden: ["upload", "pin"], shown: ["share"])
        settings.quickAccessButtons = chosen
        #expect(defaults.stringArray(forKey: "quickAccessButtonsOrder") == ["save", "copy", "share", "annotate"])
        #expect(defaults.stringArray(forKey: "quickAccessButtonsHidden") == ["pin", "upload"])
        #expect(defaults.stringArray(forKey: "quickAccessButtonsShown") == ["share"])
        #expect(SettingsStore(defaults: defaults).quickAccessButtons == chosen)
        #expect(settings.quickAccessPreferences.buttons == chosen)
        // The All-In-One toolbar's layout is apart from it.
        #expect(SettingsStore(defaults: defaults).allInOneToolbar.isDefault)
        settings.resetToDefaults()
        #expect(settings.quickAccessButtons.isDefault)
        #expect(SettingsStore(defaults: defaults).quickAccessButtons.isDefault)
    }
}
