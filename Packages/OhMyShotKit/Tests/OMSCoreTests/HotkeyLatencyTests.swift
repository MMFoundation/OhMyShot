import Testing
@testable import OMSCore

@MainActor
struct HotkeyLatencyTests {
    @Test func startupRecordsTheFirstOccurrenceOfEachMilestoneOnly() {
        let start = ContinuousClock.now
        var records: [String] = []
        let probe = HotkeyLatencyProbe(mode: .area, frozen: true, start: start) { records.append($0) }
        probe.mark(.visible, at: start + .milliseconds(12))
        probe.mark(.frozen, at: start + .milliseconds(76))
        probe.mark(.frozen, at: start + .milliseconds(80))
        #expect(records.isEmpty)
        probe.mark(.ready, at: start + .milliseconds(125))
        probe.mark(.cancelled)
        #expect(records == ["latency hotkey.area.frozen success 12.00 76.00 125.00"])
    }

    @Test func liveStartupNeedsNoFrameAndInputWaitsForPanelPresentation() {
        let start = ContinuousClock.now
        var records: [String] = []
        let probe = HotkeyLatencyProbe(mode: .allInOne, frozen: false, start: start) { records.append($0) }
        probe.mark(.ready, at: start + .milliseconds(2))
        #expect(records.isEmpty)
        probe.mark(.visible, at: start + .milliseconds(3))
        #expect(records == ["latency hotkey.allInOne.live success 3.00 - 3.00"])
    }

    @Test func cancellationAndFailureCannotTurnIntoSuccessWhenALateFrameArrives() {
        let start = ContinuousClock.now
        var records: [String] = []
        for event in [HotkeyLatencyProbe.Event.cancelled, .failed] {
            let probe = HotkeyLatencyProbe(mode: .area, frozen: true, start: start) { records.append($0) }
            probe.mark(.visible, at: start + .milliseconds(7))
            probe.mark(event)
            probe.mark(.frozen)
            probe.mark(.ready)
        }
        #expect(records == ["latency hotkey.area.frozen cancelled 7.00 - -", "latency hotkey.area.frozen failed 7.00 - -"])
    }
}
