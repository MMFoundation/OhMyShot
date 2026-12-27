import CoreGraphics

/// Only values which affect motion in recording time. Appearance, cuts, audio, and preview resolution do not.
nonisolated struct StudioMotionKey: Equatable, Sendable {
    struct Zoom: Equatable, Sendable {
        let start: Double
        let end: Double
        let scale: Double
        let target: StudioProject.Zoom.Spot?
        let easing: StudioProject.Zoom.Easing
    }

    let smoothing: Double
    let hidesWhenIdle: Bool
    let hidesWhileTyping: Bool
    let followMouse: Bool
    let followZoomScale: Double
    let crop: CGRect?
    let zooms: [Zoom]

    init(_ project: StudioProject) {
        smoothing = min(max(project.cursor.smoothing, 0), 1)
        hidesWhenIdle = project.cursor.hidesWhenIdle
        hidesWhileTyping = project.cursor.hidesWhileTyping
        followMouse = project.followMouse
        followZoomScale = project.followMouse ? StudioProject.clampedZoomScale(project.followZoomScale) : 1
        crop = StudioProject.normalizedCrop(project.crop)
        // Match the track's stable start order. Among simultaneous aimed zooms the last one wins.
        zooms = project.zooms.map {
            Zoom(start: $0.start, end: $0.end, scale: $0.scale, target: $0.target, easing: $0.easing)
        }.sorted { $0.start < $1.start }
    }
}
