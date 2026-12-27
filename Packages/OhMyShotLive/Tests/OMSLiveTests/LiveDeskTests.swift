import Foundation
import Testing
@testable import OMSLive

struct LiveDeskTests {
    func initial() throws -> LiveDesk {
        var scene = LiveScene(name: "One")
        scene.layers = [LiveLayer(sourceID: UUID())]
        return try #require(LiveDesk(library: LiveLibrary(scene: scene, profile: LiveProfile(name: "First"))))
    }

    @Test func preparingAReplacementOrRemovingItsSourceNeverLeaksPreviewToTheProgram() throws {
        var desk = try initial()
        let first = desk.preview
        desk.take(duration: 0.4, at: 1)
        #expect(desk.program.previous == nil)
        desk.duplicateScene(name: "Two")
        #expect(desk.preview.id != first.id)
        #expect(desk.preview.layers[0].id != first.layers[0].id)
        #expect(desk.preview.layers[0].sourceID == first.layers[0].sourceID)
        var second = desk.preview
        second.layers[0].sourceID = UUID()
        desk.saveScene(second)
        desk.select(first.id)
        desk.removePreview()
        #expect(desk.referencedSources.count == 2)
        #expect(desk.program.current == first)
        desk.take(duration: 1, at: 2)
        #expect(desk.program.previous == first && desk.program.current == second)
        #expect(desk.program.progress(at: 2.5) == 0.5)
        desk.settle(at: 3)
        #expect(desk.referencedSources == [second.layers[0].sourceID])
        #expect(desk.program.previous == nil)
        desk.removePreview()
        #expect(desk.preview == second)
    }

    @Test func reloadingKeepsLayoutsButStartsOffAir() throws {
        var desk = try initial()
        desk.take(duration: 0, at: 0)
        let local = desk.profile
        var online = local.duplicate(name: "Online")
        online.destination = .twitch
        desk.saveProfile(online)
        let data = try JSONEncoder().encode(desk.library)
        let library = try JSONDecoder().decode(LiveLibrary.self, from: data)
        var restored = try #require(LiveDesk(library: library))
        #expect(restored.program.current == nil && restored.profile == online)
        restored.removeProfile()
        restored.removeProfile()
        #expect(restored.profile == local)
        #expect(restored.preview == desk.preview)
    }

    @Test func rejectsInvalidDocumentsAndDoesNotDropValidState() throws {
        var desk = try initial()
        var invalid = desk.library
        invalid.scenes.append(desk.preview)
        #expect(LiveDesk(library: invalid) == nil)
        var damaged = desk.preview
        damaged.layers[0].crop.size.width = .infinity
        desk.saveScene(damaged)
        #expect(desk.preview != damaged)
        invalid = desk.library
        invalid.profiles[0].format.width = 12
        #expect(LiveDesk(library: invalid) == nil)
    }

    @Test func profileNamesDisambiguateKeysAndDelayedRemovalNeverDeletesAnotherProfile() throws {
        var desk = try initial()
        let first = desk.profile
        #expect(!desk.accepts(first.duplicate(name: " first ")))
        let second = first.duplicate(name: desk.availableProfileName("First"))
        #expect(second.name == "First 2")
        desk.saveProfile(second)
        desk.removeProfile(first.id)
        #expect(desk.profile == second)
        #expect(desk.library.profiles == [second])
    }

    @Test func invisibleLayersAndDisconnectedProfilesDoNotRequestVideoFrames() throws {
        var desk = try initial()
        var preview = desk.preview
        preview.layers[0].visible = false
        desk.saveScene(preview)
        desk.take(duration: 0, at: 0)
        #expect(desk.program.visibleSources(preview: desk.preview).isEmpty)
        preview.layers[0].visible = true
        preview.layers[0].opacity = 0
        #expect(desk.program.visibleSources(preview: preview).isEmpty)
        preview.layers[0].opacity = 1
        #expect(desk.program.visibleSources(preview: preview) == [preview.layers[0].sourceID])
    }

    @Test func aCutInterruptsADissolveButASecondDissolveWaits() throws {
        var desk = try initial()
        desk.take(duration: 0, at: 0)
        desk.duplicateScene(name: "Two")
        desk.take(duration: 1, at: 1)
        desk.duplicateScene(name: "Three")
        desk.take(duration: 1, at: 1.1)
        #expect(desk.program.current?.name == "Two")
        desk.take(duration: 0, at: 1.2)
        #expect(desk.program.current?.name == "Three" && desk.program.previous == nil)
    }
}
