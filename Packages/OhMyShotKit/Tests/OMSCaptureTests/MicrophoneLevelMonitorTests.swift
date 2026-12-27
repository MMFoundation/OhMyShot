import AVFoundation
import Foundation
import OMSCore
import Synchronization
import Testing
@testable import OMSCapture

/// The real monitor and dispatch queue, with no devices, windows or shared resource counters.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct MicrophoneLevelMonitorTests {
    @Test(arguments: [false, true])
    func unavailableInputAndFailedSessionReleaseTheLeaseBeforeRetry(configured: Bool) async throws {
        let resources = ActiveResources()
        let attempts = Mutex<[String]>([])
        let monitor = LiveMicrophoneLevelMonitor(resources: resources) { id, _, _ in
            attempts.withLock { $0.append(id) }
            guard configured else { return nil }
            return MicrophoneLevelSession(startRunning: { false }, stopRunning: {
                attempts.withLock { $0.append("stopped") }
            })
        }
        let (failures, failed) = AsyncStream<(attempt: Int, isIdle: Bool)>.makeStream()
        defer { monitor.stop() }
        var nextFailure = failures.makeAsyncIterator()
        for attempt in 1...2 {
            monitor.start(deviceID: "usb") { event in
                guard case .failed = event else { return failed.finish() }
                failed.yield((attempt, resources.isIdle))
            }
            let failure = try #require(await nextFailure.next())
            #expect(failure.attempt == attempt)
            #expect(failure.isIdle)
            #expect(resources.isIdle)
        }
        failed.finish()
        #expect(await nextFailure.next() == nil)
        let expected = configured ? ["usb", "stopped", "usb", "stopped"] : ["usb", "usb"]
        #expect(attempts.withLock { $0 } == expected)
    }

    @Test(arguments: [false, true])
    func cancellationKeepsTheLeaseUntilTeardownAndSkipsQueuedStarts(duringConfiguration: Bool) async throws {
        let resources = ActiveResources()
        let (steps, step) = AsyncStream<String>.makeStream()
        let releaseSetup = DispatchSemaphore(value: 0)
        let releaseTeardown = DispatchSemaphore(value: 0)
        // Only the test releases the meter queue. A busy main actor must not let setup or teardown advance.
        let monitor = LiveMicrophoneLevelMonitor(resources: resources) { id, _, _ in
            step.yield(id)
            guard id == "first" else { return nil }
            if duringConfiguration { releaseSetup.wait() }
            return MicrophoneLevelSession(startRunning: {
                step.yield("started")
                if !duringConfiguration { releaseSetup.wait() }
                return true
            }, stopRunning: {
                step.yield("stopping")
                releaseTeardown.wait()
            })
        }
        defer {
            monitor.stop()
            releaseSetup.signal()
            releaseTeardown.signal()
        }
        var nextStep = steps.makeAsyncIterator()
        var callbacks = 0
        monitor.start(deviceID: "first") { _ in callbacks += 1 }
        try #require(await nextStep.next() == "first")
        if !duringConfiguration { try #require(await nextStep.next() == "started") }
        monitor.stop()
        // Both the next start and its cancellation queue up behind the unfinished first session.
        monitor.start(deviceID: "cancelled") { _ in callbacks += 1 }
        monitor.stop()
        #expect(resources.snapshot == [.captureStream: 1])
        releaseSetup.signal()
        try #require(await nextStep.next() == "stopping")
        #expect(resources.snapshot == [.captureStream: 1])
        releaseTeardown.signal()
        // A final failed preparation confirms that the queue reached the next request.
        monitor.start(deviceID: "last") { event in
            guard case .failed = event else { return step.finish() }
            step.yield("failed")
        }
        try #require(await nextStep.next() == "last")
        try #require(await nextStep.next() == "failed")
        step.finish()
        #expect(await nextStep.next() == nil)
        #expect(resources.isIdle)
        #expect(callbacks == 0)
    }
}
