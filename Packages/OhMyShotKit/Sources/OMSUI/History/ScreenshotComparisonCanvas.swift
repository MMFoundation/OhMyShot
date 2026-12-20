import AppKit
import OMSCore
import OMSDesign

/// Both images are painted into this view. No scroll-view or texture is ever as large as a zoomed page.
final class ScreenshotComparisonCanvas: NSView {
    struct Detail {
        let request: ComparisonDetailRequest
        let image: CGImage
    }

    var onViewportChange: (() -> Void)?
    private(set) var viewport = ComparisonViewport()
    private(set) var pictures: [ComparisonPicture] = []
    var details: [Int: Detail] = [:] { didSet { needsDisplay = true } }
    var displayedIndex = 0 { didSet { needsDisplay = true } }
    private var dragPoint: CGPoint?
    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var wantsDefaultClipping: Bool { true }

    func show(_ pictures: [ComparisonPicture]) {
        guard pictures.count == 2 else { return }
        self.pictures = pictures
        viewport.setPictures(pictures[0].size, pictures[1].size)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityHelp(String(localized: "Hold Space to show the other screenshot. Drag or use the arrow keys to pan. Press Escape to close.", bundle: .module))
        resize()
    }

    func releasePictures() {
        pictures = []
        details = [:]
        onViewportChange = nil
        dragPoint = nil
        setAccessibilityLabel(nil)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }

    private func resize() {
        guard !pictures.isEmpty else { return }
        viewport.resize(to: bounds.size, backing: window?.backingScaleFactor ?? 1)
        viewportChanged()
    }

    func fit() {
        viewport.fit()
        viewportChanged()
    }

    func zoom(to value: CGFloat, at anchor: CGPoint? = nil) {
        viewport.setZoom(value, at: anchor ?? center)
        viewportChanged()
    }

    func pan(dx: CGFloat, dy: CGFloat) {
        let old = viewport.offset
        viewport.pan(dx: dx, dy: dy)
        if old != viewport.offset { viewportChanged() }
    }

    private func viewportChanged() {
        needsDisplay = true
        onViewportChange?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let old = dragPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        pan(dx: old.x - point.x, dy: old.y - point.y)
        dragPoint = point
    }

    override func mouseUp(with event: NSEvent) { dragPoint = nil }

    override func scrollWheel(with event: NSEvent) {
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
        pan(dx: -event.scrollingDeltaX * step, dy: -event.scrollingDeltaY * step)
    }

    override func magnify(with event: NSEvent) {
        zoom(to: viewport.zoom * (1 + event.magnification), at: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        if viewport.isFitted { zoom(to: 1, at: convert(event.locationInWindow, from: nil)) } else { fit() }
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 120 : 24
        switch event.keyCode {
        case 123: pan(dx: -step, dy: 0)
        case 124: pan(dx: step, dy: 0)
        case 125: pan(dx: 0, dy: step)
        case 126: pan(dx: 0, dy: -step)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        guard pictures.indices.contains(displayedIndex) else { return }
        let picture = pictures[displayedIndex]
        let frame = viewport.frame(for: picture.size)
        guard !frame.intersection(bounds).isEmpty else { return }
        var target = frame, image = picture.image
        if let detail = details[displayedIndex] {
            let crop = detail.request.rect
            let patch = CGRect(x: frame.minX + crop.minX * viewport.factor, y: frame.minY + crop.minY * viewport.factor,
                               width: crop.width * viewport.factor, height: crop.height * viewport.factor)
            if patch.contains(frame.intersection(bounds)) {
                image = detail.image
                target = patch
            }
        }
        context.interpolationQuality = viewport.zoom >= 1 ? .none : .high
        context.translateBy(x: target.minX, y: target.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: target.size))
    }
}
