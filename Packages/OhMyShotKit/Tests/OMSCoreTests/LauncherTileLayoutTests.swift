import Foundation
import Testing
@testable import OMSCore

/// Which tiles the menu bar launcher shows, and in what order (Settings › General › Menu bar › Customize Tiles…).
struct LauncherTileLayoutTests {
    private let tiles = ["captureArea", "captureWindow", "captureFullscreen", "recordScreen"]

    @MainActor
    @Test func settingsKeepTheLayoutAndResetPutsItBack() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.launcherTiles.isDefault)
        settings.launcherTiles = LauncherTileLayout(order: ["recordScreen", "captureArea"], hidden: ["captureWindow", "allInOne"])
        let reread = SettingsStore(defaults: defaults)
        #expect(reread.launcherTiles == LauncherTileLayout(order: ["recordScreen", "captureArea"], hidden: ["captureWindow", "allInOne"]))
        settings.resetToDefaults()
        #expect(settings.launcherTiles.isDefault)
        #expect(SettingsStore(defaults: defaults).launcherTiles.isDefault)
    }

    /// A layout kept before the launcher's layout became one any Customize sheet uses reads as it was, arranges the tiles
    /// as it did, and is kept again in the same two lists of names.
    @MainActor
    @Test func aLayoutKeptBeforeReadsAndKeepsAsItDid() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        // As the app kept it: the order, and the tiles left out sorted.
        defaults.set(["recordScreen", "captureFullscreen", "captureArea", "captureWindow"], forKey: "launcherTileOrder")
        defaults.set(["allInOne", "captureWindow"], forKey: "launcherHiddenTiles")
        let settings = SettingsStore(defaults: defaults)
        let kept = LauncherTileLayout(order: ["recordScreen", "captureFullscreen", "captureArea", "captureWindow"], hidden: ["allInOne", "captureWindow"])
        #expect(settings.launcherTiles == kept)
        #expect(settings.launcherTiles.shown.isEmpty)
        #expect(settings.launcherTiles.arranged(tiles) { $0 } == ["recordScreen", "captureFullscreen", "captureArea"])
        settings.launcherTiles = LauncherTileLayout(
            order: ["captureWindow", "captureArea", "recordScreen", "captureFullscreen"], hidden: ["recordScreen", "captureArea"]
        )
        #expect(defaults.stringArray(forKey: "launcherTileOrder") == ["captureWindow", "captureArea", "recordScreen", "captureFullscreen"])
        #expect(defaults.stringArray(forKey: "launcherHiddenTiles") == ["captureArea", "recordScreen"])
    }
}
