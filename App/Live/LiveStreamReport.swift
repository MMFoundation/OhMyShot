import AppKit
import Foundation
import OMSLive
import SwiftUI

extension LiveStudioModel {
    /// The launcher and the desk share this label. An accepted connection can still be waiting for video.
    var streamStatusTitle: String {
        guard let session = streamSession else { return String(localized: "Disconnected") }
        switch session.stage {
        case .readingKey, .attaching: return String(localized: "Preparing…")
        case .stopping: return String(localized: "Stopping…")
        case .attached: break
        }
        let status = streamStatus
        guard status.streamAttemptID == session.attempt.id else { return String(localized: "Connecting…") }
        switch status.connection {
        case .idle, .connecting: return String(localized: "Connecting…")
        case .publishing where status.isSendingVideo: return String(localized: "Live")
        case .publishing where !session.hasStarted && status.reconnects == 0: return String(localized: "Waiting for video…")
        case .publishing, .reconnecting: return String(localized: "Recovering…")
        case .failed, .rejected: return String(localized: "Disconnected")
        }
    }
}

/// Keep a numeric summary after Stop without retaining scene names, server details, credentials or frames.
/// Sending time is estimated at the monitor polling rate and excludes connection and video recovery.
struct LiveStreamReport {
    private let started = LiveEngine.now
    private var sendingSince: Double?
    private var accumulated: Double = 0
    private var finished = false
    private(set) var elapsed: Double = 0
    private(set) var sending: Double = 0
    private(set) var firstVideoMS: Int?
    private(set) var kbps = 0
    private(set) var pendingBytes = 0
    private(set) var queueAgeMS = 0
    private(set) var lastMediaAgeMS: Int?
    private(set) var lastVideoAgeMS: Int?
    private(set) var acknowledgedBytes: UInt64?
    private(set) var reconnects = 0
    private(set) var retryStreak = 0
    private(set) var missedFrames = 0
    private(set) var surfaceDrops = 0
    private(set) var encoderDrops = 0
    private(set) var networkDrops = 0
    private(set) var audioDropMS = 0
    private(set) var audioClockDropMS = 0
    private(set) var movieSurfaceDrops = 0

    mutating func preparing() {
        if !finished { advance(sending: false) }
    }

    mutating func update(_ monitor: LiveMonitor) {
        guard !finished else { return }
        advance(sending: monitor.isSendingVideo)
        kbps = monitor.kbps
        pendingBytes = monitor.pendingBytes
        queueAgeMS = monitor.queueAgeMilliseconds
        lastMediaAgeMS = monitor.lastMediaAgeMilliseconds
        lastVideoAgeMS = monitor.lastVideoAgeMilliseconds
        acknowledgedBytes = monitor.acknowledgedWireBytes
        retryStreak = monitor.retryStreak
        updateTotals(monitor)
    }

    /// After draining, the last real-time rate and queue samples remain useful. Only refresh totals.
    mutating func updateTotals(_ monitor: LiveMonitor) {
        if monitor.hasEverSentVideo && firstVideoMS == nil { firstVideoMS = Int(elapsed * 1000) }
        reconnects = monitor.reconnects
        missedFrames = monitor.missedFrames
        surfaceDrops = monitor.surfaceDrops
        encoderDrops = monitor.encoderDrops
        networkDrops = monitor.networkDrops
        audioDropMS = monitor.audioDropMilliseconds
        audioClockDropMS = monitor.audioClockDropMilliseconds
        movieSurfaceDrops = monitor.movieSurfaceDropsDuringStream
    }

    mutating func finish() {
        guard !finished else { return }
        advance(sending: false)
        finished = true
    }

    private mutating func advance(sending nowSending: Bool) {
        let now = LiveEngine.now
        elapsed = max(0, now - started)
        if nowSending && sendingSince == nil {
            sendingSince = now
        } else if !nowSending, let since = sendingSince {
            accumulated += max(0, now - since)
            sendingSince = nil
        }
        sending = accumulated + (sendingSince.map { max(0, now - $0) } ?? 0)
    }

    fileprivate struct Metric: Identifiable {
        let title: String
        let value: String
        var warning = false
        var id: String { title }
    }

    fileprivate var timings: LiveReportTimings {
        // The monitor samples much faster than the displayed clocks. Compare at display precision.
        LiveReportTimings(elapsed: Int(elapsed), sending: Int(sending), kbps: kbps)
    }

    fileprivate var delivery: [Metric] {
        [
            Metric(title: String(localized: "Time to first video"), value: firstVideoMS.map { "\($0) ms" } ?? "—"),
            Metric(title: String(localized: "Last media sent"), value: lastMediaAgeMS.map { "\($0) ms" } ?? "—"),
            Metric(title: String(localized: "Last video frame sent"), value: lastVideoAgeMS.map { "\($0) ms" } ?? "—"),
            Metric(title: String(localized: "Queued data"), value: "\(pendingBytes) B · \(queueAgeMS) ms"),
            Metric(title: String(localized: "Server acknowledged"), value: acknowledgedBytes.map { "\($0) B" } ?? "—"),
            Metric(title: String(localized: "Reconnects / consecutive retries"), value: "\(reconnects) / \(retryStreak)", warning: retryStreak > 0)
        ]
    }

    fileprivate var losses: [Metric] {
        [
            Metric(title: String(localized: "Missed frames / busy surfaces"), value: "\(missedFrames) / \(surfaceDrops)",
                   warning: missedFrames > 0 || surfaceDrops > 0),
            Metric(title: String(localized: "Encoder / network drops"), value: "\(encoderDrops) / \(networkDrops)",
                   warning: encoderDrops > 0 || networkDrops > 0),
            Metric(title: String(localized: "Audio lost to network / mixing"), value: "\(audioDropMS) ms / \(audioClockDropMS) ms",
                   warning: audioDropMS > 0 || audioClockDropMS > 0),
            Metric(title: String(localized: "Recording surface drops"), value: "\(movieSurfaceDrops)", warning: movieSurfaceDrops > 0)
        ]
    }

    var summary: String {
        (timings.metrics + delivery + losses).map { "\($0.title)  \($0.value)" }.joined(separator: "\n")
    }
}

fileprivate struct LiveReportTimings {
    let elapsed: Int
    let sending: Int
    let kbps: Int

    var metrics: [LiveStreamReport.Metric] {
        [
            .init(title: String(localized: "Session duration"), value: Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond))),
            .init(title: String(localized: "Sending video"), value: Duration.seconds(sending).formatted(.time(pattern: .hourMinuteSecond))),
            .init(title: String(localized: "Local send rate"), value: "\(kbps) kb/s")
        ]
    }
}

private struct LiveReportHighlights: View {
    let timings: LiveReportTimings

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            ForEach(timings.metrics) { metric in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: metric.title).foregroundStyle(.secondary)
                    Text(verbatim: metric.value).font(.title3.weight(.semibold)).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct LiveStreamReportView: View {
    let report: LiveStreamReport
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Streaming Statistics").font(.headline)
                Spacer()
                Button(copied ? String(localized: "Copied") : String(localized: "Copy Summary")) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.summary, forType: .string)
                }
                .controlSize(.small)
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { copied = false }
                }
            }
            LiveReportHighlights(timings: report.timings)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(report.delivery) { LiveReportRow(metric: $0) }
                Divider()
                ForEach(report.losses) { LiveReportRow(metric: $0) }
            }
            Text("Times are estimates. Server acknowledgements include RTMP overhead and don’t confirm playback.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(16)
        .frame(width: 464, alignment: .leading)
    }
}

/// Row-sized, value-only inputs keep live age samples from invalidating static counters.
private struct LiveReportRow: View {
    let metric: LiveStreamReport.Metric

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: metric.title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: metric.value).monospacedDigit().multilineTextAlignment(.trailing)
                .fontWeight(metric.warning ? .semibold : .regular)
        }
        .accessibilityElement(children: .combine)
    }
}
