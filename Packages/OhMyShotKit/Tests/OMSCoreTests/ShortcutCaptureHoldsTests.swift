import Foundation
import Testing
@testable import OMSCore

/// A shortcut's capture is held from the moment it is kept until the shortcut has its file, and let go then, whether
/// the shortcut read the file, failed, or was cancelled: with Keep Captures at Never and no card it is all that keeps
/// the capture, and nothing may keep it afterwards.
@MainActor
struct ShortcutCaptureHoldsTests {
    private struct ReadFailed: Error {}
    @MainActor private final class ReleaseLog { var ids: [UUID] = [] }

    private let capture = UUID()
    private let holds: ShortcutCaptureHolds
    private let log: ReleaseLog
    private var released: [UUID] { log.ids }

    init() {
        let log = ReleaseLog()
        self.log = log
        holds = ShortcutCaptureHolds { log.ids.append($0) }
    }

    @Test func aKeptCaptureIsHeldUntilItsFileIsReadThenLetGo() async {
        let file = await holds.holding { hold in
            hold(capture)
            // What would let it go now (no card, Keep Captures at Never) finds it held, and leaves it.
            #expect(holds.heldIDs == [capture])
            #expect(released.isEmpty)
            return "read"
        }
        #expect(file == "read")
        #expect(holds.heldIDs.isEmpty)
        #expect(released == [capture])
    }

    @Test func aFailedReadLetsTheCaptureGo() async {
        await #expect(throws: ReadFailed.self) {
            try await holds.holding { hold in
                hold(capture)
                throw ReadFailed()
            }
        }
        #expect(holds.heldIDs.isEmpty)
        #expect(released == [capture])
    }

    @Test func aCancelledShortcutLetsTheCaptureGo() async throws {
        let shortcut = Task { @MainActor in
            try await holds.holding { hold in
                hold(capture)
                try await Task.sleep(for: .seconds(60))
            }
        }
        defer { shortcut.cancel() }
        try await requireEventually { holds.heldIDs == [capture] }
        shortcut.cancel()
        await #expect(throws: CancellationError.self) { try await shortcut.value }
        #expect(holds.heldIDs.isEmpty)
        #expect(released == [capture])
    }

    /// The capture waits on the overlay, which a stopped shortcut doesn't end: the area chosen after the shortcut was
    /// stopped is still kept, held, and let go once the shortcut's work returns.
    @Test func aShortcutStoppedWhileChoosingLetsTheCaptureGoOnceItIsKept() async throws {
        let overlay = TestGate()
        let shortcut = Task { @MainActor in
            await holds.holding { hold -> String? in
                await overlay.wait()
                hold(capture)
                #expect(holds.heldIDs == [capture])
                return Task.isCancelled ? nil : "read"
            }
        }
        defer { shortcut.cancel(); overlay.open() }
        try await requireEventually { overlay.arrivals == 1 }
        shortcut.cancel()
        #expect(released.isEmpty)
        overlay.open()
        #expect(await shortcut.value == nil)
        #expect(holds.heldIDs.isEmpty)
        #expect(released == [capture])
    }

    @Test func aPinnedCaptureIsLeftAsAPinWithoutAShortcutLeavesIt() async {
        let file = await holds.holding(lettingGo: false) { hold in
            hold(capture)
            #expect(holds.heldIDs == [capture])
            return "read"
        }
        #expect(file == "read")
        #expect(holds.heldIDs.isEmpty)
        #expect(released.isEmpty)
    }

    @Test func aShortcutThatKeptNothingLetsNothingGo() async {
        let file: String? = await holds.holding { _ in nil }
        #expect(file == nil)
        #expect(released.isEmpty)
    }

    @Test func aHoldAfterTheShortcutEndedHoldsNothing() async {
        var late: ((UUID) -> Void)?
        await holds.holding { hold in late = hold }
        late?(UUID())
        #expect(holds.heldIDs.isEmpty)
        #expect(released.isEmpty)
    }
}
