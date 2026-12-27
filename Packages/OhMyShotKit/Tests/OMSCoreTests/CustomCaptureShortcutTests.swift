import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

@MainActor
struct CustomCaptureShortcutTests {
    @Test func areaControlsAndExplicitOverridesSurviveOnlyWhereApplicable() {
        for mode in CustomCaptureShortcut.Mode.allCases {
            let supportsAreaControls = [.area, .allInOne, .selfTimer].contains(mode)
            #expect(mode.supportsFreeze == supportsAreaControls)
            #expect(mode.supportsLoupe == supportsAreaControls)
            #expect(mode.supportsTextSnap == supportsAreaControls)
            var shortcut = CustomCaptureShortcut(mode: mode)
            shortcut.afterCapture.copy = false
            shortcut.capture.selection = .fixedSize(width: 200, height: 120)
            shortcut.output.background = .some(.none)
            #expect(shortcut.afterCapture.hasOverrides && shortcut.capture.hasOverrides && shortcut.output.hasOverrides)
            shortcut.resetOverrides()
            #expect(!shortcut.hasOverrides)
            shortcut.afterCapture.annotate = .inPlace
            shortcut.capture.freezeScreen = true
            shortcut.capture.loupeStyle = .magnified
            shortcut.capture.loupeSize = .large
            shortcut.pruneInapplicableOverrides()
            #expect(shortcut.capture.freezeScreen == (supportsAreaControls && mode != .area ? true : nil))
            #expect(shortcut.capture.loupeSize == nil)
        }
    }

    @Test func inheritedAndOverriddenExportShareWatermarkAndQualityRules() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.watermarkText = "Draft"
        settings.addsWatermark = true
        var shortcut = CustomCaptureShortcut()
        #expect(shortcut.resolved(with: settings).output == settings.screenshotOutput)
        shortcut.output.addsWatermark = false
        #expect(shortcut.resolved(with: settings).output.watermark == nil)
        settings.addsWatermark = false
        shortcut.output.addsWatermark = true
        shortcut.output.format = .heic
        shortcut.output.quality = 1.2
        let output = shortcut.resolved(with: settings).output
        #expect(output.format == .heic && output.quality == 1)
        #expect(output.watermark?.text == "Draft")
        #expect(settings.screenshotOutput.watermark == nil)
        settings.watermarkText = "   "
        #expect(shortcut.resolved(with: settings).output.watermark == nil)
    }

    @Test func codableRoundTripPreservesAllOverrides() throws {
        var shortcut = CustomCaptureShortcut(name: "16:9 Pointer JPEG", mode: .area)
        shortcut.afterCapture.copy = true
        shortcut.afterCapture.save = true
        shortcut.afterCapture.showQuickAccess = false
        shortcut.afterCapture.upload = false
        shortcut.afterCapture.pin = true
        shortcut.afterCapture.annotate = .editor
        shortcut.capture.freezeScreen = false
        shortcut.capture.showsPointer = true
        shortcut.capture.selection = .aspectRatio(width: 16, height: 9)
        shortcut.capture.loupeStyle = .actualSize
        shortcut.capture.loupeSize = .large
        shortcut.capture.snapSelectionToText = true
        shortcut.capture.hidesDesktopIcons = true
        shortcut.capture.windowShadow = false
        shortcut.capture.windowBackground = .desktopWallpaper
        let presetID = UUID()
        shortcut.output.format = .jpeg
        shortcut.output.quality = 0.8
        shortcut.output.retinaAtOneX = true
        shortcut.output.convertsToSRGB = true
        shortcut.output.addsBorder = true
        shortcut.output.addsWatermark = true
        shortcut.output.background = .preset(presetID)
        shortcut.output.clipboardFormat = .fileAndPicture

        let encoded = try JSONEncoder().encode(shortcut)
        let decoded = try JSONDecoder().decode(CustomCaptureShortcut.self, from: encoded)
        #expect(decoded == shortcut)
        #expect(!shortcut.shortcutNameRawValue.contains("."))
        #expect(CustomCaptureShortcut.customID(fromShortcutName: shortcut.shortcutNameRawValue) == shortcut.id)
    }

    @Test func defaultOverridesInheritGlobalSettings() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.copyAfterCapture = true
        settings.saveAfterCapture = true
        settings.showQuickAccess = false
        settings.screenshotShowsCursor = true
        settings.freezeScreen = false
        settings.captureLoupeStyle = .actualSize
        settings.captureLoupeSize = .medium
        settings.screenshotFormat = .heic
        settings.screenshotQuality = 0.75
        settings.savesRetinaAtOneX = true
        settings.convertsToSRGB = false
        settings.addsBorder = true
        settings.clipboardFormat = .fileAndPicture

        let shortcut = CustomCaptureShortcut(name: "Default Area", mode: .area)
        let resolved = shortcut.resolved(with: settings)

        #expect(resolved.copies == true)
        #expect(resolved.saves == true)
        #expect(resolved.showsQuickAccess == false)
        #expect(resolved.pins == false)
        #expect(resolved.annotate == .none)
        #expect(resolved.showsPointer == true)
        #expect(resolved.freezesScreen == false)
        #expect(resolved.loupeStyle == .actualSize)
        #expect(resolved.loupeSize == .medium)
        #expect(resolved.output.format == .heic)
        #expect(resolved.output.quality == 0.75)
        #expect(resolved.output.retinaAtOneX == true)
        #expect(resolved.output.addsBorder == true)
        #expect(resolved.wantsHDR == true)
        #expect(resolved.background == nil)
        #expect(resolved.clipboardFormat == .fileAndPicture)
    }

    @Test func perShortcutPointerAndCaptureOverridesTakePrecedenceOverGlobals() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.screenshotShowsCursor = false
        settings.freezeScreen = true
        settings.captureLoupeStyle = .magnified

        var withPointer = CustomCaptureShortcut(name: "Area with Pointer", mode: .area)
        withPointer.capture.showsPointer = true
        withPointer.capture.freezeScreen = false
        withPointer.capture.loupeStyle = .actualSize
        withPointer.capture.loupeSize = .large
        withPointer.capture.selection = .fixedSize(width: 1280, height: 720)
        withPointer.output.format = .jpeg
        withPointer.output.quality = 0.85

        let resolved = withPointer.resolved(with: settings)
        #expect(resolved.showsPointer == true)
        #expect(resolved.freezesScreen == false)
        #expect(resolved.loupeStyle == .actualSize)
        #expect(resolved.loupeSize == .large)
        #expect(resolved.selection.fixedPixelSize == CGSize(width: 1280, height: 720))
        #expect(resolved.output.format == .jpeg)
        #expect(resolved.output.quality == 0.85)
        #expect(resolved.wantsHDR == false)

        // Global settings remain unchanged.
        #expect(settings.screenshotShowsCursor == false)
        #expect(settings.freezeScreen == true)
        #expect(settings.captureLoupeStyle == .magnified)
    }

    @Test func pinAndAnnotateSuppressUnsetDefaultsWhileAllowingExplicitCombinations() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.copyAfterCapture = true
        settings.showQuickAccess = true
        settings.saveAfterCapture = true

        // Pin alone behaves like Capture Area and Pin (no card, no copy, no save).
        var pinOnly = CustomCaptureShortcut(name: "Quick Pin", mode: .area)
        pinOnly.afterCapture.pin = true
        let resolvedPinOnly = pinOnly.resolved(with: settings)
        #expect(resolvedPinOnly.pins == true)
        #expect(resolvedPinOnly.copies == false)
        #expect(resolvedPinOnly.saves == false)
        #expect(resolvedPinOnly.showsQuickAccess == false)

        // Pin + explicit Copy + explicit Save + explicit Annotate all fire together.
        var combo = CustomCaptureShortcut(name: "Pin Copy Save Edit", mode: .area)
        combo.afterCapture.pin = true
        combo.afterCapture.copy = true
        combo.afterCapture.save = true
        combo.afterCapture.annotate = .editor
        let resolvedCombo = combo.resolved(with: settings)
        #expect(resolvedCombo.pins == true)
        #expect(resolvedCombo.copies == true)
        #expect(resolvedCombo.saves == true)
        #expect(resolvedCombo.annotate == .editor)
        #expect(resolvedCombo.showsQuickAccess == false)
    }

    @Test func scrollingAndNonAreaModesPruneUnsupportedOverrides() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)

        var scrolling = CustomCaptureShortcut(name: "Long Scroll", mode: .scrolling)
        scrolling.capture.showsPointer = true
        scrolling.capture.freezeScreen = true
        scrolling.afterCapture.annotate = .inPlace
        scrolling.output.background = .preset(UUID())

        let resolved = scrolling.resolved(with: settings)
        #expect(resolved.showsPointer == false)
        #expect(resolved.annotate == .editor)
        #expect(resolved.background == CustomCaptureShortcut.BackgroundOverride.none)

        scrolling.pruneInapplicableOverrides()
        #expect(scrolling.capture.showsPointer == nil)
        #expect(scrolling.capture.freezeScreen == nil)
        #expect(scrolling.afterCapture.annotate == .editor)
        #expect(scrolling.output.background == nil)
    }

    @Test func nonfiniteDimensionsNeverReplaceAnExistingShortcutList() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CustomCaptureShortcutStore(defaults: defaults)
        let original = CustomCaptureShortcut(name: "Existing", mode: .area)
        #expect(store.save(original) == original)
        for dimension in [Double.nan, .infinity, -.infinity] {
            var edited = original
            edited.capture.selection = .aspectRatio(width: dimension, height: 9)
            #expect(store.save(edited) == nil)
            edited.id = UUID()
            #expect(store.save(edited) == nil)
            #expect(store.shortcuts == [original])
            #expect(CustomCaptureShortcutStore(defaults: defaults).shortcuts == [original])
        }
    }

    @Test func storePersistsOrdersDuplicatesAndRemovesShortcuts() throws {
        let (defaults, suite) = try makeIsolatedDefaults(prefix: "OMSCoreTests-CustomShortcuts-")
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CustomCaptureShortcutStore(defaults: defaults)
        #expect(store.shortcuts.isEmpty)

        var first = CustomCaptureShortcut(name: "With Pointer", mode: .area)
        first.capture.showsPointer = true
        var second = CustomCaptureShortcut(name: "Fullscreen JPEG", mode: .fullscreen)
        second.output.format = .jpeg

        store.save(first)
        store.save(second)
        #expect(store.shortcuts.map(\.name) == ["With Pointer", "Fullscreen JPEG"])

        let duplicated = try #require(store.duplicate(id: first.id))
        #expect(duplicated.id != first.id)
        #expect(duplicated.capture.showsPointer == true)
        #expect(store.shortcuts.count == 3)
        #expect(store.shortcuts[1].id == duplicated.id)

        #expect(store.move(id: second.id, direction: .up))
        #expect(store.shortcuts[1].id == second.id)

        let reloaded = CustomCaptureShortcutStore(defaults: defaults)
        #expect(reloaded.shortcuts == store.shortcuts)

        reloaded.remove(id: duplicated.id)
        #expect(reloaded.shortcuts.count == 2)
        #expect(reloaded.shortcut(id: duplicated.id) == nil)
    }

    @Test func selectionStyleClampsBoundsAndFormatsSummary() {
        let tiny = CustomCaptureShortcut.SelectionStyle.fixedSize(width: 2, height: 5)
        #expect(tiny.fixedPixelSize == CGSize(width: 16, height: 16))
        let huge = CustomCaptureShortcut.SelectionStyle.fixedSize(width: 99999, height: 99999)
        #expect(huge.fixedPixelSize == CGSize(width: 16384, height: 16384))
        let ratio = CustomCaptureShortcut.SelectionStyle.aspectRatio(width: 16, height: 9)
        #expect(ratio.aspectRatio == AspectRatio(width: 16, height: 9))
        #expect(ratio.summaryLabel == "16:9")
        let invalidRatio = CustomCaptureShortcut.SelectionStyle.aspectRatio(width: 0, height: -5)
        #expect(invalidRatio.aspectRatio == nil)
    }
}
