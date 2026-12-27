import Foundation
import OSLog
import os

/// Times one occurrence of a latency-critical path, such as hotkey to overlay.
///
/// The duration is logged as a persisted notice (`latency <name> <ms> ms`) for `Scripts/latency.sh`,
/// because signposts reach the log store only while a tool is recording. The signpost interval is
/// still emitted for Instruments.
public struct LatencyProbe: Sendable {
    private let name: StaticString
    private let start = ContinuousClock.now
    private let state: OSSignpostIntervalState
    // Copies passed into helpers still own one signpost interval.
    private let duration = OSAllocatedUnfairLock<Double?>(initialState: nil)

    public init(_ name: StaticString) {
        self.name = name
        state = Log.signposter.beginInterval(name, id: Log.signposter.makeSignpostID())
    }

    /// Ends the measurement and returns the elapsed time in milliseconds.
    @discardableResult
    public func end() -> Double {
        finish(recordingLatency: true).milliseconds
    }

    /// Closes an unsuccessful interval without a latency sample. Safe in a defer after a successful end().
    @discardableResult
    public func discard() -> Bool {
        finish(recordingLatency: false).didFinish
    }

    private func finish(recordingLatency: Bool) -> (milliseconds: Double, didFinish: Bool) {
        duration.withLock { previous in
            if let previous { return (previous, false) }
            let milliseconds = Self.milliseconds(ContinuousClock.now - start)
            previous = milliseconds
            Log.signposter.endInterval(name, state)
            if recordingLatency {
                Log.performance.notice("latency \(String(describing: name), privacy: .public) \(milliseconds, format: .fixed(precision: 2), privacy: .public) ms")
            }
            return (milliseconds, true)
        }
    }

    fileprivate static func milliseconds(_ elapsed: Duration) -> Double {
        Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
    }
}

/// One startup, from the built-in shortcut callback until the selection can receive a drag. Emit a single
/// notice so simultaneous sessions never mix and an early cancellation cannot count as a fast success.
@MainActor
public final class HotkeyLatencyProbe {
    public enum Mode: String, Sendable { case area, allInOne, window }
    public enum Event: Sendable { case visible, frozen, ready, cancelled, failed }

    private let name: String
    private let frozen: Bool
    private let start: ContinuousClock.Instant
    private let emit: (String) -> Void
    private var visibleAt: Double?
    private var frozenAt: Double?
    private var inputAt: Double?
    private var finished = false

    public init(mode: Mode, frozen: Bool, start: ContinuousClock.Instant, emit: ((String) -> Void)? = nil) {
        name = "hotkey.\(mode.rawValue).\(frozen ? "frozen" : "live")"
        self.frozen = frozen
        self.start = start
        self.emit = emit ?? { line in Log.performance.notice("\(line, privacy: .public)") }
    }

    public func mark(_ event: Event, at time: ContinuousClock.Instant = .now) {
        guard !finished else { return }
        let elapsed = LatencyProbe.milliseconds(time - start)
        switch event {
        case .visible: visibleAt = visibleAt ?? elapsed
        case .frozen: if frozen { frozenAt = frozenAt ?? elapsed }
        case .ready: inputAt = inputAt ?? elapsed
        case .cancelled: return finish("cancelled")
        case .failed: return finish("failed")
        }
        guard let visibleAt, let inputAt, !frozen || frozenAt != nil else { return }
        // A fast, already prepared frame may arrive before AppKit has ordered the panels in.
        finish("success", ready: max(visibleAt, inputAt, frozenAt ?? 0))
    }

    private func finish(_ outcome: String, ready: Double? = nil) {
        finished = true
        func value(_ duration: Double?) -> String {
            guard let duration else { return "-" }
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), duration)
        }
        emit("latency \(name) \(outcome) \(value(visibleAt)) \(value(frozenAt)) \(value(ready))")
    }
}
