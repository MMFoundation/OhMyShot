import AppKit
import OMSCore
import OSLog

@MainActor
final class OverlayTextSnapSession {
    struct TextFrameGeometry {
        let displayID: CGDirectDisplayID
        let frame: CGRect
        let pixelsPerPoint: CGFloat
    }

    private var sessionID: Int?
    private var snappingToText = false
    private var textBlocksByDisplay: [CGDirectDisplayID: [CGRect]] = [:]
    private var detections: [Task<[CGRect], Never>] = []
    private(set) var snap: TextSnap?

    var isEnabled: Bool { sessionID != nil && snappingToText }

    func begin(session: Int, snappingToText: Bool) {
        cancel()
        guard snappingToText else { return }
        sessionID = session
        self.snappingToText = true
    }

    func findTextBlocks(
        in frame: CapturedFrame, on displayID: CGDirectDisplayID, session: Int, finder: TextBlockFinder?
    ) {
        guard isEnabled, sessionID == session, let find = finder?.find else { return }
        let image = frame.image
        let geometry = TextFrameGeometry(
            displayID: displayID, frame: frame.frame, pixelsPerPoint: frame.pixelsPerPoint
        )
        let probe = LatencyProbe("overlay.textblocks")
        let detection = Task.detached(priority: .utility) { await find(image) }
        detections.append(detection)
        Task { @MainActor [weak self] in
            let found = await detection.value
            guard !detection.isCancelled else { return }
            probe.end()
            guard let self, self.recordDetectedBlocks(found, in: geometry, session: session) else { return }
            Log.capture.notice("Text blocks: \(found.count, privacy: .public) found on display \(geometry.displayID, privacy: .public)")
        }
    }

    @discardableResult
    func recordDetectedBlocks(
        _ found: [CGRect], in geometry: TextFrameGeometry, session: Int
    ) -> Bool {
        guard isEnabled, sessionID == session else { return false }
        textBlocksByDisplay[geometry.displayID] = found.map {
            TextSnap.block(fromPixels: $0, in: geometry.frame, pixelsPerPoint: geometry.pixelsPerPoint)
        }
        snap = TextSnap(blocks: textBlocksByDisplay.values.flatMap(\.self))
        return true
    }

    func cancel() {
        detections.forEach { $0.cancel() }
        detections = []
        textBlocksByDisplay = [:]
        snap = nil
        snappingToText = false
        sessionID = nil
    }
}
