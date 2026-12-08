import Foundation
import Testing
@testable import OMSCore

/// Which tiles the menu bar launcher shows, and in what order (Settings › General › Menu bar › Customize Tiles…).
struct LauncherTileLayoutTests {
    private let tiles = ["captureArea", "captureWindow", "captureFullscreen", "recordScreen"]

    @Test func leftAsItIsEveryTileShowsInItsOwnOrder() {
        let layout = LauncherTileLayout()
        #expect(layout.isDefault)
        #expect(layout.arranged(tiles) { $0 } == tiles)
    }

    @Test func theChosenOrderComesFirstAndATileNotListedKeepsItsOwnPlaceAfter() {
        let layout = LauncherTileLayout(order: ["recordScreen", "captureArea"])
        #expect(layout.arranged(tiles) { $0 } == ["recordScreen", "captureArea", "captureWindow", "captureFullscreen"])
        // A name listed twice, or one that has no tile, changes nothing else.
        let odd = LauncherTileLayout(order: ["gone", "captureFullscreen", "captureFullscreen", "captureArea"])
        #expect(odd.arranged(tiles) { $0 } == ["captureFullscreen", "captureArea", "captureWindow", "recordScreen"])
    }

    @Test func aTileLeftOutIsDroppedUnlessAskedFor() {
        let layout = LauncherTileLayout(order: ["recordScreen"], hidden: ["captureWindow"])
        #expect(!layout.isDefault)
        #expect(layout.arranged(tiles) { $0 } == ["recordScreen", "captureArea", "captureFullscreen"])
        #expect(layout.arranged(tiles, includingHidden: true) { $0 } == ["recordScreen", "captureArea", "captureWindow", "captureFullscreen"])
    }

    @MainActor
    @Test func settingsKeepTheLayoutAndResetPutsItBack() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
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
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // As the app kept it: the order, and the tiles left out sorted.
        defaults.set(["recordScreen", "captureFullscreen", "captureArea", "captureWindow"], forKey: "launcherTileOrder")
        defaults.set(["allInOne", "captureWindow"], forKey: "launcherHiddenTiles")
        let settings = SettingsStore(defaults: defaults)
        let kept = LauncherTileLayout(order: ["recordScreen", "captureFullscreen", "captureArea", "captureWindow"], hidden: ["allInOne", "captureWindow"])
        #expect(settings.launcherTiles == kept)
        #expect(settings.launcherTiles.shown.isEmpty)
        #expect(settings.launcherTiles.arranged(tiles) { $0 } == ["recordScreen", "captureFullscreen", "captureArea"])
        settings.launcherTiles = kept
        #expect(defaults.stringArray(forKey: "launcherTileOrder") == ["recordScreen", "captureFullscreen", "captureArea", "captureWindow"])
        #expect(defaults.stringArray(forKey: "launcherHiddenTiles") == ["allInOne", "captureWindow"])
    }
}
