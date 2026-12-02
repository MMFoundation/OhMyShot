import CoreGraphics
import CoreMedia
import OMSCore
import Synchronization
import Testing
@testable import OMSRecording

struct WindowRecordingTrackerTests {
    let display = CGRect(x: -1920, y: -250, width: 1920, height: 1080)
    let frame = CGRect(x: -1800, y: -100, width: 300, height: 180)

    func source(_ rect: CGRect, excluded: Set<pid_t> = []) -> WindowTrackingSource {
        .init(windowFrame: rect, displayFrame: display, excludedPIDs: excluded)
    }

    func scene(_ frame: CGRect, intersects: Set<pid_t> = [], visible: Bool = true) -> WindowCaptureScene {
        .init(frame: frame, pid: 7, isOnScreen: visible, intersectingPIDs: intersects)
    }

    @Test func movesBeyondTheOldCropAndResizesWithoutRefreshingTheFilter() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let now = ContinuousClock.now
        let grown = CGRect(origin: frame.origin, size: CGSize(width: 550, height: 330))
        for desired in [grown, grown.offsetBy(dx: 25, dy: 0), grown.offsetBy(dx: 800, dy: 100), frame] {
            let observed = scene(desired)
            let expected = desired.offsetBy(dx: -display.minX, dy: -display.minY)
            #expect(plan.update(for: observed, at: now) == .crop(expected))
            plan.succeeded(source(desired), scene: observed)
            #expect(plan.update(for: observed, at: now) == .none)
        }
    }

    @Test func anotherWindowOfAnExcludedProcessDoesNotRequireRediscovery() {
        var plan = WindowTrackingPlan(applied: source(frame, excluded: [8, 9]))
        let now = ContinuousClock.now
        for pids: Set<pid_t> in [[8], [8, 9], [], [8]] {
            let observed = scene(frame, intersects: pids)
            #expect(plan.applied.permits(observed))
            #expect(plan.update(for: observed, at: now) == .none)
        }
        let unknown = scene(frame, intersects: [8, 10])
        #expect(!plan.applied.permits(unknown))
        #expect(plan.update(for: unknown, at: now) == .refresh)
        plan.succeeded(source(frame, excluded: [8, 9, 10]), scene: unknown)
        #expect(plan.applied.permits(unknown))
        #expect(plan.update(for: unknown, at: now) == .none)
    }

    @Test func aSustainedDragUsesOneIsolatedFilterThenRestoresTheBackdropWithoutRediscovery() {
        var plan = WindowTrackingPlan(applied: source(frame), supportsMotion: true)
        let start = ContinuousClock.now
        let second = frame.offsetBy(dx: 20, dy: 0)
        let isolated = WindowTrackingSource(windowFrame: second, displayFrame: nil, excludedPIDs: [])
        var last = frame
        for tick in 1...20 {
            last = frame.offsetBy(dx: CGFloat(tick * 10), dy: 0)
            let observation = scene(last)
            let update = plan.update(for: observation, at: start + .milliseconds(tick * 50))
            switch tick {
            case 1:
                #expect(update == .none)
                #expect(plan.pollInterval == .milliseconds(20))
            case 2:
                #expect(update == .isolate)
                #expect(plan.pollInterval == .milliseconds(50))
                plan.succeeded(isolated, scene: observation, update: update)
            default:
                #expect(update == .none)
                #expect(plan.applied.permits(observation))
            }
        }
        let rest = scene(last)
        #expect(plan.update(for: rest, at: start + .milliseconds(1119)) == .none)
        let restore = plan.update(for: rest, at: start + .milliseconds(1120))
        #expect(restore == .restore(last.offsetBy(dx: -display.minX, dy: -display.minY)))
        plan.succeeded(source(last), scene: rest, update: restore)
        #expect(plan.update(for: rest, at: start + .milliseconds(1170)) == .none)
        #expect(plan.motionBackdrop == nil)
    }

    @Test func aSingleMoveGetsExactlyOneCropAfterOneConfirmationSample() {
        var plan = WindowTrackingPlan(applied: source(frame), supportsMotion: true)
        let start = ContinuousClock.now
        let moved = frame.offsetBy(dx: 400, dy: 0), observed = scene(moved)
        #expect(plan.update(for: observed, at: start) == .none)
        #expect(plan.pollInterval == .milliseconds(20))
        let update = plan.update(for: observed, at: start + plan.pollInterval)
        #expect(update == .crop(moved.offsetBy(dx: -display.minX, dy: -display.minY)))
        #expect(plan.pollInterval == .milliseconds(50))
        plan.succeeded(source(moved), scene: observed, update: update)
        #expect(plan.update(for: observed, at: start + .milliseconds(70)) == .none)
    }

    @Test func aFailedMotionSwitchRetriesAndSettlingWithANewOccluderRequiresAFreshFilter() {
        var plan = WindowTrackingPlan(applied: source(frame), supportsMotion: true)
        let start = ContinuousClock.now
        let first = frame.offsetBy(dx: 10, dy: 0), second = frame.offsetBy(dx: 20, dy: 0)
        #expect(plan.update(for: scene(first), at: start) == .none)
        let isolate = plan.update(for: scene(second), at: start + plan.pollInterval)
        #expect(isolate == .isolate)
        plan.failed(isolate, at: start + .milliseconds(50))
        #expect(plan.update(for: scene(second), at: start + .milliseconds(299)) == .none)
        #expect(plan.update(for: scene(second), at: start + .milliseconds(300)) == .isolate)
        let isolated = WindowTrackingSource(windowFrame: second, displayFrame: nil, excludedPIDs: [])
        plan.succeeded(isolated, scene: scene(second), update: .isolate)
        #expect(plan.update(for: scene(second, intersects: [42]), at: start + .milliseconds(350)) == .refresh)
    }

    @Test func slowerFilterChangesAreRateLimitedDuringContinuousChurn() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let start = ContinuousClock.now
        var refreshes = [Int]()
        for tick in 0..<120 {
            let id = pid_t(tick + 1)
            let next = scene(frame, intersects: [id])
            if plan.update(for: next, at: start.advanced(by: .milliseconds(tick * 16))) == .refresh {
                refreshes.append(tick)
                plan.succeeded(source(frame, excluded: [id]), scene: next)
            }
        }
        #expect(refreshes == [0, 16, 32, 48, 64, 80, 96, 112])
    }

    @Test func failedFilterAndConfigurationReconcileEvenWhenTheWindowReturnsToItsInitialFrame() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let start = ContinuousClock.now
        let crossing = scene(frame.offsetBy(dx: -400, dy: 0))
        #expect(plan.update(for: crossing, at: start) == .refresh)
        plan.failed(.refresh, at: start)
        var now = start
        for delay in [250, 500, 1000, 2000, 2000] {
            #expect(plan.update(for: scene(frame), at: now.advanced(by: .milliseconds(delay - 1))) == .none)
            now = now.advanced(by: .milliseconds(delay))
            #expect(plan.update(for: scene(frame), at: now) == .refresh)
            plan.failed(.refresh, at: now)
        }
        plan.succeeded(source(frame), scene: scene(frame))
        #expect(plan.update(for: scene(frame), at: now) == .none)
    }

    @Test func failedCropRetriesAtRestEvenIfDesiredGeometryReverts() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let now = ContinuousClock.now
        let update = plan.update(for: scene(frame.offsetBy(dx: 30, dy: 0)), at: now)
        plan.failed(update, at: now)
        #expect(plan.applied.windowFrame == frame)
        #expect(plan.update(for: scene(frame), at: now.advanced(by: .milliseconds(249))) == .none)
        #expect(plan.update(for: scene(frame), at: now.advanced(by: .milliseconds(250))) ==
            .crop(frame.offsetBy(dx: -display.minX, dy: -display.minY)))
    }

    @Test func spanningAndOffscreenWindowsRecoverWhenTheyReturn() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let now = ContinuousClock.now
        let off = scene(frame, visible: false)
        #expect(plan.update(for: off, at: now) == .refresh)
        let independent = WindowTrackingSource(windowFrame: frame, displayFrame: nil, excludedPIDs: [])
        plan.succeeded(independent, scene: off)
        #expect(plan.update(for: off, at: now.advanced(by: .seconds(1))) == .none)
        #expect(plan.update(for: scene(frame), at: now.advanced(by: .seconds(1))) == .refresh)
        let spanning = scene(frame.offsetBy(dx: -400, dy: 0))
        plan.succeeded(.init(windowFrame: spanning.frame, displayFrame: nil, excludedPIDs: []), scene: spanning)
        #expect(plan.update(for: spanning, at: now.advanced(by: .seconds(2))) == .none)
        #expect(plan.update(for: scene(frame), at: now.advanced(by: .seconds(2))) == .refresh)
    }

    @Test func aWindowReturningDuringRefreshDoesNotGetStuckInIndependentCapture() {
        var plan = WindowTrackingPlan(applied: source(frame))
        let now = ContinuousClock.now
        let observed = scene(frame, intersects: [10])
        #expect(plan.update(for: observed, at: now) == .refresh)
        let spanning = frame.offsetBy(dx: -400, dy: 0)
        plan.succeeded(.init(windowFrame: spanning, displayFrame: nil, excludedPIDs: []), scene: observed)
        #expect(plan.update(for: observed, at: now + .milliseconds(50)) == .none)
        #expect(plan.update(for: observed, at: now + .milliseconds(250)) == .refresh)
    }

    @Test func nativeWindowFramesUseTheCutoffWithoutReadingQuartz() {
        let time = CMTime(value: 2, timescale: 1)
        let isolated = WindowTrackingSource(windowFrame: frame, displayFrame: nil, excludedPIDs: [])
        let gate = WindowFrameAdmission.window(isolated, from: time, read: {
            Issue.record("SCK already isolates the selected window")
            return nil
        })
        #expect(!gate.accepts(.invalid))
        #expect(!gate.accepts(.zero))
        #expect(gate.accepts(time))
        #expect(gate.accepts(time + time))
    }

    @Test func writerGateRejectsMissingMovedHiddenOccludedAndStaleFrames() {
        let time = CMTime(value: 2, timescale: 1)
        func admits(_ observed: WindowCaptureScene?, _ timestamp: CMTime = CMTime(value: 2, timescale: 1)) -> Bool {
            WindowFrameAdmission.window(source(frame, excluded: [8]), from: time, read: { observed }).accepts(timestamp)
        }
        #expect(admits(scene(frame, intersects: [8])))
        #expect(!admits(nil))
        #expect(!admits(scene(frame, visible: false)))
        #expect(!admits(scene(frame.offsetBy(dx: 1, dy: 0))))
        #expect(!admits(scene(frame, intersects: [9])))
        #expect(!admits(scene(frame), .zero))
        #expect(!WindowFrameAdmission.blocked.accepts(time))
    }

    @MainActor @Test func aRecoveredObservationResetsCloseConfirmationAndTwoMissesEndSamplingOnce() async {
        let observed = scene(frame)
        let readings = Mutex<[WindowCaptureScene?]>([nil, observed, nil, nil, observed])
        var closed = 0
        let tracker = WindowRecordingTracker(applied: source(frame), isCurrent: { true }, read: {
            readings.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }, crop: { _, _ in Issue.record("Unexpected crop") }, refresh: { _ in
            Issue.record("Unexpected refresh")
            return source(frame)
        }, didApply: { _ in Issue.record("Unexpected update") }, onTargetClosed: { closed += 1 })
        for _ in 0..<3 {
            await tracker.tick()
            #expect(closed == 0)
        }
        await tracker.tick()
        #expect(closed == 1)
        await tracker.tick()
        #expect(closed == 1)
        #expect(readings.withLock { $0.count } == 1)
    }

    @MainActor @Test func cancellationDuringARefreshRejectsItsCompletionAndAllLaterTicks() async {
        let crossing = scene(frame.offsetBy(dx: -400, dy: 0))
        var tracker: WindowRecordingTracker?
        var refreshes = 0
        var commits = 0
        tracker = WindowRecordingTracker(applied: source(frame), isCurrent: { true }, read: { crossing }, crop: { _, _ in
            Issue.record("A spanning window cannot use a crop-only update")
        }, refresh: { valid in
            refreshes += 1
            #expect(valid())
            tracker?.cancel()
            await Task.yield()
            #expect(!valid())
            return source(frame)
        }, didApply: { _ in commits += 1 })
        await tracker?.tick()
        await tracker?.tick()
        tracker = nil
        #expect(refreshes == 1)
        #expect(commits == 0)
    }
}
