import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// Draw on Screen: marks drawn over the live screen, not a frozen picture of it, for showing something while sharing
/// the screen, presenting, or recording. A fading laser pointer, the pen, arrows, boxes, ovals, and counters; Undo,
/// Redo, and Clear; and Click Through, which hands the pointer and keyboard to the apps underneath while the marks stay.
///
/// Each display has a clear canvas panel of its own, floating over apps but under the recording bar, and a small
/// toolbar stands at the top of the display the pointer was on. Displays added, taken away, or rearranged while drawing
/// get, lose, or move their canvases. Nothing runs while nothing is drawn: the laser's frames are drawn only while a
/// trail is fading, and only where it is. The canvases are taken into captures and recordings as pins are
/// (`canvasWindowIDs`); the toolbar never is.
@MainActor
public final class ScreenSketchController {
    public enum Tool: String, CaseIterable, Sendable {
        case laser, pen, arrow, rectangle, ellipse, counter, highlighter, text, eraser

        /// The editor's tool that draws the same mark, whose symbol and name the toolbar shows; laser and eraser draw none.
        var mark: AnnotationTool? {
            switch self {
            case .laser, .eraser: nil
            case .pen: .pen
            case .arrow: .arrow
            case .rectangle: .rectangle
            case .ellipse: .ellipse
            case .counter: .counter
            case .highlighter: .highlighter
            case .text: .text
            }
        }

        var symbol: String {
            switch self {
            case .eraser: "eraser"
            default: mark?.symbol ?? "cursorarrow.rays"
            }
        }

        var name: String {
            switch self {
            case .eraser: String(localized: "Eraser", bundle: .module)
            default: mark?.name ?? String(localized: "Laser Pointer", bundle: .module)
            }
        }
    }

    public enum LineWidth: String, CaseIterable, Sendable {
        case thin
        case medium
        case thick

        public var value: CGFloat {
            switch self {
            case .thin: 2.5
            case .medium: 4.5
            case .thick: 8.0
            }
        }

        var fontSize: CGFloat {
            switch self {
            case .thin: 16
            case .medium: 22
            case .thick: 30
            }
        }

        var dotDiameter: CGFloat {
            switch self {
            case .thin: 6
            case .medium: 10
            case .thick: 14
            }
        }

        var name: String {
            switch self {
            case .thin: String(localized: "Thin", bundle: .module)
            case .medium: String(localized: "Medium", bundle: .module)
            case .thick: String(localized: "Thick", bundle: .module)
            }
        }
    }

    /// Whether the canvases are up.
    public private(set) var isActive = false
    public var toolbarCapsuleFrame: ScreenCanvasToolbarFrame? {
        toolbar.map { ScreenCanvasToolbarFrame(from: $0) }
    }
    /// Called when the canvases come up or go, for the menu's title.
    public var onChange: (() -> Void)?
    /// Called when the user selects or resumes this canvas, so the composition root can route input.
    public var onToolSelected: (() -> Void)?
    /// Called once the canvases are on screen, and again when a display added later gets one: a recording under way
    /// takes them in.
    public var onCanvasesShown: (() -> Void)?
    /// Optional callback invoked when the user clicks the Capture chip on the toolbar to screenshot live drawings.
    public var onCapture: (() -> Void)? {
        didSet { toolbar?.refreshAndResize() }
    }

    public func avoidToolbarOverlap(with otherCapsuleFrame: ScreenCanvasToolbarFrame) {
        toolbar?.avoidOverlap(with: otherCapsuleFrame)
    }

    public private(set) var tool: Tool = .laser
    public private(set) var color: RGBA = .red
    public private(set) var lineWidth: LineWidth = .medium
    /// Whether the pointer and keyboard go to the apps underneath, the marks staying on screen.
    public private(set) var clicksThrough = false
    private var canvasInputEnabled = true
    private var coexistingWithGuides = false
    public static let colors: [RGBA] = [.red, .yellow, .green, .blue, .white, .black]
    /// Current stroke width in points.
    var strokeWidth: CGFloat { lineWidth.value }

    /// Every display's marks, by display, at one moment.
    private typealias Snapshot = [CGDirectDisplayID: [Annotation]]

    private var boards: [SketchBoard] = []
    private var toolbar: SketchToolbar?
    /// The marks before each change, newest last, for Undo; and the marks each Undo took back, for Redo.
    private var history: [Snapshot] = []
    private var future: [Snapshot] = []
    private var screensObserver: (any NSObjectProtocol)?
    private let defaults: UserDefaults
    private static let toolKey = "sketch.tool"
    private static let colorKey = "sketch.color"
    private static let lineWidthKey = "sketch.lineWidth"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tool = defaults.string(forKey: Self.toolKey).flatMap(Tool.init(rawValue:)) ?? .laser
        let colorIndex = defaults.integer(forKey: Self.colorKey)
        color = Self.colors.indices.contains(colorIndex) ? Self.colors[colorIndex] : .red
        lineWidth = defaults.string(forKey: Self.lineWidthKey).flatMap(LineWidth.init(rawValue:)) ?? .medium
    }

    /// The canvases' windows, which captures and recordings take in.
    public var canvasWindowIDs: Set<CGWindowID> {
        Set(boards.compactMap { $0.panel.windowNumber > 0 ? CGWindowID($0.panel.windowNumber) : nil })
    }

    public func toggle() {
        isActive ? stop() : start()
    }

    /// Puts a canvas over every display and the toolbar on the one with the pointer.
    public func start() {
        guard !isActive else { return }
        isActive = true
        clicksThrough = false
        canvasInputEnabled = true
        coexistingWithGuides = false
        history = []
        future = []
        boards = NSScreen.screens.map { SketchBoard(screen: $0, controller: self) }
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first {
            let toolbar = SketchToolbar(controller: self)
            toolbar.show(on: screen)
            self.toolbar = toolbar
        }
        board(at: pointer)?.takeKeyboard()
        screensObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        VoiceOver.announce(String(localized: "Draw on Screen. Press Escape to stop.", bundle: .module))
        onChange?()
        onCanvasesShown?()
    }

    /// Takes the canvases, their marks, and the toolbar away.
    public func stop() {
        guard isActive else { return }
        isActive = false
        if let screensObserver { NotificationCenter.default.removeObserver(screensObserver) }
        screensObserver = nil
        HoverTag.shared.dismiss()
        for board in boards { board.close() }
        boards = []
        canvasInputEnabled = true
        coexistingWithGuides = false
        toolbar?.orderOut(nil)
        toolbar?.close()
        toolbar = nil
        history = []
        future = []
        onChange?()
    }

    /// A display added, taken away, or rearranged while drawing: each display that stays keeps its canvas and marks,
    /// one added gets a canvas, and the toolbar comes back onto a display if its own went.
    private func screensChanged() {
        guard isActive else { return }
        let screens = NSScreen.screens
        let kept = screens.map { screen in
            guard let board = boards.first(where: { $0.display == screen.guideDisplayID }) else {
                let board = SketchBoard(screen: screen, controller: self)
                updateCanvasInput(for: board)
                board.panel.level = canvasLevel
                return board
            }
            board.fit(to: screen)
            return board
        }
        for board in boards where !kept.contains(where: { $0 === board }) { board.close() }
        let added = kept.contains { board in !boards.contains { $0 === board } }
        boards = kept
        if let toolbar, !screens.contains(where: { $0.frame.intersects(toolbar.capsuleFrame) }), let screen = NSScreen.main ?? screens.first {
            toolbar.place(on: screen)
        }
        toolbar?.refresh()
        if added { onCanvasesShown?() }
    }

    // MARK: Choices

    func commitActiveText() {
        for board in boards { board.view.commitTextEditing() }
    }

    var isEditingText: Bool {
        boards.contains { $0.view.isEditingText }
    }

    func choose(_ tool: Tool) {
        commitActiveText()
        self.tool = tool
        defaults.set(tool.rawValue, forKey: Self.toolKey)
        let resuming = clicksThrough
        if resuming { updateClickThroughState(false) }
        toolbar?.refresh()
        if resuming { VoiceOver.announce(String(localized: "Drawing", bundle: .module)) }
        onToolSelected?()
        // Chosen by its key with the pointer on a canvas, the pointer takes the new tool's look at once.
        let pointer = NSEvent.mouseLocation
        if board(at: pointer)?.panel.isVisible == true, toolbar?.capsuleFrame.contains(pointer) != true {
            SketchView.cursor(for: tool).set()
        }
    }

    func choose(_ color: RGBA) {
        self.color = color
        if let index = Self.colors.firstIndex(of: color) { defaults.set(index, forKey: Self.colorKey) }
        for board in boards { board.view.refreshActiveTextStyle() }
        toolbar?.refresh()
    }

    public func choose(_ lineWidth: LineWidth) {
        self.lineWidth = lineWidth
        defaults.set(lineWidth.rawValue, forKey: Self.lineWidthKey)
        for board in boards { board.view.refreshActiveTextStyle() }
        toolbar?.refresh()
    }

    public func cycleLineWidth() {
        let all = LineWidth.allCases
        let nextIndex = ((all.firstIndex(of: lineWidth) ?? 0) + 1) % all.count
        choose(all[nextIndex])
    }

    public func stepLineWidth(up: Bool) {
        let all = LineWidth.allCases
        let index = all.firstIndex(of: lineWidth) ?? 1
        let target = up ? min(index + 1, all.count - 1) : max(index - 1, 0)
        choose(all[target])
    }

    /// What the toolbar's note and VoiceOver say while Click Through is on: the canvas has given the keyboard up with
    /// the clicks, so T and Escape cannot bring drawing back, and a click on the toolbar does.
    static var clickThroughNote: String {
        String(localized: "Clicks and keys go to the apps. Pick a tool to draw again.", bundle: .module)
    }

    public func setClicksThrough(_ on: Bool) {
        let shouldSelectCanvas = !on && clicksThrough && !canvasInputEnabled
        updateClickThroughState(on)
        toolbar?.refresh()
        VoiceOver.announce(on ? Self.clickThroughNote : String(localized: "Drawing", bundle: .module))
        if shouldSelectCanvas { onToolSelected?() }
    }

    private func updateClickThroughState(_ on: Bool) {
        if on { commitActiveText() }
        clicksThrough = on
        updateCanvasInput(releaseKey: on || !canvasInputEnabled)
        restoreCanvasKeyboardIfNeeded(canvasInputEnabled)
    }

    public func setCanvasInputEnabled(_ enabled: Bool, takingKeyboard: Bool = false) {
        guard canvasInputEnabled != enabled else {
            if takingKeyboard { restoreCanvasKeyboardIfNeeded(enabled) }
            return
        }
        if !enabled { commitActiveText() }
        canvasInputEnabled = enabled
        updateCanvasInput(releaseKey: !enabled)
        restoreCanvasKeyboardIfNeeded(enabled)
    }

    private func updateCanvasInput(releaseKey: Bool) {
        for board in boards {
            updateCanvasInput(for: board)
            if releaseKey && board.panel.isKeyWindow {
                board.panel.orderOut(nil)
                board.panel.orderFrontRegardless()
            }
        }
    }

    private func restoreCanvasKeyboardIfNeeded(_ enabled: Bool) {
        guard enabled && !clicksThrough else { return }
        board(at: NSEvent.mouseLocation)?.takeKeyboard()
    }

    public func setCoexistingWithGuides(_ coexisting: Bool) {
        guard coexistingWithGuides != coexisting else { return }
        coexistingWithGuides = coexisting
        for board in boards { board.panel.level = canvasLevel }
    }

    private var canvasLevel: NSWindow.Level {
        coexistingWithGuides ? .floating : SketchPanel.level
    }

    private func updateCanvasInput(for board: SketchBoard) {
        board.panel.allowsKey = canvasInputEnabled && !clicksThrough
        board.panel.ignoresMouseEvents = !canvasInputEnabled || clicksThrough
    }

    func capture() {
        commitActiveText()
        onCapture?()
    }

    // MARK: Marks

    private var snapshot: Snapshot {
        Dictionary(boards.map { ($0.display, $0.view.marks) }, uniquingKeysWith: { first, _ in first })
    }

    private func restore(_ snapshot: Snapshot) {
        for board in boards { board.view.marks = snapshot[board.display] ?? [] }
    }

    /// Notes every board's marks before a change, for Undo; a new change leaves nothing to redo.
    func willChange() {
        history.append(snapshot)
        if history.count > 200 { history.removeFirst() }
        future = []
    }

    /// A board's marks changed: Undo, Redo, and Clear say whether they can act now.
    func marksDidChange() {
        toolbar?.refresh()
    }

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var hasMarks: Bool { boards.contains { !$0.view.marks.isEmpty } }

    func undo() {
        commitActiveText()
        guard let last = history.popLast() else { return NSSound.beep() }
        future.append(snapshot)
        restore(last)
    }

    func redo() {
        commitActiveText()
        guard let next = future.popLast() else { return NSSound.beep() }
        history.append(snapshot)
        restore(next)
    }

    func clear() {
        commitActiveText()
        guard hasMarks else { return }
        willChange()
        for board in boards { board.view.marks = [] }
    }

    /// The next counter's number, counted across every display.
    func nextCounterValue() -> Int {
        let values = boards.flatMap(\.view.marks).compactMap { item -> Int? in
            if case .counter(let counter) = item.shape { return counter.value }
            return nil
        }
        return (values.max() ?? 0) + 1
    }

    private func board(at point: CGPoint) -> SketchBoard? {
        boards.first { NSMouseInRect(point, $0.panel.frame, false) }
    }

    /// The keys a canvas answers while it has the keyboard: Escape finishes the text being typed, keeping it as the
    /// editor does, or stops; ⌘Z undoes, ⇧⌘Z redoes, Delete clears (⌘Delete too, the key that clears in Guides),
    /// 1 to 9 choose a tool (on the keypad too), [ / ] step line width, T clicks through.
    func handle(_ event: NSEvent) -> Bool {
        // Forward Delete and the keypad's digits carry these flags of their own; they are not modifiers held down.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad, .capsLock])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (event.keyCode, flags) {
        case (53, []):
            if isEditingText {
                commitActiveText()
            } else {
                stop()
            }
        case (51, []), (117, []), (51, .command), (117, .command):
            clear()
        case (_, .command) where key == "z":
            undo()
        case (_, [.command, .shift]) where key == "z":
            redo()
        case (_, []) where key == "t":
            setClicksThrough(!clicksThrough)
        case (_, []) where key == "[":
            stepLineWidth(up: false)
        case (_, []) where key == "]":
            stepLineWidth(up: true)
        case (_, []) where key.flatMap(Int.init).map { (1...Tool.allCases.count).contains($0) } == true:
            choose(Tool.allCases[Int(key!)! - 1])
        default:
            return false
        }
        return true
    }

    #if DEBUG
    /// Attaches an off-screen board for headless unit testing without putting a panel on screen.
    @discardableResult
    func debugAttachBoard(frame: CGRect = CGRect(x: 0, y: 0, width: 400, height: 300)) -> SketchView {
        let board = SketchBoard(frame: frame, display: CGDirectDisplayID(boards.count + 1), controller: self)
        boards.append(board)
        isActive = true
        return board.view
    }

    /// The toolbar alone in a window behind the desktop picture, for scripted renders that show nothing: `tool` in hand,
    /// or none while clicking through, with the note under it, the ink at `colorIndex` chosen, and Undo lit when
    /// `canUndo`.
    public static func debugToolbarWindow(dark: Bool, tool: Tool, colorIndex: Int, clicksThrough: Bool, canUndo: Bool) -> NSWindow {
        let controller = ScreenSketchController(defaults: UserDefaults(suiteName: "ohmyshot.sketch-render") ?? .standard)
        controller.tool = tool
        controller.color = colors[min(max(colorIndex, 0), colors.count - 1)]
        controller.clicksThrough = clicksThrough
        if canUndo { controller.history = [[:]] }
        let bar = SketchToolbarView(controller: controller)
        let room = SketchToolbarView.shadowRoom
        let size = bar.fittingSize
        let window = debugToolbarRenderWindow(size: size, margin: room, dark: dark)
        bar.frame = CGRect(origin: .zero, size: window.frame.size)
        window.contentView = bar
        // Kept for as long as the app runs: the bar holds its controller weakly.
        debugControllers.append(controller)
        window.orderFront(nil)
        if clicksThrough {
            let note = ScreenCanvasToolbarNote()
            note.show(clickThroughNote, beside: window) { [weak window] in window?.frame.insetBy(dx: room, dy: room) ?? .zero }
            note.debugLetIntoCaptures()
            debugNotes.append(note)
        }
        return window
    }

    private static var debugControllers: [ScreenSketchController] = []
    private static var debugNotes: [ScreenCanvasToolbarNote] = []
    #endif
}

/// One display's canvas: a clear panel over it and the view the marks are drawn in.
@MainActor
final class SketchBoard {
    let display: CGDirectDisplayID
    let panel: SketchPanel
    let view: SketchView

    convenience init(screen: NSScreen, controller: ScreenSketchController) {
        self.init(frame: screen.frame, display: screen.guideDisplayID, controller: controller)
        panel.orderFrontRegardless()
    }

    init(frame: CGRect, display: CGDirectDisplayID, controller: ScreenSketchController) {
        self.display = display
        panel = SketchPanel(frame: frame)
        view = SketchView(frame: CGRect(origin: .zero, size: frame.size), controller: controller)
        panel.contentView = view
        panel.initialFirstResponder = view
    }

    /// Over its display again, after the display moved or changed size.
    func fit(to screen: NSScreen) {
        guard panel.frame != screen.frame else { return }
        panel.setFrame(screen.frame, display: true)
    }

    /// Takes the keyboard without bringing the app forward, the canvas itself answering the keys: a panel made key
    /// keeps the window as its first responder until something in it is clicked.
    func takeKeyboard() {
        panel.makeKey()
        panel.makeFirstResponder(view)
    }

    func close() {
        view.cancelTextEditing()
        view.stopFrames()
        panel.orderOut(nil)
        panel.close()
    }
}

final class SketchPanel: ScreenCanvasPanel {
    /// Over apps and the menu bar, under the recording bar and its camera, which stay usable.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)

    init(frame: CGRect) {
        super.init(frame: frame, level: Self.level)
        setAccessibilityLabel(String(localized: "Drawing Canvas", bundle: .module))
    }
}

/// Draws a display's marks, the mark being drawn, and the laser's trails, in points from the display's top-left
/// corner. What changes as the pointer moves is redrawn where it was and where it is, not over the whole display.
@MainActor
final class SketchView: NSView, NSTextFieldDelegate {
    var marks: [Annotation] = [] {
        didSet {
            needsDisplay = true
            controller?.marksDidChange()
        }
    }

    var isEditingText: Bool { activeTextField != nil }

    private weak var controller: ScreenSketchController?
    private var drawing: Annotation? {
        didSet {
            invalidate(oldValue)
            invalidate(drawing)
        }
    }
    private var start: CGPoint?
    private var penPoints: [CGPoint] = []
    private var hasErasedInStroke = false
    private var lastErasePoint: CGPoint?
    private(set) var activeTextField: NSTextField?
    private var activeTextOrigin: CGPoint?
    private var trails: [(trail: LaserTrail, color: RGBA)] = []
    private var drawingTrail: (trail: LaserTrail, color: RGBA)?
    /// The trails' outlines as the last frame found them, and the room they take with their glow: the next frame
    /// redraws only there and where they have gone.
    private var laser: [(outline: CGPath, color: RGBA)] = []
    private var laserRoom = CGRect.null
    private(set) var frames: CADisplayLink?
    /// The width of the soft glow around a laser trail's core.
    private static let glow: CGFloat = 4

    init(frame: CGRect, controller: ScreenSketchController) {
        self.controller = controller
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel(String(localized: "Drawing Canvas", bundle: .module))
        setAccessibilityHelp(String(localized: "Draw with the pointer. Press 1 to 9 to choose a tool, [ or ] to change line width, T to click through, Delete to clear, Command-Z to undo, or Escape to stop.", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for mark in marks + [drawing].compactMap(\.self) {
            AnnotationRenderer.draw(mark, in: context, scale: 1, flippedBacking: true)
        }
        for (outline, color) in laser {
            // A soft glow under a bright core, as a laser pointer's dot looks.
            context.setFillColor(color.cgColor.copy(alpha: 0.35) ?? color.cgColor)
            context.addPath(outline.copy(strokingWithWidth: Self.glow, lineCap: .round, lineJoin: .round, miterLimit: 4))
            context.fillPath()
            context.setFillColor(color.cgColor)
            context.addPath(outline)
            context.fillPath()
        }
    }

    /// Asks for the room a mark takes, its shadow included, to be drawn again.
    private func invalidate(_ mark: Annotation?) {
        guard let room = mark?.drawingBounds(scale: 1), !room.isNull else { return }
        setNeedsDisplay(room.insetBy(dx: -2, dy: -2))
    }

    // MARK: Pointer

    /// The arrow for the laser, I-beam for text, and a crosshair for every other drawing or erasing tool.
    static func cursor(for tool: ScreenSketchController.Tool) -> NSCursor {
        switch tool {
        case .laser: .arrow
        case .text: .iBeam
        case .pen, .arrow, .rectangle, .ellipse, .counter, .highlighter, .eraser: .crosshair
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // Always: the canvas takes the keyboard without the app coming forward, so the app is seldom active.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        guard let controller else { return super.cursorUpdate(with: event) }
        Self.cursor(for: controller.tool).set()
    }

    // MARK: Drawing

    override func mouseDown(with event: NSEvent) {
        guard let controller else { return }
        if window?.isVisible == true { window?.makeKey() }
        let point = convert(event.locationInWindow, from: nil)
        if controller.isEditingText {
            let hadLocalText = !(activeTextField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            controller.commitActiveText()
            if controller.tool == .text && hadLocalText { return }
        }
        if window?.isVisible == true { Self.cursor(for: controller.tool).set() }
        let width = controller.strokeWidth
        switch controller.tool {
        case .laser:
            var trail = LaserTrail(width: width * 2.5)
            trail.add(point, at: event.timestamp)
            drawingTrail = (trail, controller.color)
            start = point
        case .pen, .highlighter:
            penPoints = [point]
            drawing = freehandMark(controller)
        case .arrow, .rectangle, .ellipse:
            start = point
        case .counter:
            let style = Style(color: controller.color, lineWidth: width, shadow: true)
            controller.willChange()
            marks.append(Annotation(shape: .counter(Counter(center: point, value: controller.nextCounterValue())), style: style))
        case .text:
            beginTextEditing(at: point)
        case .eraser:
            hasErasedInStroke = false
            lastErasePoint = nil
            erase(at: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller else { return }
        let point = convert(event.locationInWindow, from: nil)
        let constrained = event.modifierFlags.contains(.shift)
        let width = controller.strokeWidth
        switch controller.tool {
        case .laser:
            guard var active = drawingTrail, let start, start != point else { return }
            if active.trail.isDone(at: event.timestamp) {
                active.trail = LaserTrail(width: active.trail.width)
                active.trail.add(start, at: event.timestamp)
            }
            active.trail.add(point, at: event.timestamp)
            drawingTrail = active
            self.start = point
            startFrames()
        case .pen, .highlighter:
            guard !penPoints.isEmpty else { return }
            penPoints.append(point)
            drawing = freehandMark(controller)
        case .arrow, .rectangle, .ellipse:
            guard let start else { return }
            drawing = Self.shape(controller.tool, from: start, to: point, constrained: constrained, color: controller.color, lineWidth: width)
        case .eraser:
            erase(at: point)
        case .counter, .text:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let controller else { return }
        defer {
            if let drawingTrail, drawingTrail.trail.isVisible(at: event.timestamp) { trails.append(drawingTrail) }
            drawingTrail = nil
            drawing = nil
            start = nil
            penPoints = []
            hasErasedInStroke = false
            lastErasePoint = nil
        }
        // A laser's trail fades by itself; eraser, counter, and text commit on their own events.
        guard controller.tool != .laser, controller.tool != .counter, controller.tool != .text, controller.tool != .eraser, let drawing else { return }
        switch drawing.shape {
        case .pen, .highlighter:
            if penPoints.count < 2 { return }
        default:
            break
        }
        controller.willChange()
        marks.append(drawing)
    }

    override func keyDown(with event: NSEvent) {
        if controller?.handle(event) != true { super.keyDown(with: event) }
    }

    private func freehandMark(_ controller: ScreenSketchController) -> Annotation {
        let stroke = Stroke(points: penPoints)
        let highlighter = controller.tool == .highlighter
        let style = Style(
            color: highlighter ? controller.color.withAlpha(0.38) : controller.color,
            lineWidth: controller.strokeWidth * (highlighter ? 3.5 : 1),
            shadow: !highlighter
        )
        return Annotation(shape: highlighter ? .highlighter(stroke) : .pen(stroke), style: style)
    }

    static func shape(
        _ tool: ScreenSketchController.Tool, from start: CGPoint, to end: CGPoint,
        constrained: Bool, color: RGBA, lineWidth: CGFloat = ScreenSketchController.LineWidth.medium.value
    ) -> Annotation? {
        guard let annotationTool = tool.mark, annotationTool.dragsShape else { return nil }
        guard hypot(end.x - start.x, end.y - start.y) >= 3 else { return nil }
        let settings = ToolSettings(color: color, lineWidth: lineWidth, shadow: true, cornerRadius: 6)
        return annotationTool.mark(from: start, to: end, constrained: constrained, settings: settings)
    }

    // MARK: Inline Text

    func beginTextEditing(at point: CGPoint) {
        guard controller != nil else { return }
        cancelTextEditing()
        let field = NSTextField()
        field.cell = SketchTextFieldCell()
        field.stringValue = ""
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.wantsLayer = true
        field.delegate = self
        field.placeholderString = String(localized: "Type text…", bundle: .module)
        activeTextField = field
        activeTextOrigin = point
        addSubview(field)
        refreshActiveTextStyle()
        if window?.isVisible == true { window?.makeKey() }
        window?.makeFirstResponder(field)
    }

    func refreshActiveTextStyle() {
        guard let controller, let field = activeTextField else { return }
        let fontSize = controller.lineWidth.fontSize
        let font = TextLayout.font(pointSize: fontSize)
        field.font = font
        field.textColor = controller.color.prefersDarkInk ? NSColor(white: 0, alpha: 0.88) : .white
        field.layer?.backgroundColor = controller.color.cgColor
        field.layer?.cornerRadius = fontSize * 0.32
        field.layer?.cornerCurve = .continuous
        if let cell = field.cell as? SketchTextFieldCell {
            cell.textInset = CGSize(width: (fontSize * 0.4).rounded(), height: (fontSize * 0.16).rounded())
        }
        resizeActiveTextField()
    }

    /// Keep the label, including the shadow and antialiasing in drawingBounds, inside the canvas.
    private var textArea: CGRect {
        let margin = AnnotationRenderer.shadowBlur * 2 + AnnotationRenderer.shadowDrop + 2
        return bounds.insetBy(dx: margin, dy: margin)
    }

    private func resizeActiveTextField() {
        guard let controller, let field = activeTextField, let origin = activeTextOrigin else { return }
        let fontSize = controller.lineWidth.fontSize
        let sample = field.stringValue.isEmpty ? (field.placeholderString ?? "M") : field.stringValue
        let font = TextLayout.font(pointSize: fontSize)
        let measured = (sample as NSString).size(withAttributes: [.font: font])
        let padX = (fontSize * 0.4).rounded()
        let padY = (fontSize * 0.16).rounded()
        let area = textArea
        let width = min(max(ceil(measured.width) + padX * 2 + 12, 84), area.width)
        let height = ceil(max(measured.height, fontSize * TextLayout.lineSpacing)) + padY * 2
        let x = max(area.minX, min(origin.x - padX, area.maxX - width))
        let y = max(area.minY, min(origin.y - height / 2, area.maxY - height))
        field.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    func controlTextDidChange(_ obj: Notification) {
        resizeActiveTextField()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitTextEditing()
            return true
        }
        return false
    }

    func commitTextEditing() {
        guard let field = activeTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = field.frame.origin
        cancelTextEditing()
        guard let controller, !text.isEmpty else { return }
        let area = textArea
        var block = TextBlock(origin: origin, string: text, fontSize: controller.lineWidth.fontSize, look: .label)
        var size = TextLayout(block, scale: 1).size
        if size.width > area.width {
            // The label's rounded padding may add a point to the specified wrap width.
            block.width = max(1, floor(area.width) - 1)
            size = TextLayout(block, scale: 1).size
        }
        block.origin.x = max(area.minX, min(origin.x, area.maxX - size.width))
        block.origin.y = max(area.minY, min(origin.y, area.maxY - size.height))
        let style = Style(color: controller.color, lineWidth: controller.strokeWidth, shadow: true)
        controller.willChange()
        marks.append(Annotation(shape: .text(block), style: style))
    }

    func cancelTextEditing() {
        guard let field = activeTextField else { return }
        activeTextField = nil
        activeTextOrigin = nil
        field.delegate = nil
        field.removeFromSuperview()
        if window?.firstResponder == nil || window?.firstResponder === window {
            window?.makeFirstResponder(self)
        }
    }

    // MARK: Eraser

    /// Erases any marks intersecting the path from the previous erase sample to `point`, recording at most
    /// one undo snapshot per erase stroke.
    private func erase(at point: CGPoint) {
        guard let controller else { return }
        let tolerance = max(controller.strokeWidth * 2, 10)
        let from = lastErasePoint ?? point
        lastErasePoint = point
        let distance = hypot(point.x - from.x, point.y - from.y)
        let steps = max(1, Int(ceil(distance / 6)))
        var hitIDs = Set<Annotation.ID>()
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let sample = CGPoint(x: from.x + (point.x - from.x) * t, y: from.y + (point.y - from.y) * t)
            for mark in marks where !hitIDs.contains(mark.id) {
                if mark.contains(sample, tolerance: tolerance, scale: 1, interior: true) {
                    hitIDs.insert(mark.id)
                }
            }
        }
        guard !hitIDs.isEmpty else { return }
        if !hasErasedInStroke {
            controller.willChange()
            hasErasedInStroke = true
        }
        marks.removeAll { hitIDs.contains($0.id) }
    }

    // MARK: Frames

    /// The laser's frames, drawn only while a trail is fading.
    private func startFrames() {
        guard frames == nil else { return }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        frames = link
    }

    func stopFrames() {
        frames?.invalidate()
        frames = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        refreshLaser(at: CACurrentMediaTime())
    }

    func refreshLaser(at now: TimeInterval) {
        trails.removeAll { $0.trail.isDone(at: now) }
        laser = trails.compactMap { item in item.trail.outline(at: now).map { (outline: $0, color: item.color) } }
        if let drawingTrail, let outline = drawingTrail.trail.outline(at: now) { laser.append((outline, drawingTrail.color)) }
        let room = laser.reduce(CGRect.null) { $0.union($1.outline.boundingBoxOfPath) }
        let padded = room.isNull ? room : room.insetBy(dx: -(Self.glow / 2 + 2), dy: -(Self.glow / 2 + 2))
        let dirty = laserRoom.union(padded)
        if !dirty.isNull { setNeedsDisplay(dirty) }
        laserRoom = padded
        if laser.isEmpty { stopFrames() }
    }
}

@MainActor
final class SketchToolbar: ScreenCanvasToolbarPanel {
    private let bar: SketchToolbarView

    init(controller: ScreenSketchController) {
        bar = SketchToolbarView(controller: controller)
        super.init(bar: bar)
    }

    func refresh() {
        bar.refresh()
        showNote(bar.controller?.clicksThrough == true ? ScreenSketchController.clickThroughNote : nil, for: bar)
    }

    func refreshAndResize() {
        refresh()
        resize(toFit: bar)
    }
}

/// The toolbar's capsule, the in-place toolbar's sibling: the tools, the inks, line width, Undo, Redo, and Clear,
/// then Click Through, optional Capture, and Done, in 30 pt round chips 6 pt inside a 42 pt capsule, groups parted by
/// hairlines. Glass over an opaque window-colored backing, a solid capsule with Reduce Transparency. The tool in hand
/// is marked as the editor marks it, its symbol in the accent on the selected fill, and Click Through carries an active
/// ring while on; the chosen ink is ringed in the label ink, as the style capsule rings it.
@MainActor
final class SketchToolbarView: ScreenCanvasToolbarView {
    enum Action {
        case lineWidth, undo, redo, clear, clickThrough, capture, done
    }

    fileprivate weak var controller: ScreenSketchController?
    private var toolChips: [ScreenSketchController.Tool: RailChip] = [:]
    private var actionChips: [Action: RailChip] = [:]

    init(controller: ScreenSketchController) {
        self.controller = controller
        super.init(frame: .zero)
        for (index, tool) in ScreenSketchController.Tool.allCases.enumerated() {
            let chip = makeChip(
                symbol: tool.symbol, name: tool.name, help: "\(tool.name) (\(index + 1))", action: #selector(clicked(_:))
            )
            chip.setButtonType(.onOff)
            toolChips[tool] = chip
            stack.addArrangedSubview(chip)
        }
        stack.addCapsuleDivider()
        addInks(ScreenSketchController.colors, action: #selector(clicked(_:)))
        stack.addCapsuleDivider()
        let widthChip = makeLineWidthChip(
            name: controller.lineWidth.name, diameter: controller.lineWidth.dotDiameter, action: #selector(clicked(_:))
        )
        actionChips[.lineWidth] = widthChip
        stack.addArrangedSubview(widthChip)
        stack.addCapsuleDivider()
        add(.undo, symbol: "arrow.uturn.backward", name: String(localized: "Undo", bundle: .module), help: String(localized: "Undo (⌘Z)", bundle: .module))
        add(.redo, symbol: "arrow.uturn.forward", name: String(localized: "Redo", bundle: .module), help: String(localized: "Redo (⇧⌘Z)", bundle: .module))
        let clear = String(localized: "Clear", bundle: .module)
        add(.clear, symbol: "trash", name: clear, help: "\(clear) (⌫)")
        stack.addCapsuleDivider()
        add(.clickThrough, symbol: "cursorarrow.click.2", name: String(localized: "Click Through", bundle: .module), help: ScreenCanvasToolbarNote.clickThroughHelp)
        actionChips[.clickThrough]?.setButtonType(.onOff)
        add(.capture, symbol: "camera", name: String(localized: "Capture", bundle: .module), help: String(localized: "Capture screen with drawings", bundle: .module))
        actionChips[.capture]?.isHidden = controller.onCapture == nil
        let done = String(localized: "Done", bundle: .module)
        add(.done, symbol: "xmark", name: done, help: "\(done) (Esc)")
        finishSetup(label: String(localized: "Draw on Screen", bundle: .module))
    }

    override func refreshChips(fills: Palette) {
        guard let controller else { return }
        for (tool, chip) in toolChips { paint(chip, fills: fills, on: tool == controller.tool && !controller.clicksThrough) }
        paintInks(ScreenSketchController.colors, selected: controller.color)
        if let widthChip = actionChips[.lineWidth] {
            widthChip.image = StyleCapsule.sizeDot(diameter: controller.lineWidth.dotDiameter)
            widthChip.toolTip = "\(controller.lineWidth.name) ([ / ])"
            widthChip.setAccessibilityValue(controller.lineWidth.name)
            widthChip.menu = makeLineWidthMenu(
                choices: ScreenSketchController.LineWidth.allCases.map { ($0.name, $0.rawValue) },
                selected: controller.lineWidth.rawValue, action: #selector(lineWidthChosen(_:))
            )
            paint(widthChip, fills: fills)
        }
        paint(actionChips[.undo], fills: fills, enabled: controller.canUndo)
        paint(actionChips[.redo], fills: fills, enabled: controller.canRedo)
        paint(actionChips[.clear], fills: fills, enabled: controller.hasMarks)
        paintClickThrough(
            actionChips[.clickThrough], fills: fills, on: controller.clicksThrough,
            resumeHelp: String(localized: "Click here to resume drawing", bundle: .module)
        )
        if let captureChip = actionChips[.capture] {
            captureChip.isHidden = controller.onCapture == nil
            paint(captureChip, fills: fills)
        }
        paint(actionChips[.done], fills: fills)
    }

    private func add(_ action: Action, symbol: String, name: String, help: String) {
        let chip = makeChip(symbol: symbol, name: name, help: help, action: #selector(clicked(_:)))
        chip.setButtonType(.momentaryChange)
        actionChips[action] = chip
        stack.addArrangedSubview(chip)
    }

    @objc private func lineWidthChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let width = ScreenSketchController.LineWidth(rawValue: raw) else { return }
        controller?.choose(width)
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let controller else { return }
        if let tool = toolChips.first(where: { $0.value === sender })?.key {
            controller.choose(tool)
        } else if let index = inkChips.firstIndex(where: { $0 === sender }) {
            controller.choose(ScreenSketchController.colors[index])
        } else if let action = actionChips.first(where: { $0.value === sender })?.key {
            switch action {
            case .lineWidth: controller.cycleLineWidth()
            case .undo: controller.undo()
            case .redo: controller.redo()
            case .clear: controller.clear()
            case .clickThrough: controller.setClicksThrough(!controller.clicksThrough)
            case .capture: controller.capture()
            case .done: controller.stop()
            }
        }
        // A chip that is on or off toggles itself as it is clicked; the controller decides what shows.
        refresh()
    }

    #if DEBUG
    /// What the chips show, for tests: the tools that are on, and whether Undo, Redo, and Clear can act and Click Through
    /// is on.
    var debugLook: (toolsOn: [ScreenSketchController.Tool], undo: Bool, redo: Bool, clear: Bool, clicksThrough: Bool) {
        (
            ScreenSketchController.Tool.allCases.filter { toolChips[$0]?.state == .on },
            actionChips[.undo]?.isEnabled == true, actionChips[.redo]?.isEnabled == true, actionChips[.clear]?.isEnabled == true,
            actionChips[.clickThrough]?.state == .on
        )
    }

    var debugHasCaptureChip: Bool {
        !(actionChips[.capture]?.isHidden ?? true)
    }

    var debugClickThroughTooltip: String? {
        actionChips[.clickThrough]?.toolTip
    }
    #endif
}

private final class SketchTextFieldCell: NSTextFieldCell {
    var textInset = CGSize.zero

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: rect.insetBy(dx: textInset.width, dy: textInset.height))
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        super.titleRect(forBounds: rect.insetBy(dx: textInset.width, dy: textInset.height))
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect.insetBy(dx: textInset.width, dy: textInset.height), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: rect.insetBy(dx: textInset.width, dy: textInset.height), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}
