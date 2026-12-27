import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import OMSLive

@MainActor
private final class LiveTestDriver: LiveInputDriver {
    let onStart: () async throws -> Void
    private(set) var starts = 0
    private(set) var stops = 0

    init(onStart: @escaping () async throws -> Void = {}) { self.onStart = onStart }

    func start() async throws {
        starts += 1
        try await onStart()
    }

    var onUpdate: (LiveFormat) async throws -> Void = { _ in }
    private(set) var updates: [LiveFormat] = []
    func update(format: LiveFormat) async throws {
        updates.append(format)
        try await onUpdate(format)
    }

    func stop() { stops += 1 }
}

@MainActor
struct LiveInputLifecycleTests {
    @Test(.timeLimit(.minutes(1))) func stopDuringStartupCannotRestoreTheOldSource() async throws {
        let hub = LiveInputHub()
        defer { hub.stopAll() }
        let id = UUID()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); release.finish() }
        let driver = LiveTestDriver {
            signal.yield(())
            for await _ in hold { break }
        }
        var old: LiveInputLease?
        let startup = Task {
            try await hub.activate(.video(id), policy: .camera) { lease in old = lease; return driver }
        }
        var entries = entered.makeAsyncIterator()
        try #require(await entries.next() != nil)
        hub.stop(id)
        let pixels = try inputTestPixels()
        try await hub.activate(.video(id), policy: .image) { lease in
            lease.publish(LiveFrame(pixels))
            return nil
        }
        release.finish()
        await #expect(throws: CancellationError.self) { try await startup.value }
        old?.publish(LiveFrame(try inputTestPixels()))
        old?.fail()
        #expect(driver.starts == 1 && driver.stops == 1)
        #expect(hub.frames()[id]?.buffer === pixels)
    }

    @Test(.timeLimit(.minutes(1))) func aDelayedPermissionResultCannotStartAStoppedCapture() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); release.finish() }
        let driver = LiveTestDriver()
        let startup = Task {
            try await hub.activate(.video(id), policy: .camera) { _ in
                signal.yield(())
                for await _ in hold { break }
                return driver
            }
        }
        var entries = entered.makeAsyncIterator()
        try #require(await entries.next() != nil)
        hub.stopAll()
        release.finish()
        await #expect(throws: CancellationError.self) { try await startup.value }
        #expect(driver.starts == 0 && hub.frames().isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func failureBlanksImmediatelyAndNotifiesOnce() async throws {
        let hub = LiveInputHub()
        defer { hub.stopAll() }
        let id = UUID()
        let driver = LiveTestDriver()
        let (events, failure) = AsyncStream<UUID>.makeStream()
        var count = 0
        hub.onFailure = { count += 1; failure.yield($0) }
        defer { failure.finish() }
        var captured: LiveInputLease?
        try await hub.activate(.video(id), policy: .camera) { lease in
            captured = lease
            lease.publish(LiveFrame(try inputTestPixels()))
            return driver
        }
        let lease = try #require(captured)
        try #require(hub.frames()[id] != nil)
        lease.fail()
        #expect(hub.frames().isEmpty)
        lease.fail()
        var updates = events.makeAsyncIterator()
        #expect(await updates.next() == id)
        #expect(count == 1 && driver.stops == 1)
        hub.stop(id)
        #expect(driver.stops == 1)
    }

    @Test func buffersFromAFailedAudioStartupNeverReachTheProgram() async throws {
        let hub = LiveInputHub()
        let received = Mutex(0)
        let block = LivePCM(samples: [1, 1], hostTime: LiveInputLease.now)
        let output: @Sendable (LivePCM) -> Void = { _ in received.withLock { $0 += 1 } }
        await #expect(throws: LiveInputError.self) {
            try await hub.activate(.audio(.computer), policy: .computer, receive: output) { lease in
                LiveTestDriver {
                    lease.deliver(block)
                    throw LiveInputError.startFailed
                }
            }
        }
        #expect(received.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1))) func taskCancellationRevokesAPendingSourceAndStopsItExactlyOnce() async throws {
        let hub = LiveInputHub()
        let (entered, report) = AsyncStream<Void>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { report.finish(); release.finish(); hub.stopAll() }
        let id = UUID()
        let driver = LiveTestDriver {
            report.yield(())
            for await _ in hold { break }
        }
        let start = Task {
            try await hub.activate(.video(id), policy: .camera) { lease in
                lease.publish(LiveFrame(try inputTestPixels()))
                return driver
            }
        }
        var events = entered.makeAsyncIterator()
        try #require(await events.next() != nil)
        #expect(hub.frames().isEmpty)
        start.cancel()
        release.finish()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(hub.frames().isEmpty && driver.stops == 1)
    }

    @Test func aStartupFailureReleasesItsResourcesAndDoesNotDoubleReport() async throws {
        let hub = LiveInputHub()
        let driver = LiveTestDriver { throw LiveInputError.startFailed }
        hub.onFailure = { _ in Issue.record("Startup errors are returned to the caller") }
        await #expect(throws: LiveInputError.self) {
            try await hub.activate(.video(UUID()), policy: .camera) { lease in
                lease.publish(LiveFrame(try inputTestPixels()))
                return driver
            }
        }
        #expect(driver.stops == 1)
        #expect(hub.frames().isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func microphoneFailureDoesNotStopComputerAudioOrVideo() async throws {
        let hub = LiveInputHub()
        let video = LiveTestDriver(), mic = LiveTestDriver(), system = LiveTestDriver()
        let id = UUID()
        let (events, failure) = AsyncStream<LiveAudioInput>.makeStream()
        defer { failure.finish(); hub.stopAll() }
        hub.onAudioFailure = { failure.yield($0) }
        let received = Mutex([LiveAudioInput]())
        var microphone: LiveInputLease?, computer: LiveInputLease?
        try await hub.activate(.audio(.microphone), policy: .microphone, receive: { _ in
            received.withLock { $0.append(.microphone) }
        }) { lease in microphone = lease; return mic }
        try await hub.activate(.audio(.computer), policy: .computer, receive: { _ in
            received.withLock { $0.append(.computer) }
        }) { lease in computer = lease; return system }
        try await hub.activate(.video(id), policy: .camera) { lease in
            lease.publish(LiveFrame(try inputTestPixels()))
            return video
        }
        let block = LivePCM(samples: [0.25, 0.5], hostTime: LiveInputLease.now)
        microphone?.deliver(block)
        microphone?.fail()
        var updates = events.makeAsyncIterator()
        #expect(await updates.next() == .microphone)
        #expect(mic.stops == 1 && system.stops == 0 && video.stops == 0)
        microphone?.deliver(block)
        computer?.deliver(block)
        hub.stopAudio(.computer)
        computer?.deliver(block)
        #expect(received.withLock { $0 } == [.microphone, .computer])
        #expect(hub.frames()[id] != nil)
        hub.stopAll()
        #expect(mic.stops == 1 && system.stops == 1 && video.stops == 1)
        #expect(hub.frames().isEmpty)
    }

    @Test func playbackCannotResumeThroughAnOldLeaseAfterReplacement() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        var stale: LiveInputLease?
        let oldDriver = LiveTestDriver()
        try await hub.activate(.video(id), policy: .camera) { lease in
            stale = lease
            lease.publish(LiveFrame(try inputTestPixels()))
            return oldDriver
        }
        let fresh = LiveTestDriver()
        try await hub.activate(.video(id), policy: .camera) { _ in fresh }
        #expect(oldDriver.stops == 1)
        stale?.publish(LiveFrame(try inputTestPixels()))
        #expect(hub.frames().isEmpty)
        hub.stopAll()
        #expect(fresh.stops == 1)
    }

    @Test(.timeLimit(.minutes(1))) func profileChangesAreCoalescedOnTheSameDriver() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        let (updates, report) = AsyncStream<LiveFormat>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { report.finish(); release.finish(); hub.stopAll() }
        let driver = LiveTestDriver()
        let first = LiveFormat(width: 1920, height: 1080, framesPerSecond: 60)
        let last = LiveFormat(width: 960, height: 540)
        driver.onUpdate = { format in
            report.yield(format)
            if format == first { for await _ in hold { break } }
        }
        try await hub.activate(.video(id), policy: .camera, format: LiveFormat()) { _ in driver }
        hub.update(format: LiveFormat(bitrateKbps: 10_000))
        hub.update(format: LiveFormat(width: 0))
        hub.update(format: first)
        var events = updates.makeAsyncIterator()
        #expect(await events.next() == first)
        hub.update(format: LiveFormat(width: 640, height: 480))
        hub.update(format: last)
        hub.update(format: last)
        release.finish()
        #expect(await events.next() == last)
        #expect(driver.updates == [first, last])
        #expect(driver.starts == 1 && driver.stops == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aProfileChangeDuringStartupAppliesAfterTheDriverStarts() async throws {
        let hub = LiveInputHub()
        let (updates, report) = AsyncStream<LiveFormat>.makeStream()
        defer { report.finish(); hub.stopAll() }
        let target = LiveFormat(width: 1920, height: 1080)
        let driver = LiveTestDriver { [weak hub] in hub?.update(format: target) }
        driver.onUpdate = { report.yield($0) }
        try await hub.activate(.video(UUID()), policy: .camera, format: LiveFormat()) { _ in driver }
        var events = updates.makeAsyncIterator()
        #expect(await events.next() == target)
        #expect(driver.updates == [target])
    }

    @Test(.timeLimit(.minutes(1))) func aRejectedProfileBlanksOnlyTheAffectedSource() async throws {
        let hub = LiveInputHub()
        let badID = UUID(), goodID = UUID()
        let bad = LiveTestDriver(), good = LiveTestDriver(), microphone = LiveTestDriver()
        let (failed, reportFailure) = AsyncStream<UUID>.makeStream()
        let (updated, reportUpdate) = AsyncStream<LiveFormat>.makeStream()
        defer { reportFailure.finish(); reportUpdate.finish(); hub.stopAll() }
        hub.onFailure = { reportFailure.yield($0) }
        bad.onUpdate = { _ in throw LiveInputError.invalidFormat }
        good.onUpdate = { reportUpdate.yield($0) }
        for (id, driver) in [(badID, bad), (goodID, good)] {
            try await hub.activate(.video(id), policy: .camera, format: LiveFormat()) { lease in
                lease.publish(LiveFrame(try inputTestPixels()))
                return driver
            }
        }
        try await hub.activate(.audio(.microphone), policy: .microphone) { _ in microphone }
        let target = LiveFormat(framesPerSecond: 60)
        hub.update(format: target)
        var failures = failed.makeAsyncIterator(), changes = updated.makeAsyncIterator()
        #expect(await failures.next() == badID)
        #expect(await changes.next() == target)
        #expect(Set(hub.frames().keys) == [goodID])
        #expect(bad.stops == 1 && good.starts == 1 && good.stops == 0)
        #expect(microphone.updates.isEmpty && microphone.stops == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aLateConfigurationFailureCannotStopANewSource() async throws {
        let hub = LiveInputHub()
        let id = UUID()
        let original = LiveTestDriver(), replacement = LiveTestDriver()
        let (entered, report) = AsyncStream<Void>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        let (stopped, finish) = AsyncStream<Void>.makeStream()
        defer { report.finish(); release.finish(); finish.finish(); hub.stopAll() }
        hub.onFailure = { _ in Issue.record("A stale source cannot report failure against its replacement") }
        original.onUpdate = { _ in
            report.yield(())
            for await _ in hold { break }
            finish.yield(())
            throw LiveInputError.startFailed
        }
        try await hub.activate(.video(id), policy: .camera, format: LiveFormat()) { _ in original }
        hub.update(format: LiveFormat(framesPerSecond: 60))
        var entries = entered.makeAsyncIterator()
        try #require(await entries.next() != nil)
        try await hub.activate(.video(id), policy: .camera, format: LiveFormat()) { lease in
            lease.publish(LiveFrame(try inputTestPixels()))
            return replacement
        }
        release.finish()
        var completions = stopped.makeAsyncIterator()
        try #require(await completions.next() != nil)
        #expect(hub.frames()[id] != nil)
        #expect(original.stops == 1 && replacement.stops == 0)
    }

    @Test func destroyingTheHubStopsAllDrivers() async throws {
        let driver = LiveTestDriver()
        var hub: LiveInputHub? = LiveInputHub()
        let released = { [weak hub] in hub == nil }
        try await hub?.activate(.video(UUID()), policy: .camera) { _ in driver }
        hub = nil
        #expect(released() && driver.stops == 1)
    }
}
