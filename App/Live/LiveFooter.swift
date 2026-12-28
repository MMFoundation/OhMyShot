import AppKit
import OMSLive
import SwiftUI

struct LiveFooter: View {
    let model: LiveStudioModel
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if model.recording {
                    let elapsed = duration(model.movieSeconds)
                    Label(elapsed, systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                        .fixedSize()
                        .help("Local recording")
                        .accessibilityLabel("Local recording")
                        .accessibilityValue(Text(verbatim: elapsed))
                    if model.movieDrops > 0 {
                        Text("Recording drops \(model.movieDrops)")
                            .foregroundStyle(.orange)
                            .fixedSize()
                    }
                } else if let file = model.savedFile {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                        Label("Show Recording", systemImage: "folder")
                    }
                    .buttonStyle(.link)
                }

                if model.streamSession != nil, let summary = model.streamSummary {
                    Label(model.streamStatusTitle, systemImage: "antenna.radiowaves.left.and.right")
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(verbatim: duration(summary.seconds)).fixedSize().help("Session duration")
                    if !model.isPreparingStream {
                        Text("\(summary.kbps) kb/s").fixedSize().help("Local send rate")
                        StreamLosses(summary: summary)
                    }
                } else if !model.recording {
                    Label("Only Program goes to the outputs. Audio changes take effect immediately.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
                if model.streamSummary != nil {
                    Button("Streaming Statistics", systemImage: "chart.xyaxis.line") { details = true }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Streaming Statistics")
                        .popover(isPresented: $details) {
                            LiveStatisticsPopover(model: model)
                        }
                }
                let format = model.desk.profile.format
                Text(verbatim: "\(format.width) × \(format.height) · \(format.framesPerSecond) fps")
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .monospacedDigit()
            ForEach(LiveStudioModel.Notice.allCases, id: \.self) { scope in
                if let notice = model.notices[scope] {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).accessibilityHidden(true)
                        Text(verbatim: notice)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if scope == .incompleteMovie && model.canOpenRecordingFolder {
                            Button("Open Recording Folder") { model.openRecordingFolder() }
                                .buttonStyle(.link)
                                .accessibilityIdentifier("live.recording.openFolder")
                        }
                        Button("Dismiss", systemImage: "xmark") { model.notices[scope] = nil }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Dismiss")
                    }
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }
}

private struct StreamLosses: View {
    let summary: LiveStreamSummary

    var body: some View {
        let drops = Text("Missed \(summary.missedFrames) · Encoder \(summary.encoderDrops) · Network \(summary.networkDrops)")
        let attempts = Text("Reconnects \(summary.reconnects)")
        let loss = summary.missedFrames > 0 || summary.encoderDrops > 0 || summary.networkDrops > 0
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                drops
                attempts
            }
            HStack(spacing: 10) {
                Label {
                    Text(verbatim: "\(summary.missedFrames) · \(summary.encoderDrops) · \(summary.networkDrops)")
                } icon: {
                    Image(systemName: loss ? "exclamationmark.triangle" : "film")
                }
                .help(drops).accessibilityLabel(drops)
                Label {
                    Text(verbatim: "\(summary.reconnects)")
                } icon: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(attempts).accessibilityLabel(attempts)
            }
        }
        .foregroundStyle(.secondary)
    }
}

private struct LiveStatisticsPopover: View {
    let model: LiveStudioModel

    var body: some View {
        if let report = model.streamReport { LiveStreamReportView(report: report) }
    }
}
