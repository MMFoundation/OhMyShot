import AppKit
import OMSCore
import OMSUI

extension CompositionRoot {
    /// Hold the selected revisions through OCR and any decision to retry or copy part of the result.
    func copyCombinedText(_ entries: [HistoryItem], window: NSWindow?) {
        let leases = entries.map { retention.acquireDeliveryLease($0.id) }
        let joinLines = !settings.textRecognitionKeepsLineBreaks
        textCopier.copyCombinedText(
            entries, in: history, window: window,
            canRead: { [weak self] in self?.annotations.hasUnkeptChanges(for: $0.id) == false },
            read: { [textCapture] url in
                try await textCapture.text(ofPictureAt: url, joinLines: joinLines, reportingFailures: true)
            },
            completion: { [weak self] notice in
                leases.forEach { $0() }
                if let notice { self?.failureNotice.show(notice, near: NSEvent.mouseLocation) }
            }
        )
    }
}
