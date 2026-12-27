import Foundation
import Observation
import Synchronization
import Testing
@testable import OMSAnnotate

@MainActor
struct BackdropPresetObservationTests {
    @Test func changesMadeInAnEditorInvalidateLiveSettingsReads() throws {
        let suite = "BackdropPresetObservationTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let presets = BackdropPresets(defaults: defaults)

        func expectChange(_ read: () -> Void, when change: () -> Void) {
            let changed = Mutex(false)
            withObservationTracking(read) {
                changed.withLock { $0 = true }
            }
            change()
            #expect(changed.withLock { $0 })
        }

        let builtIn = BackdropPresets.roundedShadow
        expectChange({ _ = presets.automatic }) { presets.setAutomatic(builtIn.id) }
        expectChange({ _ = presets.choices }) { presets.add(name: "Example", backdrop: builtIn.backdrop) }
        let saved = try #require(presets.all.first)
        expectChange({ _ = presets.automatic }) { presets.setAutomatic(saved.id) }
        #expect(presets.automatic?.id == saved.id)
        expectChange({ _ = presets.automatic }) { presets.remove(saved.id) }
        #expect(presets.automatic == nil && presets.choices == [builtIn])
        presets.setAutomatic(builtIn.id)
        presets.setAutomatic(saved.id)
        #expect(presets.automatic == builtIn && BackdropPresets(defaults: defaults).automatic == builtIn)
    }
}
