import CoreGraphics
import OMSCore

/// The windows an area marked up in place was chosen as: a window clicked, or highlighted and taken with Return, or the
/// windows chosen together with Shift. While the area stays as they framed it, Mark Up keeps their own picture, as a
/// capture of them takes it (their corners clear, with their shadows while Settings keep them), with the marks where
/// they were drawn, rather than the area cut from the frozen screen with whatever lay behind their corners.
public struct AnnotatedWindows {
    /// The windows, the first chosen first: what is kept is named after it, as a capture of them is.
    public let targets: [WindowTarget]
    /// The displays as they were when the windows were chosen, which the pictures' places are read in.
    let layout: DisplayLayout
    /// Their pictures in drawing order, taken from the moment Mark Up begins; nil when they could not be.
    let snapshots: Task<[WindowSnapshot]?, Never>

    /// Their picture as a capture of them keeps it, once it is taken; nil when it could not be (a window closed, or the
    /// pictures would not fit together in memory), and the area is kept as it was frozen instead.
    public func picture() async -> Picture? {
        guard let snapshots = await snapshots.value, !snapshots.isEmpty, WindowSnapshot.fitsCompositeCanvas(snapshots, in: layout),
              let composite = WindowSnapshot.composite(snapshots, in: layout) else { return nil }
        return Picture(
            frame: composite, pictureFrame: WindowSnapshot.outputPictureFrame(snapshots, in: layout),
            pixelsPerPoint: WindowSnapshot.outputScale(snapshots)
        )
    }

    /// The windows' own picture, put together in drawing order as a capture of them puts it.
    nonisolated public struct Picture: Sendable {
        /// The picture, with `frame.frame` the windows' own frame in global points as a capture of them gives it: their
        /// shadows reach past it.
        public let frame: CapturedFrame
        /// Where the picture lies on screen, in global points: the windows with their shadows.
        public let pictureFrame: CGRect
        /// Its pixels per point: the sharpest window's, which need not be those of the screen the marks were drawn on.
        public let pixelsPerPoint: CGFloat

        /// Where `area` (global points, y up) lies in the picture: its pixels from the picture's top-left corner, y
        /// down, on whole pixels. The marks drawn over the area go there.
        public func pixels(of area: CGRect) -> CGRect {
            let minX = ((area.minX - pictureFrame.minX) * pixelsPerPoint).rounded()
            let minY = ((pictureFrame.maxY - area.maxY) * pixelsPerPoint).rounded()
            let maxX = ((area.maxX - pictureFrame.minX) * pixelsPerPoint).rounded()
            let maxY = ((pictureFrame.maxY - area.minY) * pixelsPerPoint).rounded()
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }
}
