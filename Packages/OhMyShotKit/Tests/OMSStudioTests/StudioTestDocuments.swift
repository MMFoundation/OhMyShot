import AVFoundation
import Foundation
@_spi(StudioUI) @testable import OMSStudio

extension StudioDocument {
    func installUndoManager() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undoManagerProvider = { undo }
        return undo
    }
}

extension UndoManager {
    @MainActor func step<T>(_ change: () throws -> T) rethrows -> T {
        beginUndoGrouping()
        defer { endUndoGrouping() }
        return try change()
    }
}

func studioPreview(renderer: StudioRenderer, duration: Double) -> StudioComposition {
    let videoComposition: AVVideoComposition
    if #available(macOS 26, *) {
        let configuration = AVVideoComposition.Configuration(
            customVideoCompositorClass: StudioCompositor.self, frameDuration: CMTime(value: 1, timescale: 60),
            instructions: [], renderSize: renderer.layout.canvas
        )
        videoComposition = AVVideoComposition(configuration: configuration)
    } else {
        let mutable = AVMutableVideoComposition()
        mutable.customVideoCompositorClass = StudioCompositor.self
        mutable.frameDuration = CMTime(value: 1, timescale: 60)
        mutable.instructions = []
        mutable.renderSize = renderer.layout.canvas
        videoComposition = mutable
    }
    return StudioComposition(
        asset: AVMutableComposition(), videoComposition: videoComposition,
        renderer: renderer, duration: duration, colors: .init(of: nil)
    )
}
