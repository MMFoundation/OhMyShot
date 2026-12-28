import AppKit
import AVFoundation
import CoreMedia
import OMSLive
import SwiftUI

/// AVFoundation presents the shared image directly. Keep at most the latest
/// pending frame if the display falls behind, including the last frame of a still.
struct LiveVideoSurface: NSViewRepresentable {
    let frame: LiveFrame

    final class Surface: NSView {
        let video = AVSampleBufferDisplayLayer()
        private var descriptionForBuffer: CMVideoFormatDescription?
        private var lastRevision: UInt64?
        private var pending: LiveFrame?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = video
            video.videoGravity = .resizeAspect
        }

        required init?(coder: NSCoder) { fatalError() }

        func present(_ frame: LiveFrame) {
            let renderer = video.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                lastRevision = nil
            }
            if pending != nil {
                pending = frame
                return
            }
            guard lastRevision != frame.revision else { return }
            guard renderer.isReadyForMoreMediaData else {
                pending = frame
                renderer.requestMediaDataWhenReady(on: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.sendPendingFrame() }
                }
                return
            }

            if descriptionForBuffer.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: frame.buffer) }) != true {
                var description: CMVideoFormatDescription?
                guard CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: nil, imageBuffer: frame.buffer, formatDescriptionOut: &description
                ) == noErr else { return }
                descriptionForBuffer = description
            }
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            guard let descriptionForBuffer, CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil, imageBuffer: frame.buffer, formatDescription: descriptionForBuffer,
                sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
                attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
            }
            renderer.enqueue(sample)
            lastRevision = frame.revision
        }

        private func sendPendingFrame() {
            guard let frame = pending else { return }
            video.sampleBufferRenderer.stopRequestingMediaData()
            pending = nil
            present(frame)
        }

        func reset() {
            let renderer = video.sampleBufferRenderer
            if pending != nil { renderer.stopRequestingMediaData() }
            pending = nil
            lastRevision = nil
            descriptionForBuffer = nil
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) { view.present(frame) }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.reset() }
}
