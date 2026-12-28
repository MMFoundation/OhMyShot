import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

@MainActor
struct CustomShortcutEditorRegressionTests {
    @Test func choosingCustomPreservesBothDimensionsAndRoundTripsAHeightOnlyEdit() throws {
        let suite = "ShortcutRatio-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var draft = CustomCaptureShortcut(mode: .area)
        draft.capture.selection = .aspectRatio(width: 16, height: 9)
        var custom = false
        let choice = CustomShortcutSelectionRow.ratioPreset(
            selection: Binding(get: { draft.capture.selection }, set: { draft.capture.selection = $0 }),
            custom: Binding(get: { custom }, set: { custom = $0 })
        )
        let widescreen = try #require(choice.wrappedValue)
        choice.wrappedValue = nil
        #expect(choice.wrappedValue == nil)
        #expect(draft.capture.selection == .aspectRatio(width: 16, height: 9))
        let width = try #require(draft.capture.selection.aspectRatio?.width)
        draft.capture.selection = .aspectRatio(width: width, height: 7.5)
        draft.output.format = .png
        draft.output.quality = 0.85
        CustomCaptureShortcutStore(defaults: defaults).save(draft)
        let reopened = try #require(CustomCaptureShortcutStore(defaults: defaults).shortcut(id: draft.id))
        #expect(reopened.capture.selection == .aspectRatio(width: 16, height: 7.5))
        #expect(reopened.capture.selection.summaryLabel == "16:7.5")
        #expect(reopened.output.quality == nil)

        // Older saves can round to the same display label as a preset and still have distinct dimensions.
        custom = false
        draft.capture.selection = .aspectRatio(width: 16.0001, height: 9)
        #expect(draft.capture.selection.summaryLabel == "16:9")
        #expect(choice.wrappedValue == nil)
        choice.wrappedValue = widescreen
        #expect(draft.capture.selection == .aspectRatio(width: 16, height: 9))
        #expect(choice.wrappedValue == widescreen)
    }

    @Test func historyOnlyAndMissingUploadDestinationHaveDifferentWarnings() throws {
        let suite = "ShortcutHistory-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        var draft = CustomCaptureShortcut(mode: .fullscreen)
        draft.afterCapture.copy = false
        draft.afterCapture.save = false
        draft.afterCapture.showQuickAccess = false
        draft.afterCapture.upload = false
        func warning(_ retention: HistoryRetention, destination: Bool = false) -> String? {
            draft.resolved(with: settings, hasUploadDestination: destination)
                .shortcutOutputWarning(hasDestination: destination, keepsHistory: retention != .never)
        }
        #expect(warning(.oneWeek) == String(localized: "Captures go only to History.", bundle: .module))
        #expect(warning(.never) == String(localized: "This shortcut has no output. Turn on an action such as Copy or Save to keep the capture.", bundle: .module))
        draft.afterCapture.upload = true
        #expect(warning(.oneWeek) == String(localized: "This shortcut requires an upload destination. Add one in Settings › Uploads & Sharing or turn off Upload.", bundle: .module))
        #expect(warning(.oneWeek, destination: true) == nil)
        draft.afterCapture.copy = true
        #expect(warning(.oneWeek) != nil)
    }

    @Test func textSnapRequiresAnEffectivelyFrozenScreenButKeepsTheOverride() throws {
        let suite = "ShortcutSnap-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        var draft = CustomCaptureShortcut(mode: .area)
        draft.capture.snapSelectionToText = true
        settings.freezeScreen = false
        #expect(!draft.resolved(with: settings).allowsShortcutTextSnap)
        draft.capture.freezeScreen = true
        #expect(draft.resolved(with: settings).allowsShortcutTextSnap)
        settings.freezeScreen = true
        draft.capture.freezeScreen = false
        #expect(!draft.resolved(with: settings).allowsShortcutTextSnap)
        #expect(draft.resolved(with: settings).snapSelectionToText)
        settings.freezeScreen = false
        draft.afterCapture.annotate = .inPlace
        #expect(draft.resolved(with: settings).allowsShortcutTextSnap)
    }

    @Test func aFreeKeyOnAnotherRowClearsThePreviousNotice() throws {
        let message = ShortcutsSettingsView.clearedNoticeText(for: [CaptureShortcut.captureArea.name])
        var notice = ShortcutNotice(target: CaptureShortcut.captureWindow.name, message: message)
        let firstID = try #require(notice?.id)
        notice = ShortcutNotice(target: CaptureShortcut.captureWindow.name, message: message)
        #expect(notice?.id != firstID)
        notice = ShortcutNotice(target: CustomCaptureShortcut().keyboardShortcutName, message: ShortcutsSettingsView.clearedNoticeText(for: []))
        #expect(notice == nil)
    }
}
