import AppKit
import Foundation
import OMSCapture
import OMSCore
import OMSRecording
import OMSUI
import OSLog

extension RecordingCoordinator {
    /// A continuation owns the exact revision selected on the card. Keep it through the picker,
    /// countdown, a restart and finishing, even when Quick Access expires in the meantime.
    final class MovieSource {
        let entry: HistoryItem
        let url: URL
        let stamp: RegularFileStamp
        private let release: (() -> Void)?

        init(entry: HistoryItem, url: URL, stamp: RegularFileStamp, release: (() -> Void)?) {
            self.entry = entry
            self.url = url
            self.stamp = stamp
            self.release = release
        }

        isolated deinit { release?() }
    }

    func continuationSource(for item: QuickAccessItem) -> MovieSource? {
        guard item.media == .movie, let entry = history.item(forFileAt: item.fileURL),
              entry.media == .movie, item.id == entry.id, item.contentRevision == entry.effectiveContentRevision,
              let stamp = RegularFileStamp(item.fileURL), canDeliverRecording(id: entry.id, at: item.fileURL) else { return nil }
        return MovieSource(entry: entry, url: item.fileURL, stamp: stamp, release: acquireDeliveryLease?(entry.id))
    }

    func sourceIsCurrent(_ source: MovieSource) -> Bool {
        guard let current = history.item(forFileAt: source.url), current.id == source.entry.id,
              current.effectiveContentRevision == source.entry.effectiveContentRevision,
              RegularFileStamp(source.url) == source.stamp else { return false }
        return canDeliverRecording(id: current.id, at: source.url, notify: false)
    }

    /// Only publish the combined copy if both revisions survived rendering and thumbnail creation.
    /// The older movie was never authorized for a fresh automatic upload.
    func deliverContinuation(
        _ source: MovieSource, appending tail: URL, displayID: CGDirectDisplayID, clipboard: Int,
        validTail: () -> Bool = { true }
    ) async -> TimeInterval? {
        let joined = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: joined) }
        do {
            guard sourceIsCurrent(source), validTail(), let stamp = RegularFileStamp(tail) else { throw CocoaError(.fileReadUnknown) }
            let (movie, start) = try await RecordingFinisher.join(source.url, with: tail, to: joined)
            let thumbnail = await HistoryStore.thumbnail(of: joined, maxPixels: QuickAccessItem.thumbnailPixels) ?? Self.blankThumbnail
            try Task.checkCancellation()
            guard sourceIsCurrent(source), validTail(), RegularFileStamp(tail) == stamp else { throw CocoaError(.fileReadUnknown) }
            let result = KeptFile(url: joined, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight,
                                  duration: movie.duration, byteCount: movie.byteCount)
            _ = try await deliver(
                result, startedAt: .now, appName: source.entry.appName, pixelsPerPoint: source.entry.pixelsPerPoint,
                displayID: displayID, countsAsRecording: true, delivery: .local, preparedThumbnail: thumbnail, clipboard: clipboard
            )
            return start
        } catch {
            Log.recording.error("Could not join the recording: \(Log.kind(of: error), privacy: .public)")
            notice.show(String(localized: "Couldn’t combine the videos. The new recording will be kept separately."),
                        near: NSEvent.mouseLocation, duration: .seconds(5))
            return nil
        }
    }
}
