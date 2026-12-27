import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

@Suite(.serialized)
@MainActor
struct CustomShortcutsUITests {
    @Test func aNonfiniteRatioTypedIntoTheNumberFieldKeepsTheLastDimension() throws {
        let format = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...2))
        let parsed = try format.parseStrategy.parse("NaN")
        #expect(CustomShortcutSelectionRow.clampedRatio(parsed, previous: 16) == 16)
        #expect(CustomShortcutSelectionRow.clampedRatio(200, previous: 16) == 100)
    }

    @Test func conflictResolutionClearsBuiltInAndOtherCustomShortcuts() {
        let customA = CustomCaptureShortcut(name: "Area with Pointer", mode: .area)
        let customB = CustomCaptureShortcut(name: "16:9 JPEG", mode: .area)
        let builtInName = CaptureShortcut.pinFromClipboard.name
        let input = ShortcutTestKeyboard()
        let keys = KeyboardShortcuts.Shortcut(.p, modifiers: [.command, .option, .control])
        for name in [builtInName, customA.keyboardShortcutName, customB.keyboardShortcutName] {
            input.keys[name] = keys
        }

        let allNames = HotkeyCenter.allShortcutNames(customShortcuts: [customA, customB])
        let cleared = HotkeyCenter.clearOtherAssignments(
            of: keys, keeping: customB.keyboardShortcutName, among: allNames, keyboard: input.keyboard
        )

        #expect(Set(cleared) == [builtInName, customA.keyboardShortcutName])
        #expect(input.keys[builtInName] == nil)
        #expect(input.keys[customA.keyboardShortcutName] == nil)
        #expect(input.keys[customB.keyboardShortcutName] == keys)
    }

    @Test func clearedNoticeListsBuiltInAndCustomTitles() throws {
        let custom = CustomCaptureShortcut(name: "Area with Pointer", mode: .area)
        let cleared = [CaptureShortcut.pinFromClipboard.name, custom.keyboardShortcutName]

        let notice = try #require(ShortcutsSettingsView.clearedNoticeText(for: cleared, customShortcuts: [custom]))
        #expect(notice.contains(CaptureShortcut.pinFromClipboard.title))
        #expect(notice.contains("Area with Pointer"))
    }

    @Test func resetToDefaultsClearsOnlyCollidingCustomShortcutKeys() throws {
        let suite = "OMSUITests-CustomReset-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let colliding = CustomCaptureShortcut(name: "Colliding", mode: .area)
        let separate = CustomCaptureShortcut(name: "Separate", mode: .fullscreen)
        defer { defaults.removePersistentDomain(forName: suite) }

        let input = ShortcutTestKeyboard()
        let center = HotkeyCenter(profile: .development, defaults: defaults, keyboard: input.keyboard)
        let areaDefault = try #require(center.defaultShortcut(for: .captureArea))
        let uniqueKey = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option, .control, .shift])

        input.keys[colliding.keyboardShortcutName] = areaDefault
        input.keys[separate.keyboardShortcutName] = uniqueKey
        center.resetToDefaults(clearingConflictsOn: [colliding, separate])

        #expect(input.keys[CaptureShortcut.captureArea.name] == areaDefault)
        #expect(input.keys[colliding.keyboardShortcutName] == nil)
        #expect(input.keys[separate.keyboardShortcutName] == uniqueKey)
    }

    @Test func detectsEnabledMacOSScreenshotClashForCustomShortcut() {
        let shiftCmd4 = KeyboardShortcuts.Shortcut(.four, modifiers: [.shift, .command])
        let activeClash = SystemScreenshotKeys.clash(for: shiftCmd4, hotKeys: ["30": ["enabled": true]])
        #expect(activeClash?.takenByMacOS == true)
    }

    @Test func ignoresDisabledOrUnrelatedMacOSScreenshotHotKeys() {
        let shiftCmd4 = KeyboardShortcuts.Shortcut(.four, modifiers: [.shift, .command])
        let inactiveClash = SystemScreenshotKeys.clash(for: shiftCmd4, hotKeys: ["30": ["enabled": false]])
        #expect(inactiveClash?.takenByMacOS == false)

        let unrelated = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option, .control])
        #expect(SystemScreenshotKeys.clash(for: unrelated, hotKeys: ["30": ["enabled": true]]) == nil)
    }

    @Test func settingsSearchFindsCustomShortcutsWithoutRegressingHotkeySearch() {
        #expect(SettingsTab.shortcuts.row(matching: "custom capture") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.row(matching: "fixed size") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.row(matching: "New Capture Shortcut") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.matches("hotkey") == [])
    }
}
