import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct LiveTranslationUITests {
    @Test func pausedControlsBlockRefreshAndExposeTheSameKeyboardCommands() throws {
        var refreshes = 0, pauses = 0, copies = 0
        var chosen: LiveTranslationToolbar.ScopeChoice?
        var pair: TranslationLanguagePair?
        var target = ""
        let actions = LiveTranslationToolbar.Actions(
            onChangePlacement: { _ in }, onSelectScope: { chosen = $0 }, onChangeTargetLanguage: { target = $0 },
            onToggleAppearsInRecordings: {}, onTogglePause: { pauses += 1 }, onRefreshNow: { refreshes += 1 },
            onCopy: { copies += 1 }, onDownload: { pair = $0 }, onClose: {}
        )
        let view = ToolbarContentView(actions: actions)
        func controls(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl { return [control] }
            return view.subviews.flatMap { controls(in: $0) }
        }
        let paused = LiveTranslationToolbar.State(status: .paused, availableLanguages: [("ja", "Japanese")])
        view.apply(paused)
        let refreshTitle = String(localized: "Refresh Translation", bundle: .module)
        let refresh = try #require(controls(in: view).first { $0.accessibilityLabel() == refreshTitle })
        #expect(!refresh.isEnabled)
        _ = refresh.accessibilityPerformPress()
        var current = true
        let entries = LiveTranslationToolbar.controlEntries(state: paused, actions: actions) { current }
        try #require(entries.first { $0.title == refreshTitle }).invokeFromMenu()
        try #require(entries.first { $0.title == String(localized: "Resume Live Translate", bundle: .module) }).invokeFromMenu()
        #expect(pauses == 1 && refreshes == 0 && copies == 0)
        try #require(entries.first { $0.title == String(localized: "Select Area…", bundle: .module) }).perform()
        try #require(entries.first { $0.children != nil }?.children?().last).perform()
        #expect(chosen == .area && target == "ja")
        current = false
        #expect(entries.first?.isEnabled?() == false)
        let missing = TranslationLanguagePair(source: .init(identifier: "en"), target: .init(identifier: "ja"))
        let partial = LiveTranslationToolbar.State(status: .needsDownload(missing), canCopy: true)
        view.apply(partial)
        #expect(refresh.isEnabled && pair == nil)
        let download = try #require(controls(in: view).first { $0.accessibilityLabel() == missing.title })
        #expect(!download.isHidden)
        _ = download.accessibilityPerformPress()
        #expect(pair == missing)
        let active = LiveTranslationToolbar.controlEntries(state: partial, actions: actions) { true }
        try #require(active.first { $0.title == String(localized: "Copy Translation", bundle: .module) }).perform()
        #expect(copies == 1)
    }

    @Test func overlayShowsClearsAndHidesCleanly() throws {
        let context = CGContext(
            data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = try #require(context.makeImage())
        let overlay = LiveTranslationOverlay()
        #expect(!overlay.isShowing)
        #expect(overlay.windowID == nil)

        overlay.show(image, scale: 2, over: CGRect(x: 100, y: 100, width: 400, height: 300), coversDisplay: false)
        #expect(overlay.isShowing)
        #expect(overlay.windowID != nil)

        overlay.clear()
        #expect(overlay.isShowing)

        overlay.hide()
        #expect(!overlay.isShowing)
        #expect(overlay.windowID == nil)
    }

    @Test func toolbarPositionsInsideDisplayAndRespondsToStateUpdates() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = LiveTranslationToolbar.frame(for: CGSize(width: 480, height: 42), near: display, displays: [display])
        #expect(display.contains(frame))
        #expect(frame.maxY < display.maxY - 30)

        let toolbar = LiveTranslationToolbar(actions: .init(
            onChangePlacement: { _ in },
            onSelectScope: { _ in },
            onChangeTargetLanguage: { _ in },
            onToggleAppearsInRecordings: {},
            onTogglePause: {},
            onRefreshNow: {},
            onClose: {}
        ))
        #expect(!toolbar.isShowing)
        let state = LiveTranslationToolbar.State(
            status: .watching,
            placement: .beside,
            scope: .wholeScreen,
            targetLanguageID: "en",
            targetLanguageTitle: "English",
            appearsInRecordings: true
        )
        toolbar.show(state: state, near: display, displays: [display])
        #expect(toolbar.isShowing)
        toolbar.update(LiveTranslationToolbar.State(status: .paused, placement: .replace, scope: .area, appearsInRecordings: false))
        #expect(toolbar.isShowing)
        toolbar.hide()
        #expect(!toolbar.isShowing)
    }
}
