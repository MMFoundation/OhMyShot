import Foundation
import Synchronization
import Testing
@testable import OMSLive

struct LiveInputConcurrencyTests {
    @Test func concurrentRetirementCannotPublishOldPixelsOrReportTwice() async throws {
        let store = LiveInputStore()
        let id = UUID()
        let failures = Mutex(0)
        let old = LiveInputLease(key: .video(id), policy: .image) { _ in failures.withLock { $0 += 1 } }
        let replacement = LiveInputLease(key: .video(id), policy: .image) { _ in }
        let originalPixels = LiveFrame(try inputTestPixels())
        let replacementPixels = LiveFrame(try inputTestPixels())
        old.publish(originalPixels)
        store.put(old)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<2000 { old.publish(originalPixels) }
            }
            group.addTask {
                for _ in 0..<2000 { _ = store.snapshot() }
            }
            for _ in 0..<8 { group.addTask { old.fail() } }
            group.addTask {
                replacement.publish(replacementPixels)
                store.put(replacement)
                for _ in 0..<500 {
                    if store.snapshot()[id]?.buffer !== replacementPixels.buffer {
                        Issue.record("A replacement read the old pixels")
                        break
                    }
                }
            }
        }
        #expect(failures.withLock { $0 } == 1)
        #expect(store.snapshot()[id]?.buffer === replacementPixels.buffer)
        #expect(old.frame() == nil)
    }

    @Test func noMixerCallbackOutlivesStop() async {
        let ended = Mutex(false)
        let late = Mutex(0)
        let audio = LiveInputLease(key: .audio(.microphone), policy: .microphone, receive: { _ in
            if ended.withLock({ $0 }) { late.withLock { $0 += 1 } }
        }, failure: { _ in })
        audio.started()
        let block = LivePCM(samples: [1, 1], hostTime: LiveInputLease.now)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { for _ in 0..<500 { audio.deliver(block) } }
            }
            group.addTask {
                audio.revoke()
                ended.withLock { $0 = true }
            }
        }
        audio.deliver(block)
        #expect(late.withLock { $0 } == 0)
    }
}
