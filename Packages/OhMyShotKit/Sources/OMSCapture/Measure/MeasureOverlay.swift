import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// The ruler on one display, over its frozen frame: lines from the pointer out to the nearest change of
/// color each way, each with its length, and a box dragged out, snapped to what it holds, with its size.
/// The measurements pinned on the display show under them, as the live screen shows them.
///
/// Layers only, in the overlay view's coordinates (y up), with implicit animations off, so nothing trails
/// the pointer.
final class MeasureOverlay {
    let layer = CALayer()
    /// The measurements pinned on this display, drawn as they are over the live screen; the overlay puts it under
    /// `layer`.
    var pinnedLayer: CALayer { pinned.layer }

    var unit: MeasureUnit = .points {
        didSet { if unit != oldValue { redraw() } }
    }

    var tolerance: MeasureTolerance = .medium {
        didSet {
            guard tolerance != oldValue else { return }
            cancelAreaSnap()
            if boxStart == nil { snapBox() }
            redraw()
        }
    }

    /// Pointer measurements remain available when boxes are placed freely.
    var snapsToContent = true {
        didSet {
            guard snapsToContent != oldValue, !snapsToContent else { return }
            cancelAreaSnap()
            if let originalBox {
                box = originalBox
                boxPixels = pixelSize(originalBox)
                self.originalBox = nil
            }
            redraw()
        }
    }

    /// The overlay's shortcut panel lists the keys, so the reading at the foot of the display says the tolerance alone.
    var keysListed = false {
        didSet { if keysListed != oldValue { withoutAnimation { drawTolerance() } } }
    }

    /// Runs after every redraw, the lines' coming in included, for the overlay's crosshair.
    var onRedraw: (() -> Void)?

    var isFindingEdges: Bool {
        originalBox != nil && (areaSnap != nil || (grid == nil && gridBuild != nil))
    }

    /// A ruler can display provisional dimensions while the user is still framing or edges
    /// are being measured. Copy, pin and capture all require the same committed measurement.
    var isReadyForOutput: Bool {
        frame != nil && !isDrawingBox && !isFindingEdges && measured != nil && (box == nil || hasBoxArea)
    }

    var pendingHint: String? {
        if isFindingEdges {
            return String(localized: "Finding edges… Press Option-Return to keep the box as drawn.", bundle: .module)
        }
        if isDrawingBox, !hasBoxArea {
            return String(localized: "Move the other corner until the area has both width and height.", bundle: .module)
        }
        if isKeyboardFraming { return String(localized: "Press Return to confirm the box.", bundle: .module) }
        if isDrawingBox { return String(localized: "Release to finish measuring.", bundle: .module) }
        return nil
    }

    /// Whether the lines from the pointer are up; they cross at the pointer, in place of the crosshair.
    var showsLines: Bool { drawing.showsLines }

    /// What the reading at the foot of the display says while it shows, for tests.
    var debugToleranceReading: String? { toleranceReading.layer.isHidden ? nil : toleranceReading.text }

    private let display: DisplayInfo
    private var frame: CapturedFrame?
    private var grid: PixelGrid?
    private var gridBuild: Task<Void, Never>?
    private var areaSnap: Task<Void, Never>?
    private var areaSnapWorker: Task<CGRect?, Never>?
    private var snapGeneration = 0
    private var pointer: CGPoint?
    /// Where the drag began, while it goes on.
    private var boxStart: CGPoint?
    private var keyboardCorner: CGPoint?
    var isDrawingBox: Bool { boxStart != nil }
    var isKeyboardFraming: Bool { keyboardCorner != nil }
    var hasBoxArea: Bool { box.map { !$0.isEmpty } ?? false }
    /// The box in points: as dragged, or snapped to its content once the drag ends.
    private var box: CGRect?
    /// Keep the original selection so a lower tolerance can recover edges trimmed at a higher one.
    private var originalBox: CGRect?
    /// The box's size in pixels, as read.
    private var boxPixels: (width: Int, height: Int)?
    /// The two lines through the pointer's pixel, in pixels from the top left: what is copied and captured.
    private var crossing: (x: Int, y: Int, across: ClosedRange<Int>, down: ClosedRange<Int>)?
    /// What the ruler shows, its readings as measured: what is pinned of it.
    private var measured: RulerMarks?
    /// While set, a reading says something else a moment, as a pin's reading does.
    private var flashed: Flash?
    private var flashEnd: Task<Void, Never>?

    /// What a reading says for a moment: "Copied" in the box's reading, or else the line across's; what was pinned in the
    /// reading of what was pinned.
    private struct Flash {
        var text: String
        /// In the line down's reading rather than the line across's.
        var onDown = false
        /// The measurement it tells of, while that one shows; nil for one said whatever shows.
        var about: RulerMarks?
    }

    private let drawing: RulerDrawing
    private let toleranceReading = ReadingCapsule()
    private let pinned: PinnedRulerLayer

    init(display: DisplayInfo) {
        self.display = display
        layer.frame = CGRect(origin: .zero, size: display.frame.size)
        drawing = RulerDrawing(on: layer, size: display.frame.size, backingScale: display.backingScale)
        pinned = PinnedRulerLayer(size: display.frame.size, backingScale: display.backingScale)
        toleranceReading.setScale(display.backingScale)
        layer.addSublayer(toleranceReading.layer)
        hideAll()
    }

    /// The display's frozen frame. Its pixels are copied out for measuring once the pointer comes to this
    /// display (a 6K display's take 80 MB), off the main thread; the lines show once they are in.
    func show(_ frame: CapturedFrame) {
        cancelAreaSnap()
        self.frame = frame
        grid = nil
        gridBuild?.cancel()
        gridBuild = nil
        if pointer != nil { buildGrid() }
    }

    private func buildGrid() {
        guard grid == nil, gridBuild == nil, let frame else { return }
        let image = frame.image
        let pixelsPerPoint = frame.pixelsPerPoint
        let worker = Task.detached(priority: .userInitiated) { PixelGrid(image, pixelsPerPoint: pixelsPerPoint) }
        gridBuild = Task { [weak self] in
            let grid = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.frame?.image === image else { return }
            self.gridBuild = nil
            self.grid = grid
            if self.boxStart == nil, self.areaSnap == nil { self.snapBox() }
            self.redraw()
        }
    }

    /// Lets the frame and its pixels go, and forgets what was measured and what is pinned.
    func clear() {
        cancelAreaSnap()
        flashEnd?.cancel()
        flashEnd = nil
        flashed = nil
        gridBuild?.cancel()
        gridBuild = nil
        frame = nil
        grid = nil
        pointer = nil
        boxStart = nil
        keyboardCorner = nil
        box = nil
        originalBox = nil
        boxPixels = nil
        crossing = nil
        measured = nil
        withoutAnimation { hideAll() }
        pinned.show([])
    }

    func applyAppearance(dark: Bool, contrast: Bool, accent: CGColor) {
        withoutAnimation {
            drawing.applyAppearance(dark: dark, contrast: contrast, accent: accent)
            toleranceReading.applyAppearance(dark: dark, contrast: contrast)
        }
        pinned.applyAppearance(dark: dark, contrast: contrast, accent: accent)
    }

    /// Draws `marks`, the measurements pinned on this display, under the ruler's own.
    func showPinned(_ marks: [RulerMarks]) {
        pinned.show(marks)
    }

    /// What the pinned layer shows, for tests.
    var pinnedMarks: [RulerMarks] { pinned.marks }

    // MARK: Input

    /// The pointer, in the overlay's coordinates; nil when it is on another display, which lets this
    /// display's pixels go until the pointer comes back (copying them again takes tens of milliseconds).
    func movePointer(to point: CGPoint?) {
        pointer = point
        if point != nil {
            buildGrid()
        } else if originalBox == nil, boxStart == nil {
            gridBuild?.cancel()
            gridBuild = nil
            grid = nil
        }
        guard boxStart == nil else { return }
        redraw()
    }

    /// The reading says "Copied" for a moment: the box's, or else the line across's.
    func flashCopied() {
        flash(Flash(text: copiedText))
    }

    /// The reading of what was just pinned says so for a moment, while it shows: "Pinned 120 pt", as wide as the reading
    /// pinned under it or wider, so that one never shows around it. Returns what it says, for VoiceOver to say too.
    @discardableResult
    func flashPinned(_ part: RulerPart) -> String? {
        guard let measured, let reading = measured.reading(of: part) else { return nil }
        let text = String(localized: "Pinned \(reading)", bundle: .module)
        flash(Flash(text: text, onDown: part == .down, about: measured))
        return text
    }

    /// `part` of what the ruler shows, to pin as it is drawn; nil with nothing measured or a box still being dragged out, and
    /// for a line of a box.
    func pinnable(_ part: RulerPart) -> RulerMarks? {
        guard isReadyForOutput else { return nil }
        return measured?.only(part)
    }

    private func flash(_ flash: Flash) {
        flashEnd?.cancel()
        flashed = flash
        flashEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            self.flashed = nil
            self.flashEnd = nil
            self.redraw()
        }
        redraw()
    }

    func beginBox(at point: CGPoint, usingKeyboard: Bool = false) {
        cancelAreaSnap()
        keyboardCorner = usingKeyboard ? CGPoint(
            x: (point.x * scale).rounded() / scale,
            y: size.height - ((size.height - point.y) * scale).rounded() / scale
        ) : nil
        boxStart = keyboardCorner ?? point
        box = nil
        originalBox = nil
        boxPixels = nil
        redraw()
    }

    func nudgeKeyboardBox(by pixels: CGVector) -> CGPoint? {
        guard let corner = keyboardCorner else { return nil }
        let next = CGPoint(
            x: min(max(corner.x + pixels.dx / scale, 0), size.width),
            y: min(max(corner.y - pixels.dy / scale, 0), size.height)
        )
        keyboardCorner = next
        dragBox(to: next)
        return CGPoint(x: min(next.x, size.width - 0.5 / scale), y: min(next.y, size.height - 0.5 / scale))
    }

    func dragBox(to point: CGPoint) {
        guard let start = boxStart else { return }
        pointer = point
        box = pixelAligned(CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)))
        boxPixels = box.map(pixelSize)
        redraw()
    }

    /// Cancels an active box drag without closing the ruler, returning to live pointer lines.
    func cancelBox() {
        cancelAreaSnap()
        boxStart = nil
        keyboardCorner = nil
        box = nil
        originalBox = nil
        boxPixels = nil
        redraw()
    }

    /// Ends the drag: supported content edges shrink the box, or it stays as drawn.
    /// A press without a drag clears the measurement.
    func endBox(snapping: Bool = true) {
        defer {
            boxStart = nil
            keyboardCorner = nil
            redraw()
        }
        let minimum = isKeyboardFraming ? 1 : 2
        guard boxStart != nil, let drawn = box, let boxPixels, min(boxPixels.width, boxPixels.height) >= minimum else {
            box = nil
            originalBox = nil
            boxPixels = nil
            return
        }
        originalBox = snapping && snapsToContent ? drawn : nil
        snapBox()
        if box != drawn {
            // A tap on the trackpad as the box takes its content's edges.
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    /// Also works when the calculation finishes just before Option-Return reaches us.
    func keepBoxAsDrawn() -> Bool {
        guard !isDrawingBox, let originalBox else { return false }
        cancelAreaSnap()
        box = originalBox
        boxPixels = pixelSize(originalBox)
        self.originalBox = nil
        redraw()
        return true
    }

    private func snapBox() {
        cancelAreaSnap()
        guard let originalBox else { return }
        guard let grid else {
            box = originalBox
            boxPixels = pixelSize(originalBox)
            return
        }
        let pixels = pixelRect(originalBox)
        if pixels.width * pixels.height > 250_000, let image = frame?.image {
            let tolerance = tolerance
            let generation = snapGeneration
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as CGRect? }
                let bounds = grid.contentBounds(in: pixels, tolerance: tolerance)
                return Task.isCancelled ? nil : bounds
            }
            areaSnapWorker = worker
            areaSnap = Task { [weak self] in
                let snapped = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self, generation == self.snapGeneration,
                      self.frame?.image === image, self.originalBox == originalBox,
                      self.tolerance == tolerance, self.boxStart == nil else { return }
                self.areaSnap = nil
                self.areaSnapWorker = nil
                self.applyBounds(snapped, original: originalBox)
                self.redraw()
            }
            return
        }
        applyBounds(grid.contentBounds(in: pixels, tolerance: tolerance), original: originalBox)
    }

    private func applyBounds(_ snapped: CGRect?, original: CGRect) {
        if let snapped {
            box = pointRect(snapped)
            boxPixels = (Int(snapped.width), Int(snapped.height))
        } else {
            box = original
            boxPixels = pixelSize(original)
        }
    }

    private func cancelAreaSnap() {
        snapGeneration &+= 1
        areaSnap?.cancel()
        areaSnap = nil
        areaSnapWorker?.cancel()
        areaSnapWorker = nil
    }

    /// What is on screen, as copied: the box's size, or else the two lines' lengths.
    var measurement: String? {
        if let boxPixels {
            return unit.reading(width: boxPixels.width, height: boxPixels.height, pixelsPerPoint: scale)
        }
        guard let crossing else { return nil }
        return unit.reading(width: crossing.across.count, height: crossing.down.count, pixelsPerPoint: scale)
    }

    /// What is on screen, to draw on a capture of the frame it was measured on: the box, or else the two lines; nil
    /// with nothing measured.
    var imprint: (frame: CapturedFrame, measurement: RulerMeasurement)? {
        guard isReadyForOutput, let frame else { return nil }
        if let box, boxPixels != nil {
            return (frame, RulerMeasurement(shape: .box(pixelRect(box)), unit: unit, pixelsPerPoint: scale))
        }
        guard let crossing else { return nil }
        let shape = RulerMeasurement.Shape.lines(x: crossing.x, y: crossing.y, across: crossing.across, down: crossing.down)
        return (frame, RulerMeasurement(shape: shape, unit: unit, pixelsPerPoint: scale))
    }

    /// What VoiceOver reads for the measurement on screen.
    var accessibilityValue: String? {
        guard let measurement else { return nil }
        if isFindingEdges {
            return String(localized: "\(measurement). Finding edges…", bundle: .module)
        }
        return String(localized: "\(measurement). Tolerance: \(tolerance.title).", bundle: .module)
    }

    // MARK: Drawing

    private var scale: CGFloat {
        frame?.pixelsPerPoint ?? display.pixelsPerPoint
    }

    private var size: CGSize {
        display.frame.size
    }

    private func redraw() {
        measured = measure()
        withoutAnimation {
            drawing.draw(shown(measured), boxOpacity: boxStart == nil ? 1 : 0.6)
            drawTolerance()
        }
        onRedraw?()
    }

    private var copiedText: String { String(localized: "Copied", bundle: .module) }

    /// What the ruler measures: the box with its size, or else the lines from the pointer with their lengths, while no
    /// box is drawn or shown (a box keeps the screen to itself until a click outside clears it, rather than lines running
    /// out from its corner).
    private func measure() -> RulerMarks? {
        crossing = nil
        if let box, let boxPixels {
            return .box(box, reading: unit.reading(width: boxPixels.width, height: boxPixels.height, pixelsPerPoint: scale))
        }
        guard boxStart == nil, box == nil, let pointer, let grid, CGRect(origin: .zero, size: size).contains(pointer) else { return nil }
        let pixelX = min(max(Int((pointer.x * scale).rounded(.down)), 0), grid.width - 1)
        let pixelY = min(max(Int(((size.height - pointer.y) * scale).rounded(.down)), 0), grid.height - 1)
        let across = grid.span(throughX: pixelX, y: pixelY, horizontal: true, tolerance: tolerance)
        let down = grid.span(throughX: pixelX, y: pixelY, horizontal: false, tolerance: tolerance)
        crossing = (pixelX, pixelY, across, down)

        // Lines through the middle of the pointer's pixel, on whole device pixels so they stay sharp.
        let row = deviceAligned(size.height - (CGFloat(pixelY) + 0.5) / scale)
        let column = deviceAligned((CGFloat(pixelX) + 0.5) / scale)
        let left = CGFloat(across.lowerBound) / scale, right = CGFloat(across.upperBound + 1) / scale
        let top = size.height - CGFloat(down.lowerBound) / scale, bottom = size.height - CGFloat(down.upperBound + 1) / scale
        return .lines(
            across: RulerLine(at: row, from: left, to: right, reading: unit.reading(across.count, pixelsPerPoint: scale)),
            down: RulerLine(at: column, from: bottom, to: top, reading: unit.reading(down.count, pixelsPerPoint: scale))
        )
    }

    /// `marks` as the ruler shows them: a reading flashed in place of its own, and a box still finding its edges saying so.
    private func shown(_ marks: RulerMarks?) -> RulerMarks? {
        if let flashed, flashed.about == nil || flashed.about == marks { return marks?.saying(flashed.text, onDown: flashed.onDown) }
        guard isFindingEdges, case .box(let box, let reading) = marks else { return marks }
        return .box(box, reading: String(localized: "\(reading) · Finding edges…", bundle: .module))
    }

    private func hideAll() {
        drawing.hide()
        toleranceReading.layer.isHidden = true
    }

    private func drawTolerance() {
        guard frame != nil, pointer != nil || box != nil else {
            toleranceReading.layer.isHidden = true
            return
        }
        toleranceReading.maximumTextWidth = max(1, size.width - 32)
        toleranceReading.text = pendingHint ?? (keysListed
            ? String(localized: "Tolerance: \(tolerance.title)", bundle: .module)
            : String(localized: "Tab Unit · ⌘C Copy · T Tolerance: \(tolerance.title)", bundle: .module))
        let readingSize = toleranceReading.layer.bounds.size
        toleranceReading.layer.frame.origin = drawing.clamped(CGPoint(x: (size.width - readingSize.width) / 2, y: 18), size: readingSize)
        toleranceReading.layer.isHidden = false
    }

    // MARK: Geometry

    /// A rectangle in points, from the top left in pixels.
    private func pointRect(_ pixels: CGRect) -> CGRect {
        CGRect(x: pixels.minX / scale, y: size.height - pixels.maxY / scale, width: pixels.width / scale, height: pixels.height / scale)
    }

    /// A rectangle in pixels from the top left, from points: the pixels it touches. An edge that lies on a pixel's
    /// edge but for conversion noise, as a box from pixels does at a fractional scale, is taken to that edge first, so
    /// the noise never widens it by a pixel.
    private func pixelRect(_ points: CGRect) -> CGRect {
        func settled(_ value: CGFloat) -> CGFloat {
            abs(value - value.rounded()) < 0.001 ? value.rounded() : value
        }
        let left = settled(points.minX * scale), right = settled(points.maxX * scale)
        let top = settled((size.height - points.maxY) * scale), bottom = settled((size.height - points.minY) * scale)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).integral
    }

    private func pixelAligned(_ points: CGRect) -> CGRect {
        pointRect(pixelRect(points))
    }

    private func pixelSize(_ points: CGRect) -> (width: Int, height: Int) {
        let pixels = pixelRect(points)
        return (Int(pixels.width), Int(pixels.height))
    }

    private func deviceAligned(_ value: CGFloat) -> CGFloat {
        (value * display.backingScale).rounded() / display.backingScale
    }
}
