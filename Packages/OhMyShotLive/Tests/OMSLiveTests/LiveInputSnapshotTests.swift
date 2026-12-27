import Foundation
import Synchronization
import Testing
@testable import OMSLive

/// Inject window metadata so these tests never inspect or capture a real window.
struct LiveInputSnapshotTests {
    private let first = LiveWindowIdentity(id: 1001, owner: getpid() + 1)
    private let second = LiveWindowIdentity(id: 1002, owner: getpid() + 2)
    private let third = LiveWindowIdentity(id: 1003, owner: getpid() + 3)

    private func add(_ window: LiveWindowIdentity, to store: LiveInputStore) throws -> UUID {
        let id = UUID()
        let lease = LiveInputLease(key: .video(id), policy: .window(window)) { _ in }
        lease.started(at: 1)
        lease.publish(LiveFrame(try inputTestPixels()), at: 1)
        store.put(lease)
        return id
    }

    @Test func oneBatchPerFrameChecksOnlyRequestedWindowsAndNeverReusesAnOldVerdict() throws {
        let calls = Mutex([Set<LiveWindowIdentity>]())
        let available = Mutex(Set([first, second, third]))
        let store = LiveInputStore { targets in
            calls.withLock { $0.append(targets) }
            return available.withLock { $0.intersection(targets) }
        }
        let a = try add(first, to: store)
        let b = try add(second, to: store)
        let duplicate = try add(first, to: store)
        let offAir = try add(third, to: store)
        let visible: Set = [a, b, duplicate]
        #expect(store.snapshot(for: [], at: 1).isEmpty)
        #expect(Set(store.snapshot(for: visible, at: 1.1).keys) == visible)
        #expect(calls.withLock { $0 } == [[first, second]])
        // Polling skips both fresh on-air windows, and still checks the off-air input.
        store.checkDormant(at: 1.11)
        #expect(calls.withLock { $0 } == [[first, second], [third]])
        _ = available.withLock { $0.remove(first) }
        #expect(Set(store.snapshot(for: visible, at: 1.12).keys) == [b])
        #expect(calls.withLock { $0.count } == 3)
        // Seeing a window with that number again cannot readmit a revoked source.
        _ = available.withLock { $0.insert(first) }
        #expect(Set(store.snapshot(at: 1.13).keys) == [b, offAir])
    }

    @Test func aMissingVisibilityResponseFailsClosedForEveryWindow() throws {
        let store = LiveInputStore { _ in [] }
        _ = try add(first, to: store)
        _ = try add(second, to: store)
        let id = UUID()
        let still = LiveInputLease(key: .video(id), policy: .image) { _ in }
        still.publish(LiveFrame(try inputTestPixels()))
        store.put(still)
        #expect(Set(store.snapshot().keys) == [id])
    }

    @Test func revokingWhileTheWindowServerRespondsCannotResurrectAnOldFrame() throws {
        let id = UUID()
        let old = LiveInputLease(key: .video(id), policy: .window(first)) { _ in }
        old.publish(LiveFrame(try inputTestPixels()))
        let store = LiveInputStore { targets in old.revoke(); return targets }
        store.put(old)
        #expect(store.snapshot().isEmpty)
    }

    @MainActor @Test func requestedSourceIDsAndUnfilteredFramesShareTheSameInputs() async throws {
        let hub = LiveInputHub()
        defer { hub.stopAll() }
        let a = UUID(), b = UUID()
        for id in [a, b] {
            try await hub.activate(.video(id), policy: .image) { lease in
                lease.publish(LiveFrame(try inputTestPixels()))
                return nil
            }
        }
        let all = hub.frames()
        let selected = hub.frames(for: [a, UUID()])
        #expect(Set(all.keys) == [a, b])
        #expect(Set(selected.keys) == [a])
        #expect(all[a]?.buffer === selected[a]?.buffer)
        #expect(hub.frames(for: []).isEmpty)
        hub.stop(a)
        #expect(hub.frames(for: [a]).isEmpty)
        #expect(hub.frames()[b] != nil)
    }
}
