import AppKit
import OMSCore
import OMSUI
import OSLog

extension CompositionRoot {
    /// History supplies the screenshots in grid order. Hold their visible files until the window
    /// closes, since a zoom into a long capture may read more rows after the initial preview.
    func compareScreenshots(_ entries: [HistoryItem]) {
        guard entries.count == 2 else { return }
        do {
            let batch = try HistoryImageBatch(entries, store: history)
            let leases = entries.map { retention.acquireDeliveryLease($0.id) }
            let comparison = ScreenshotComparisonWindowController(batch: batch, release: {
                leases.forEach { $0() }
            }, onFailure: { [weak self] message in
                self?.failureNotice.show(message, near: NSEvent.mouseLocation)
            })
            comparison.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak comparison] in
                if self?.comparisonWindow === comparison { self?.comparisonWindow = nil }
            }
            comparisonWindow?.close()
            comparisonWindow = comparison
            comparison.show()
        } catch {
            Log.history.error("Could not compare screenshots: \(Log.kind(of: error), privacy: .public)")
            failureNotice.show(error.localizedDescription, near: NSEvent.mouseLocation)
        }
    }
}
