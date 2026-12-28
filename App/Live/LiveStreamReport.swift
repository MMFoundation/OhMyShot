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
        guard monitor.streamAttemptID == session.attempt.id else { return String(localized: "Connecting…") }
        switch monitor.connection {
        case .idle, .connecting: return String(localized: "Connecting…")
        case .publishing where monitor.isSendingVideo: return String(localized: "Live")
        case .publishing where !session.hasStarted && monitor.reconnects == 0: return String(localized: "Waiting for video…")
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

    private func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }

    var rows: [(String, String)] {
        [
            (String(localized: "Session duration"), time(elapsed)),
            (String(localized: "Sending video"), time(sending)),
            (String(localized: "Time to first video"), firstVideoMS.map { "\($0) ms" } ?? "—"),
            (String(localized: "Local send rate"), "\(kbps) kb/s"),
            (String(localized: "Last media sent"), lastMediaAgeMS.map { "\($0) ms" } ?? "—"),
            (String(localized: "Last video frame sent"), lastVideoAgeMS.map { "\($0) ms" } ?? "—"),
            (String(localized: "Queued data"), "\(pendingBytes) B · \(queueAgeMS) ms"),
            (String(localized: "Server acknowledged"), acknowledgedBytes.map { "\($0) B" } ?? "—"),
            (String(localized: "Reconnects / consecutive retries"), "\(reconnects) / \(retryStreak)"),
            (String(localized: "Missed frames / busy surfaces"), "\(missedFrames) / \(surfaceDrops)"),
            (String(localized: "Encoder / network drops"), "\(encoderDrops) / \(networkDrops)"),
            (String(localized: "Audio lost to network / mixing"), "\(audioDropMS) ms / \(audioClockDropMS) ms"),
            (String(localized: "Recording surface drops"), "\(movieSurfaceDrops)")
        ]
    }

    var summary: String { rows.map { "\($0.0)  \($0.1)" }.joined(separator: "\n") }
}

struct LiveStreamReportView: View {
    let report: LiveStreamReport
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Streaming Statistics").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                ForEach(report.rows, id: \.0) { label, value in
                    GridRow {
                        Text(verbatim: label).frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: value).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                }
            }
            Text("Times are estimates. Server acknowledgements include RTMP overhead and don’t confirm playback.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(copied ? String(localized: "Copied") : String(localized: "Copy Summary")) {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(report.summary, forType: .string)
            }
        }
        .font(.callout)
        .padding(16)
        .frame(width: 420, alignment: .leading)
    }
}
