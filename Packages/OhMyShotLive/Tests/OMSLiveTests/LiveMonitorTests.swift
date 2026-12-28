import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import OMSLive

@Suite(.serialized)
struct LiveMonitorTests {
    private let format = LiveFormat(width: 320, height: 180)

    private func scene(_ source: UUID) -> LiveScene {
        var scene = LiveScene(name: "Test")
        scene.layers = [LiveLayer(sourceID: source)]
        return scene
    }

    private func pixel(_ frame: LiveFrame?) throws -> UInt32 {
        let pixels = try #require(frame?.buffer)
        try #require(CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        return try #require(CVPixelBufferGetBaseAddress(pixels)).load(as: UInt32.self)
    }

    @Test func staticMonitorsKeepCheckingTheirInputsAndOnlyRedrawTheChangedPicture() async throws {
        let left = UUID(), right = UUID()
        let red = try LiveBoundarySource.picture(0xffff_0000)
        let blue = try LiveBoundarySource.picture(0xff00_00ff)
        let images = Mutex([left: blue, right: red])
        let reads = Atomic<Int>(0)
        let engine = LiveEngine { _ in
            reads.wrappingAdd(1, ordering: .relaxed)
            return images.withLock { $0 }
        }
        defer { engine.stopForPrivacy() }
        var program = LiveProgram()
        program.take(scene(right), duration: 0, at: LiveEngine.now)
        engine.update(preview: scene(left), program: program, format: format, hasAudio: false)
        try await LiveBoundarySource.until { engine.snapshot.preview != nil && engine.snapshot.program != nil }
        let initial = engine.snapshot
        let count = reads.load(ordering: .relaxed)
        // Validate for longer than the stalled-renderer timeout. Steady pixels are not a stalled engine.
        try await LiveBoundarySource.until { reads.load(ordering: .relaxed) >= count + 8 }
        let steady = engine.snapshot
        #expect(steady.preview?.revision == initial.preview?.revision)
        #expect(steady.program?.revision == initial.program?.revision)
        #expect(steady.renderedFrames == initial.renderedFrames)
        #expect(!steady.previewBusy && !steady.programBusy)

        // A new delivery may have the same address as an old one.
        let newDelivery = LiveFrame(blue.buffer)
        #expect(newDelivery.revision != blue.revision)
        images.withLock { $0[left] = newDelivery }
        try await LiveBoundarySource.until { engine.snapshot.preview?.revision != initial.preview?.revision }
        let refreshedPreview = try #require(engine.snapshot.preview)
        #expect(engine.snapshot.program?.revision == initial.program?.revision)

        images.withLock { $0[right] = nil }
        try await LiveBoundarySource.until { !engine.snapshot.shownSources.contains(right) }
        let missing = engine.snapshot
        #expect(missing.program?.revision != initial.program?.revision)
        #expect(try pixel(missing.program) != 0xffff_0000)
        #expect(missing.preview?.revision == refreshedPreview.revision)
        images.withLock { $0[right] = blue }
        try await LiveBoundarySource.until { engine.snapshot.shownSources.contains(right) }
        #expect(try pixel(engine.snapshot.program) == 0xff00_00ff)
    }

    @Test func editsResizesAndDissolvesCannotReuseAnEarlierLayout() async throws {
        let left = UUID(), right = UUID()
        let images = [left: try LiveBoundarySource.picture(0xff00_00ff),
                      right: try LiveBoundarySource.picture(0xffff_0000)]
        let engine = LiveEngine { _ in images }
        defer { engine.stopForPrivacy() }
        var preview = scene(left)
        let outgoing = scene(right)
        var program = LiveProgram()
        program.take(outgoing, duration: 0, at: LiveEngine.now)
        engine.update(preview: preview, program: program, format: format, hasAudio: false)
        try await LiveBoundarySource.until { engine.snapshot.preview != nil }
        let first = engine.snapshot
        preview.layers[0].frame = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        engine.update(preview: preview, program: program, format: format, hasAudio: false)
        try await LiveBoundarySource.until { engine.snapshot.previewScene == preview }
        #expect(try pixel(engine.snapshot.preview) == 0xff00_0000)
        #expect(engine.snapshot.program?.revision == first.program?.revision)
        var resized = format
        resized.width *= 2
        resized.height *= 2
        engine.update(preview: preview, program: program, format: resized, hasAudio: false)
        try await LiveBoundarySource.until { engine.snapshot.format == resized }
        for frame in [engine.snapshot.preview, engine.snapshot.program] {
            let buffer = try #require(frame?.buffer)
            #expect(CVPixelBufferGetWidth(buffer) == resized.width)
        }
        preview.layers[0].frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        program.take(preview, duration: 1, at: LiveEngine.now)
        engine.update(preview: preview, program: program, format: resized, hasAudio: false)
        try await LiveBoundarySource.until { engine.snapshot.programScene == preview }
        let during = engine.snapshot
        #expect(during.programPreviousScene == outgoing)
        #expect(during.program?.revision != during.preview?.revision)
        try await LiveBoundarySource.until { engine.snapshot.program?.revision != during.program?.revision }
        try await LiveBoundarySource.until { engine.snapshot.program?.revision == engine.snapshot.preview?.revision }
        #expect(engine.snapshot.programPreviousScene == nil)
        #expect(try pixel(engine.snapshot.program) == 0xff00_00ff)
    }

    @Test func cameraAlwaysReceivesFreshFramesWhilePrivatePreviewStaysStatic() async throws {
        let sent = Mutex([UInt64]())
        let source = try LiveBoundarySource()
        let engine = source.makeEngine { frame in sent.withLock { $0.append(frame.revision) } }
        defer { engine.stopForPrivacy() }
        try await LiveBoundarySource.until { engine.snapshot.preview != nil && engine.snapshot.program != nil }
        let idle = engine.snapshot
        engine.setCameraEnabled(true)
        try await LiveBoundarySource.until { sent.withLock { $0.count >= 8 } }
        let revisions = sent.withLock { $0 }
        #expect(Set(revisions).count == revisions.count)
        let initialID = try #require(idle.program?.revision)
        #expect(!revisions.contains(initialID))
        #expect(engine.snapshot.preview?.revision == idle.preview?.revision)
        engine.setMonitorVisible(false)
        source.missing.withLock { $0 = true }
        try await LiveBoundarySource.until { !engine.snapshot.shownSources.contains(source.programID) }
        try await LiveBoundarySource.until { sent.withLock { $0.count >= revisions.count + 8 } }
        let hidden = engine.snapshot
        #expect(hidden.preview == nil && hidden.program == nil)
        #expect(hidden.shownSources == [source.previewID])
        engine.setMonitorVisible(true)
        try await LiveBoundarySource.until { engine.snapshot.preview != nil && engine.snapshot.program != nil }
        #expect(try pixel(engine.snapshot.program) != 0xffff_0000)
        engine.setCameraEnabled(false)
        engine.clearPreview()
        try await LiveBoundarySource.until { engine.snapshot.preview == nil && engine.snapshot.program == nil }
    }

    @Test func aBlockedLookupCannotRepublishOldPixelsAcrossMinimizeAndRestore() async throws {
        let id = UUID()
        let red = try LiveBoundarySource.picture(0xffff_0000)
        let blue = try LiveBoundarySource.picture(0xff00_00ff)
        let count = Atomic<Int>(0)
        let releaseOld = DispatchSemaphore(value: 0)
        let releaseNew = DispatchSemaphore(value: 0)
        let engine = LiveEngine { _ in
            let call = count.wrappingAdd(1, ordering: .relaxed).newValue
            if call == 2 { _ = releaseOld.wait(timeout: .now() + 5) }
            if call == 3 { _ = releaseNew.wait(timeout: .now() + 5) }
            return [id: call <= 2 ? red : blue]
        }
        defer { releaseOld.signal(); releaseNew.signal(); engine.stopForPrivacy() }
        let view = scene(id)
        var program = LiveProgram()
        program.take(view, duration: 0, at: LiveEngine.now)
        engine.update(preview: view, program: program, format: format, hasAudio: false)
        try await LiveBoundarySource.until { count.load(ordering: .relaxed) == 2 }
        #expect(try pixel(engine.snapshot.preview) == 0xffff_0000)
        engine.setMonitorVisible(false)
        #expect(engine.snapshot.preview == nil && engine.snapshot.program == nil)
        engine.setMonitorVisible(true)
        releaseOld.signal()
        try await LiveBoundarySource.until { count.load(ordering: .relaxed) == 3 }
        // The old tick has completed, but the first resumed tick has no pixels yet.
        #expect(engine.snapshot.preview == nil && engine.snapshot.program == nil)
        releaseNew.signal()
        try await LiveBoundarySource.until { engine.snapshot.program != nil }
        #expect(try pixel(engine.snapshot.program) == 0xff00_00ff)
        #expect(engine.snapshot.preview?.revision == engine.snapshot.program?.revision)
    }

    @Test func hiddenDeskStillChecksSourcesAndAdvancesDissolvesWithoutRendering() async throws {
        let left = UUID(), right = UUID()
        let red = try LiveBoundarySource.picture(0xffff_0000)
        let blue = try LiveBoundarySource.picture(0xff00_00ff)
        let reads = Atomic<Int>(0)
        let engine = LiveEngine { ids in
            reads.wrappingAdd(1, ordering: .relaxed)
            return [left: blue, right: red].filter { ids.contains($0.key) }
        }
        defer { engine.stopForPrivacy() }
        let preview = scene(left)
        var program = LiveProgram()
        program.take(scene(right), duration: 0, at: LiveEngine.now)
        program.take(preview, duration: 0.25, at: LiveEngine.now)
        engine.setMonitorVisible(false)
        engine.update(preview: preview, program: program, format: format, hasAudio: false)
        try await LiveBoundarySource.until { reads.load(ordering: .relaxed) >= 6 }
        let hidden = engine.snapshot
        #expect(hidden.shownSources == [left, right] && hidden.renderedFrames == 0)
        #expect(hidden.program == nil && hidden.preview == nil)
        engine.setMonitorVisible(true)
        try await LiveBoundarySource.until { engine.snapshot.program != nil }
        #expect(try pixel(engine.snapshot.program) == 0xff00_00ff)
        #expect(engine.snapshot.programPreviousScene == nil)
        #expect(engine.snapshot.program?.revision == engine.snapshot.preview?.revision)
    }

    @Test func audioOnlyDeskStillMetersWithoutQueryingVideo() async throws {
        let reads = Atomic<Int>(0)
        let engine = LiveEngine { _ in
            reads.wrappingAdd(1, ordering: .relaxed)
            return [:]
        }
        defer { engine.stopForPrivacy() }
        engine.update(preview: LiveScene(name: "Empty"), program: LiveProgram(), format: format, hasAudio: true)
        engine.mixer.push(LivePCM(samples: [Float](repeating: 0.5, count: 48_000), hostTime: LiveEngine.now),
                          from: .computer)
        try await LiveBoundarySource.until { engine.mixer.masterMeter.peak > 0.25 }
        #expect(reads.load(ordering: .relaxed) == 0)
    }
}
