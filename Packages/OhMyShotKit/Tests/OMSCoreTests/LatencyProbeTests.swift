import OMSCore
import Testing

struct LatencyProbeTests {
    @Test func successfulHelperEndsTheCallersInterval() {
        let probe = LatencyProbe("test.success")
        let helper = probe
        let elapsed = helper.end()
        #expect(!probe.discard())
        #expect(probe.end() == elapsed)
    }

    @Test func cancellationClosesAnIntervalOnlyOnceAcrossCopies() async {
        let probe = LatencyProbe("test.cancelled")
        let closures = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 {
                group.addTask { probe.discard() }
            }
            var count = 0
            for await closed in group where closed { count += 1 }
            return count
        }
        #expect(closures == 1)
        #expect(!probe.discard())
        let elapsed = probe.end()
        #expect(probe.end() == elapsed)
    }
}
