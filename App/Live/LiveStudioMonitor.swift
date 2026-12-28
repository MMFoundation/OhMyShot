import Foundation
import OMSLive

/// The controls depend on what is safe to take or send. A new picture of the
/// same inputs should only invalidate its video surface.
struct LiveVideoStatus: Equatable {
    let previewScene: LiveScene?
    let programScene: LiveScene?
    let programPreviousScene: LiveScene?
    let format: LiveFormat?
    let shownSources: Set<UUID>
    let hasPreview: Bool
    let hasProgram: Bool
    let previewBusy: Bool
    let programBusy: Bool
    let renderingFailed: Bool

    init(_ reading: LiveMonitor) {
        previewScene = reading.previewScene
        programScene = reading.programScene
        programPreviousScene = reading.programPreviousScene
        format = reading.format
        shownSources = reading.shownSources
        hasPreview = reading.preview != nil
        hasProgram = reading.program != nil
        previewBusy = reading.previewBusy
        programBusy = reading.programBusy
        renderingFailed = reading.renderingFailed
    }
}

/// Keep the menu's connection label independent of video, counters and queue ages.
struct LiveStreamStatus: Equatable {
    let streamAttemptID: UUID?
    let connection: LivePublishState
    let isSendingVideo: Bool
    let reconnects: Int

    init(_ reading: LiveMonitor) {
        streamAttemptID = reading.streamAttemptID
        connection = reading.connection
        isSendingVideo = reading.isSendingVideo
        reconnects = reading.reconnects
    }
}

/// The full report keeps subsecond timing. Only the statistics popover needs it.
struct LiveStreamSummary: Equatable {
    let seconds: Int
    let kbps: Int
    let missedFrames: Int
    let encoderDrops: Int
    let networkDrops: Int
    let reconnects: Int

    init(_ report: LiveStreamReport) {
        seconds = Int(report.elapsed)
        kbps = report.kbps
        missedFrames = report.missedFrames
        encoderDrops = report.encoderDrops
        networkDrops = report.networkDrops
        reconnects = report.reconnects
    }
}
