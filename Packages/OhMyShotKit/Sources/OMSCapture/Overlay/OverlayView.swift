import AppKit
import CoreGraphics
import OMSCore
import OMSDesign
import QuartzCore

/// The capture overlay on one display: a lightly dimmed screen, the selection with its size, a small
/// crosshair, a magnifier for exact placement, and the All-In-One bar. Picking a color and measuring use
/// the same overlay, undimmed: the magnifier, or the ruler.
///
/// Everything is a layer whose geometry changes on input, with implicit animations off, so the overlay
/// never trails the pointer.
final class OverlayView: NSView {
    enum Mode: Sendable {
        /// Drag out a region.
        case area
        /// Click a window; the selection snaps to whichever window is under the pointer.
        case window
    }

    weak var delegate: OverlayViewDelegate?
    let display: DisplayInfo

    private(set) var mode: Mode = .area
    private(set) var windows: [WindowTarget] = []
    private var windowPress: (target: WindowTarget?, element: CGRect?)?
    /// Window mode tints the window under the pointer, and gives it an edge instead once it is clicked: while the button
    /// is down on it, and after, while its pixels are waited for.
    var showsWindowEdge: Bool { awaitsAnnotation || (windowPress != nil && windowPress?.target == hoveredWindow) }
    private(set) var hoveredWindow: WindowTarget? {
        didSet { if hoveredWindow != oldValue { leaveElements() } }
    }
    private(set) var selectedWindows: [WindowTarget] = []
    /// The window All-In-One highlights under the pointer before anything is chosen, when it is on this display: drawn
    /// as window mode draws its window, until a drag makes a selection.
    private(set) var highlightedWindow: OverlayController.HoveredWindow? {
        didSet { if highlightedWindow?.window != oldValue?.window { leaveElements() } }
    }
    /// An area being chosen snaps to the part of the highlighted window under the pointer (Settings › Capture).
    private(set) var snapsToElements = false
    /// The highlight came from the pointer: a window Tab went to is taken whole.
    private var followsElements = true
    /// The wheel chose how far in to go, which holds while the pointer stays on that part.
    private var steppedElements = false
    private var shiftHeld = false
    /// The smallest side, in points, of a part picked without the wheel: past a line of text (16) and its glyphs and
    /// icons, up to a button or a list row (20 and more). The wheel still goes into the smaller ones.
    static let snapSide: CGFloat = 20
    /// The least time between two reads of an app as the pointer moves.
    static let elementReadSpacing = Duration.milliseconds(30)
    /// Every display, for turning points between AppKit's space and the one Accessibility uses.
    var displayLayout = DisplayLayout(displays: [])

    /// Window mode's scroll wheel goes into the hovered window and back out: how far in it is (0, the window itself),
    /// the parts under the pointer it steps through (smallest first, read once the wheel first turns in), and what is
    /// left of a trackpad's travel toward the next step.
    private var elementDepth = 0
    private var elementChain: [WindowElement] = []
    private var elementPoint: CGPoint?
    private(set) var elementLookup: Task<Void, Never>?
    private var wheelTravel: CGFloat = 0
    /// Trackpad travel, in points, for one step in or out.
    static let wheelStep: CGFloat = 24
    /// Reads the parts of a window under a point (`ElementChain`), off the main thread; tests put in their own.
    var readElements: @Sendable (CGPoint, CGRect, pid_t, DisplayLayout) -> [WindowElement] = { point, window, pid, layout in
        ElementChain.elements(at: point, window: window, pid: pid, layout: layout)
    }
    /// Whether Accessibility lets OhMyShot read other apps' windows; tests say.
    var canReadElements: () -> Bool = { AppText.isAllowed }
    /// The part of the hovered window the wheel has gone into; nil at the window itself.
    var pickedElement: WindowElement? {
        guard elementDepth > 0, elementDepth <= elementChain.count else { return nil }
        return elementChain[elementChain.count - elementDepth]
    }
    /// Every display accepts the same adjustment shortcuts, even after keyboard focus moves.
    enum AdjustmentState { case none, holding, kept }
    var adjustmentState = AdjustmentState.none {
        didSet { if oldValue != adjustmentState && !isResetting { updateHelp() } }
    }
    /// What is highlighted at the size Shift, Option, or Command gave it, in its place; nil until one is held.
    var adjusted: CGRect? {
        didSet { if adjusted != oldValue { withoutAnimation { updateSelectionLayers() } } }
    }
    /// The pointer is a hand carrying the highlight, the system's own, so the crosshair and magnifier go.
    var showsHand = false
    /// The part a click would take while an area is chosen; nil for the whole window, as with windows chosen with
    /// Shift, or about to be in All-In-One.
    var snappedElement: WindowElement? {
        guard mode == .area, highlightedWindow != nil, selectedWindows.isEmpty, !(canAddWindows && shiftHeld) else { return nil }
        if let adjusted { return WindowElement(frame: adjusted, name: nil) }
        return pickedElement
    }
    /// The controller's selection, of which this display draws its part.
    private(set) var selection: SelectionModel
    /// Whether this display shows the selection's size: only one does.
    private(set) var showsReading = false
    private var capturedFrame: CapturedFrame?
    private var pointer: CGPoint?
    /// Where the pointer currently sits in this view's coordinates; nil when it is off this display.
    var currentPointer: CGPoint? { pointer }
    /// Whether the user is actively dragging a Measure box on this display.
    var isDraggingMeasureBox: Bool { measure?.isDrawingBox == true }
    /// Every display receives the first area press, even before the selection has any size. Once it
    /// begins, the actual-size lens stays out of the way, the crosshair staying, until a click with no drag
    /// leaves no selection or a new capture session resets the view.
    private var hasStartedAreaSelection = false
    private var chosenLoupeStyle: CaptureLoupeStyle = .magnified
    private var captureLoupeStyle: CaptureLoupeStyle {
        magnifierHeld ? .square : purpose.loupeStyle(
            chosenLoupeStyle, withCommand: chosenLoupeLook.withCommand, guideLines: guideLinesShow, commandHeld: commandHeld
        )
    }
    private var chosenLoupeLook = CaptureLoupeLook()
    private var loupeLook: CaptureLoupeLook { purpose == .color ? CaptureLoupeLook() : chosenLoupeLook }
    private var captureLoupeSize: CaptureLoupeSize = .small
    private(set) var guideLinesShow: CaptureGuideLines = .off
    private var commandHeld = false
    /// Z is held: a square lens on the pointer, whatever the magnifier the rest of the time, the screen's dimming in it and
    /// the system's crosshair over it.
    private(set) var magnifierHeld = false
    /// The key that brought it, by its place on the keyboard: its release may come with other modifiers.
    var magnifierKey: UInt16?
    /// Set by `simulate`, so the real (hidden) pointer cannot move a scripted render.
    private var isSimulated = false
    /// In-place annotation has the display: its interface takes the input and draws the selection.
    private(set) var isAnnotating = false
    /// In-place annotation is about to begin: the display is held for it, taking no input but Escape, which cancels.
    private(set) var awaitsAnnotation = false
    /// An All-In-One session: its modes on the bar, its letter keys.
    private(set) var isAllInOne = false
    private var sessionSnapsToText = false
    var snapsToText: Bool {
        sessionSnapsToText && OverlayController.allowsTextSnap(whileChoosing: delegate?.allInOneMode)
    }

    var canAddWindows: Bool {
        switch mode {
        case .area: isAllInOne && !toolbar.areaOnly && purpose == .screenshot && delegate?.allInOneMode == nil
        case .window: purpose.choosesSeveralWindows && !selectsLiveTranslation
        }
    }

    var canPickWindowElement: Bool {
        mode == .window && !isAnnotating && purpose.takesPicture && selectedWindows.isEmpty
    }
    private(set) var increasedContrast = false

    private let backdrop = CALayer()
    private let transientContent = CALayer()
    let room = CAShapeLayer()
    let outline = CAShapeLayer()
    let border = CAShapeLayer()
    /// Window mode's highlight: the whole window under the pointer in the accent.
    let windowTint = CAShapeLayer()
    /// The highlighted window's edge where windows in front of it cover it: white dashes over dark ones, as `border`
    /// lies over `outline`.
    let occludedWindowOutline = CAShapeLayer()
    let occludedWindowShade = CAShapeLayer()
    private let windowPreviewLayer = CALayer()
    private var windowPreviews: [WindowSnapshot] = []
    /// The parts of each previewed or hovered window that windows in front of it cover, in global points.
    private(set) var windowPreviewOcclusion: [CGWindowID: [CGRect]] = [:]
    /// The edges of the selection that snapped to text, drawn over `border` in the accent.
    let snapEdges = CAShapeLayer()
    /// Outlines for locked windows during Shift-click multi-selection, distinct from the hovered window.
    let lockedOutline = CAShapeLayer()
    let lockedBorder = CAShapeLayer()
    /// Numbered order badges (1, 2, …) shown at the top-left of each locked window on this display.
    var lockedBadges: [ReadingCapsule] = []
    let sizePill = ReadingCapsule()
    /// Subtle bottom-center shortcut hint shown in Pick Color and Window modes.
    let hintPill = ReadingCapsule()
    /// The keys of what is being chosen, a sentence a line, shown by ? near the display's edge.
    let keyList = ReadingCapsule()
    /// The keys that work right then, a few words each, in a corner of the pointer's display (`ShortcutHints`).
    let shortcutPanel = ShortcutPanel()
    /// When the panel shows, as Settings say for the session; none until a session says.
    private(set) var shortcutHints: ShortcutHints = .off
    /// ? brought the panel up, where Settings show it only when asked.
    var shortcutsRequested = false
    /// The corner the panel stands in; nil while it is away.
    var shortcutCorner: ShortcutCorner?
    /// Where the pointer last was over a frame set up on this display, which has the pointer's moves then.
    var setupPointer: CGPoint?
    /// A frame set up on this display on its way out, whose keys the panel no longer lists.
    var departingSubview: NSView?
    /// A session is being set up: the panel waits until the pointer is placed.
    private(set) var isResetting = false
    private let crosshairOutline = CAShapeLayer()
    private let crosshair = CAShapeLayer()
    private let loupeShadow = CAShapeLayer()
    private let loupe = CALayer()
    private let loupeImage = CALayer()
    /// The screen's dimming inside the lens Z brings, its edge lined, so what will be captured is told from what will not.
    private let loupeRoom = CAShapeLayer()
    private let loupeGrid = CAShapeLayer()
    /// The square lens's cross, clear at the target pixel.
    private let loupeCross = CAShapeLayer()
    /// The lines through the pointer, twice the display's size around it, so following it only moves the layer.
    private let guideLines = CALayer()
    private let loupeCenter = CAShapeLayer()
    /// Where the lens Z brings has its middle.
    private var loupeEdge: CGPoint?
    private var showsEdgeReticle = false
    /// An opposite-color outline keeps the adaptive center cell visible over neighboring pixels.
    private let loupeCenterOutline = CAShapeLayer()
    private static let reticleWhite = ScreenColor(srgbRed: 1, green: 1, blue: 1)!
    private static let reticleBlack = ScreenColor(srgbRed: 0, green: 0, blue: 0)!
    private let loupeRim = CAShapeLayer()
    private let loupePill = ReadingCapsule(showsSwatch: true)
    let toolbar = AllInOneBar()
    let selfTimerBar = SelfTimerDelayBar()
    /// Active Self-Timer delay for this session (seconds), or nil when the session is not a Self-Timer capture.
    private(set) var selfTimerDelay: Int?
    /// Copying text gets a lighter overlay than a screenshot: no dimming, no magnifier or readings, the
    /// system crosshair, and a selection drawn like selected text.
    private(set) var purpose: OverlayController.Purpose = .screenshot
    private(set) var selectsLiveTranslation = false
    private(set) var selectsContrastColor = false
    /// The notation picked colors are copied in, which the magnifier's reading shows while picking.
    private(set) var colorFormat: ColorFormat = .hex
    /// The ruler, while measuring.
    private(set) var measure: MeasureOverlay?

    init(display: DisplayInfo) {
        self.display = display
        selection = SelectionModel(bounds: display.frame, pixelsPerPoint: display.pixelsPerPoint)
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        let root = CALayer()
        root.contentsScale = display.backingScale
        layer = root
        wantsLayer = true
        buildLayers()
        toolbar.onSelect = { [weak self] choice in self?.toolbarChose(choice) }
        toolbar.isHidden = true
        addSubview(toolbar)
        selfTimerBar.onSelect = { [weak self] seconds in self?.chooseSelfTimerDelay(seconds) }
        selfTimerBar.isHidden = true
        addSubview(selfTimerBar)
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel(String(localized: "Capture overlay", bundle: .module))
        setAccessibilityHelp(String(localized: "Drag to capture an area. Press Space to capture a window instead. Press Escape to cancel.", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - State

    /// Starts a fresh session with the pointer at `globalPointer`. The All-In-One bar shows only on the
    /// display where the session started.
    /// `showsPointer` is false for a frozen screen until the overlay takes input: the system arrow is
    /// still showing then, and a crosshair under it would double it.
    /// `allInOne` adds All-In-One's modes to the bar and its letter keys: A, W, and F for an area, a window, or the
    /// screen; O, S, and R for text, a scrolling capture, or a recording; M to measure. Only a screenshot is All-In-One,
    /// which `OverlayController.begin` sees to once for every display. `modes` arranges those modes on the bar
    /// (Customize Toolbar…); a mode left out keeps its letter.
    func reset(
        pointer globalPointer: CGPoint, mode: Mode, windows: [WindowTarget], showsToolbar: Bool, showsPointer: Bool = true,
        purpose: OverlayController.Purpose = .screenshot, selectsLiveTranslation: Bool = false,
        selectsContrastColor: Bool = false, colorFormat: ColorFormat = .hex,
        captureLoupeStyle: CaptureLoupeStyle = .magnified, captureLoupeSize: CaptureLoupeSize = .small,
        captureLoupeLook: CaptureLoupeLook = CaptureLoupeLook(), measureUnit: MeasureUnit = .points,
        measureTolerance: MeasureTolerance = .medium, measureSnapsToContent: Bool = true,
        allInOne: Bool = false, modes: ItemLayout = ItemLayout(), snapsToText: Bool = false, selfTimerDelay: Int? = nil,
        guideLines: CaptureGuideLines = .off, shortcutHints: ShortcutHints = .off, snapsToElements: Bool = false
    ) {
        isResetting = true
        self.shortcutHints = shortcutHints
        shortcutsRequested = false
        shortcutCorner = nil
        setupPointer = nil
        withoutAnimation { shortcutPanel.layer.isHidden = true }
        clearTransientContent()
        self.snapsToElements = snapsToElements && purpose.snapsToElements
        resetSelection(mode: mode, windows: windows)
        shiftHeld = false
        commandHeld = false
        magnifierHeld = false
        magnifierKey = nil
        guideLinesShow = guideLines
        hasStartedAreaSelection = false
        showsReading = false
        isSimulated = false
        isAnnotating = false
        awaitsAnnotation = false
        isDraggingSelection = false
        capturedFrame = nil
        increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        self.purpose = purpose
        self.selectsLiveTranslation = purpose == .text && selectsLiveTranslation
        self.selectsContrastColor = purpose == .color && selectsContrastColor
        chosenLoupeStyle = captureLoupeStyle
        chosenLoupeLook = captureLoupeLook
        self.captureLoupeSize = captureLoupeSize
        self.colorFormat = colorFormat
        assert(!allInOne || purpose.mayBeAllInOne, "All-In-One is a screenshot's alone")
        isAllInOne = allInOne
        sessionSnapsToText = snapsToText
        if purpose == .measure {
            setUpMeasure(unit: measureUnit, tolerance: measureTolerance, snapsToContent: measureSnapsToContent)
        } else {
            removeMeasure()
        }
        // The size reading and hint pill steer clear of the bars.
        configureToolbars(shown: showsToolbar, selfTimerDelay: selfTimerDelay, modes: modes)
        window?.invalidateCursorRects(for: self)
        updateHelp()
        putKeysAway()
        withoutAnimation {
            restoreSelectionLayers()
            backdrop.contents = nil
            loupeImage.contents = nil
            updateSelectionLayers()
            updatePointer(showsPointer && display.frame.contains(globalPointer) ? local(globalPointer) : nil)
        }
        isResetting = false
        refreshShortcuts(animated: false)
    }

    private func resetSelection(mode: Mode, windows: [WindowTarget]) {
        self.mode = mode
        self.windows = windows
        windowPress = nil
        hoveredWindow = nil
        leaveElements()
        selectedWindows = []
        highlightedWindow = nil
        adjusted = nil
        showsHand = false
        adjustmentState = .none
        selection.reset()
    }

    // Reused panels must restore the edges hidden by annotation and lower its lens beneath the toolbar.
    private func restoreSelectionLayers() {
        layoutLoupe()
        applyAppearance()
        room.isHidden = !purpose.dimsScreen
        outline.isHidden = !purpose.dimsScreen
        windowTint.isHidden = false
        border.isHidden = false
        border.lineDashPattern = nil
        snapEdges.isHidden = false
        lockedOutline.isHidden = false
        lockedBorder.isHidden = false
        for layer in [loupeShadow, loupe, loupeRim, loupePill.layer] { layer.zPosition = 0 }
    }

    /// Measure's ruler, cleared, under the crosshair, with the measurements pinned on this display under it.
    private func setUpMeasure(unit: MeasureUnit, tolerance: MeasureTolerance, snapsToContent: Bool) {
        let measure = self.measure ?? MeasureOverlay(display: display)
        measure.onRedraw = nil
        measure.clear()
        if measure.layer.superlayer == nil {
            layer?.insertSublayer(measure.layer, below: crosshairOutline)
            layer?.insertSublayer(measure.pinnedLayer, below: measure.layer)
        }
        measure.showPinned(delegate?.pinnedMeasurements(for: self)?.marks(on: display.id) ?? [])
        measure.unit = unit
        measure.tolerance = tolerance
        measure.snapsToContent = snapsToContent
        measure.onRedraw = { [weak self] in self?.updateMeasureCrosshair() }
        self.measure = measure
    }

    private func removeMeasure() {
        measure?.onRedraw = nil
        measure?.clear()
        measure?.layer.removeFromSuperlayer()
        measure?.pinnedLayer.removeFromSuperlayer()
        measure = nil
    }

    private func configureToolbars(shown: Bool, selfTimerDelay: Int?, modes: ItemLayout) {
        toolbar.isHidden = !shown
        toolbar.alphaValue = 1
        toolbar.markAreaOnly(false)
        toolbar.taking = purpose.barTaking
        toolbar.showModes(isAllInOne, layout: modes)
        toolbar.markPurpose(nil)
        toolbar.usesWindowPreview(opensWindowChooser, allInOne: isAllInOne)
        markSelection(window: false, areaOnly: toolbar.areaOnly)
        layoutToolbar()
        configureSelfTimerBar(delay: selfTimerDelay)
    }

    /// Hands the view this display's captured frame, which the magnifier enlarges. In freeze mode the
    /// frame also becomes the backdrop, so the screen holds still while selecting.
    func show(_ frame: CapturedFrame, frozen: Bool) {
        capturedFrame = frame
        measure?.show(frame)
        withoutAnimation {
            backdrop.contents = frozen ? frame.image : nil
            loupeImage.contents = frame.image
            if !isAnnotating { updatePointer(pointer) }
        }
        // C takes a color once there is a frame, and a frame set up here fits its area to it with B.
        refreshShortcuts()
    }

    func showTransientContent(from snapshots: [TransientCaptureSnapshot], showsInWindowMode: Bool = false) {
        clearTransientContent()
        transientContent.isHidden = mode != .area && !showsInWindowMode
        for snapshot in snapshots {
            for region in snapshot.regions {
                guard let patch = snapshot.frame.cropped(to: region.intersection(display.frame)) else { continue }
                let image = CALayer()
                image.contents = patch.image
                image.contentsScale = display.backingScale
                image.contentsGravity = .resize
                image.frame = local(patch.frame)
                transientContent.addSublayer(image)
            }
        }
    }

    /// Places native window pixels over the immutable desktop and clips them at the display edges.
    func showWindowPreviews(
        _ snapshots: [WindowSnapshot], occlusion: [CGWindowID: [CGRect]] = [:]
    ) {
        let visible = snapshots.filter { !$0.selectionPictureFrame(in: displayLayout).intersection(display.frame).isEmpty }
        guard occlusion != windowPreviewOcclusion || visible.count != windowPreviews.count || !zip(visible, windowPreviews).allSatisfy({ current, previous in
            current.frame.image === previous.frame.image && current.frame.frame == previous.frame.frame
                && current.target.frame == previous.target.frame && current.pictureFrame == previous.pictureFrame
                && current.pixelsPerPoint == previous.pixelsPerPoint
        }) else { return }
        windowPreviews = visible
        let occlusionChanged = occlusion != windowPreviewOcclusion
        windowPreviewOcclusion = occlusion
        withoutAnimation {
            // The highlighted window's edge is dashed where it is covered.
            if occlusionChanged {
                if highlightedWindow != nil { updateSelectionLayers() } else { showCoveredEdge(nil) }
            }
            windowPreviewLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
            for snapshot in visible {
                let image = CALayer()
                image.contents = snapshot.frame.image
                image.contentsScale = snapshot.pixelsPerPoint
                image.contentsGravity = .resize
                image.frame = local(snapshot.selectionPictureFrame(in: displayLayout))
                let container = CALayer()
                container.frame = image.frame
                image.frame = container.bounds
                if let overlaps = occlusion[snapshot.target.id] {
                    let overlapPath = CGMutablePath()
                    overlapPath.addRects(overlaps.map {
                        local($0).offsetBy(dx: -container.frame.minX, dy: -container.frame.minY)
                    })
                    let uncovered = CAShapeLayer()
                    uncovered.frame = container.bounds
                    uncovered.path = CGPath(rect: container.bounds, transform: nil).subtracting(overlapPath)
                    uncovered.fillColor = CGColor(gray: 1, alpha: 1)
                    image.mask = uncovered
                }
                container.addSublayer(image)
                windowPreviewLayer.addSublayer(container)
            }
        }
    }

    func showCoveredEdge(_ path: CGPath?) {
        occludedWindowOutline.path = path
        occludedWindowShade.path = path
    }

    var debugWindowPreviewFrames: [CGRect] { windowPreviewLayer.sublayers?.map(\.frame) ?? [] }
    var debugWindowPreviewOcclusion: [CGWindowID: [CGRect]] { windowPreviewOcclusion }
    var debugWindowPreviewCount: Int { windowPreviewLayer.sublayers?.count ?? 0 }
    func debugWindowPreviewUses(_ image: CGImage) -> Bool {
        windowPreviews.contains { $0.frame.image === image }
    }
    var debugWindowPreviewIsAboveDimming: Bool {
        guard let layers = layer?.sublayers,
              let dimmingIndex = layers.firstIndex(where: { $0 === room }),
              let previewIndex = layers.firstIndex(where: { $0 === windowPreviewLayer }),
              let outlineIndex = layers.firstIndex(where: { $0 === outline }) else { return false }
        return dimmingIndex < previewIndex && previewIndex < outlineIndex
    }

    var debugTransientPatchCount: Int { transientContent.sublayers?.count ?? 0 }
    var debugTransientPatchFrames: [CGRect] { transientContent.sublayers?.map(\.frame) ?? [] }
    var debugTransientContentIsBelowDimmingAndSelection: Bool {
        guard let layers = layer?.sublayers,
              let transientIndex = layers.firstIndex(where: { $0 === transientContent }),
              let dimmingIndex = layers.firstIndex(where: { $0 === room }),
              let selectionIndex = layers.firstIndex(where: { $0 === outline }) else { return false }
        return transientIndex < dimmingIndex && transientIndex < selectionIndex
    }
    var debugTransientContentIsHidden: Bool { transientContent.isHidden }

    /// Turns this display's overlay into Measure where it stands (All-In-One's M): the frame it holds stays, and holds
    /// still even if the screen showed live, since the ruler reads that frame; the bar goes, as Measure has none, and the
    /// ruler takes the pointer at `globalPointer`.
    func turnToMeasure(
        pointer globalPointer: CGPoint, colorFormat: ColorFormat, unit: MeasureUnit, tolerance: MeasureTolerance, snapsToContent: Bool
    ) {
        let frame = capturedFrame
        reset(
            pointer: globalPointer, mode: .area, windows: [], showsToolbar: false, purpose: .measure, colorFormat: colorFormat,
            captureLoupeStyle: chosenLoupeStyle, captureLoupeSize: captureLoupeSize, measureUnit: unit, measureTolerance: tolerance,
            measureSnapsToContent: snapsToContent, shortcutHints: shortcutHints
        )
        if let frame { show(frame, frozen: true) }
    }

    /// Turns this display's overlay into Pick Color where it stands (All-In-One's Color): the frame stays held still,
    /// the bar goes, and the color loupe follows `globalPointer`.
    func turnToColor(pointer globalPointer: CGPoint, colorFormat: ColorFormat) {
        let frame = capturedFrame
        reset(
            pointer: globalPointer, mode: .area, windows: [], showsToolbar: false, purpose: .color, colorFormat: colorFormat,
            captureLoupeStyle: chosenLoupeStyle, captureLoupeSize: captureLoupeSize, shortcutHints: shortcutHints
        )
        if let frame { show(frame, frozen: true) }
    }

    private func configureSelfTimerBar(delay: Int?) {
        selfTimerDelay = delay.map { max($0, 1) }
        if let selfTimerDelay { selfTimerBar.configure(selected: selfTimerDelay) }
        selfTimerBar.isHidden = toolbar.isHidden || selfTimerDelay == nil
        selfTimerBar.alphaValue = 1
        layoutSelfTimerBar()
    }

    /// Shows or hides the temporary Self-Timer delay bar above All-In-One's mode bar.
    func setSelfTimerBar(delay: Int?) {
        configureSelfTimerBar(delay: delay)
        updateHelp()
        withoutAnimation { updateHintPill() }
        window?.invalidateCursorRects(for: self)
    }

    /// Switches between dragging a region and clicking a window, keeping the pointer where it is.
    func switchMode(to mode: Mode, windows: [WindowTarget]) {
        transientContent.isHidden = mode != .area
        resetSelection(mode: mode, windows: windows)
        isDraggingSelection = false
        markSelection(window: false, areaOnly: toolbar.areaOnly)
        window?.invalidateCursorRects(for: self)
        updateHelp()
        withoutAnimation {
            updateSelectionLayers()
            updatePointer(pointer)
        }
    }

    /// Updates the color format shown in the magnifier reading (Tab in Pick Color mode).
    func setColorFormat(_ format: ColorFormat, announce: Bool = true) {
        guard colorFormat != format else { return }
        colorFormat = format
        withoutAnimation { updatePointer(pointer) }
        if announce, purpose == .color, pointer != nil { announceValue() }
    }

    /// Updates the active temporary Self-Timer delay from the controller so every display stays in sync.
    func setSelfTimerDelay(_ seconds: Int) {
        guard selfTimerDelay != nil else { return }
        let clamped = max(seconds, 1)
        selfTimerDelay = clamped
        let previousCount = selfTimerBar.availableDelays.count
        selfTimerBar.select(clamped)
        layoutSelfTimerBar()
        if selfTimerBar.availableDelays.count != previousCount { updateHelp() }
        window?.invalidateCursorRects(for: self)
    }

    /// Drops the frame so its memory is released while the overlay is hidden, and takes away any
    /// interface in-place annotation put over it.
    func clear() {
        clearTransientContent()
        capturedFrame = nil
        windows = []
        windowPress = nil
        hoveredWindow = nil
        selectedWindows = []
        highlightedWindow = nil
        adjusted = nil
        showsHand = false
        adjustmentState = .none
        leaveElements()
        measure?.clear()
        isAnnotating = false
        awaitsAnnotation = false
        isDraggingSelection = false
        selfTimerDelay = nil
        selfTimerBar.isHidden = true
        setupPointer = nil
        putKeysAway()
        for subview in subviews where subview !== toolbar && subview !== selfTimerBar {
            subview.removeFromSuperview()
        }
        // The panel goes with the rest, and comes back where the display is shown again, as Settings said.
        shortcutCorner = nil
        withoutAnimation {
            shortcutPanel.layer.isHidden = true
            backdrop.contents = nil
            windowPreviews = []
            windowPreviewOcclusion = [:]
            windowPreviewLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
            loupeImage.contents = nil
            hintPill.layer.isHidden = true
            lockedOutline.path = nil
            lockedBorder.path = nil
            for badge in lockedBadges { badge.layer.isHidden = true }
        }
    }

    /// The display's frame, once it has arrived.
    func frame() -> CapturedFrame? {
        capturedFrame
    }

    /// Whether the screen shows its frame, held still, rather than the live screen.
    var isFrozen: Bool {
        backdrop.contents != nil
    }

    /// The color of the pixel at a point in global space, the one the magnifier centers on.
    func color(at globalPoint: CGPoint) -> ScreenColor? {
        let pixel = pixelCoordinate(at: local(globalPoint))
        return capturedFrame?.color(atPixel: pixel.x, pixel.y)
    }

    private var showsPendingMeasurementKeys = false

    private func updateMeasureCrosshair() {
        guard purpose == .measure, let measure else { return }
        if showsPendingMeasurementKeys != measure.isFindingEdges {
            showsPendingMeasurementKeys = measure.isFindingEdges
            refreshShortcuts()
        }
        guard pointer != nil else { return }
        setAccessibilityValue(measure.accessibilityValue)
        withoutAnimation {
            crosshair.isHidden = measure.showsLines
            crosshairOutline.isHidden = measure.showsLines
        }
    }

    #if DEBUG
    /// Whether the selection's white edge and its snapped edges are showing, for checking what a new session
    /// brings back after in-place annotation hid them.
    var debugEdgeLayersShow: (border: Bool, snapped: Bool) {
        (!border.isHidden, !snapEdges.isHidden)
    }

    var debugToolbarFrame: CGRect { toolbar.frame }
    var debugToolbarChoices: Set<AllInOneBar.Choice> { toolbar.onChoices }
    var debugAreaOnly: Bool { toolbar.areaOnly }
    func debugClickToolbar(_ choice: AllInOneBar.Choice) { toolbar.debugClick(choice) }

    var debugSelfTimerBarFrame: CGRect? {
        (!selfTimerBar.isHidden && selfTimerBar.alphaValue > 0) ? selfTimerBar.frame : nil
    }

    var debugSelfTimerDelay: Int? {
        selfTimerDelay
    }

    var debugSelfTimerBar: SelfTimerDelayBar { selfTimerBar }

    var debugPointerLayers: (crosshair: Bool, loupe: CGRect?, colorReading: CGRect?) {
        (!crosshair.isHidden, loupe.isHidden ? nil : loupe.frame,
         loupePill.layer.isHidden ? nil : loupePill.layer.frame)
    }

    /// What the size reading under the selection says.
    var debugSizeReading: String { sizePill.text }

    /// Visible locked-window order badge texts on this display, for tests.
    var debugSelectedWindowBadges: [String] {
        lockedBadges.filter { !$0.layer.isHidden }.map(\.text)
    }

    /// Whether distinct locked-window outline paths are drawn on this display, for tests.
    var debugHasLockedWindowPaths: Bool {
        lockedBorder.path != nil && lockedOutline.path != nil
    }

    /// Whether a separate hovered window is tinted on this display, for tests.
    var debugHasHoveredWindowPath: Bool {
        windowTint.path != nil
    }

    /// Visible bottom-center shortcut hint text and frame, for tests.
    var debugHintText: String? {
        hintPill.layer.isHidden ? nil : hintPill.text
    }

    var debugHintFrame: CGRect? {
        hintPill.layer.isHidden ? nil : hintPill.layer.frame
    }

    var debugLoupeCenterColors: (stroke: CGColor?, outline: CGColor?, outlineVisible: Bool) {
        (loupeCenter.strokeColor, loupeCenterOutline.strokeColor, !loupeCenterOutline.isHidden)
    }

    var debugGuideLines: CGPoint? { guideLines.isHidden ? nil : guideLines.position }

    var debugLoupeReticlePath: CGPath? { loupeCenter.path }

    var debugLoupeImageGeometry: (frame: CGRect, contentsRect: CGRect, gridVisible: Bool) {
        (loupeImage.frame, loupeImage.contentsRect, !loupeGrid.isHidden)
    }

    /// Whether the lens is raised over what was handed over, as it is while an edge is dragged.
    /// The dimming in the lens Z brings.
    var debugLoupeRoom: CGPath? { loupe.isHidden || loupeRoom.isHidden ? nil : loupeRoom.path }

    var debugLensRaised: Bool {
        [loupeShadow, loupe, loupeRim, loupePill.layer].allSatisfy { $0.zPosition > 0 }
    }

    /// Drags the ruler's box over `rect` (global space) and lets go, for scripted checks.
    func debugMeasureBox(_ rect: CGRect) {
        let box = local(rect)
        measure?.beginBox(at: CGPoint(x: box.minX, y: box.maxY))
        measure?.dragBox(to: CGPoint(x: box.maxX, y: box.minY))
        measure?.endBox()
    }

    var debugMeasurement: String? {
        measure?.measurement
    }

    /// Copies the ruler's measurement as ⌘C does, for scripted checks.
    func debugCopyMeasurement() {
        guard canUseMeasurement(), let text = measure?.measurement else { return }
        delegate?.overlayView(self, didCopyMeasurement: text, ending: false)
        measure?.flashCopied()
    }
    #endif

    func setMeasureUnit(_ unit: MeasureUnit, announce: Bool = true) {
        measure?.unit = unit
        setAccessibilityValue(measure?.accessibilityValue)
        if announce, measure?.accessibilityValue != nil { announceValue() }
    }

    func setMeasureTolerance(_ tolerance: MeasureTolerance, announce: Bool = true) {
        measure?.tolerance = tolerance
        setAccessibilityValue(measure?.accessibilityValue)
        if announce, measure?.accessibilityValue != nil { announceValue() }
    }

    /// Hands the display to in-place annotation: the frozen screen stays; the selection, readings,
    /// crosshair, magnifier, and All-In-One bar go, since its interface draws its own.
    func enterAnnotation() {
        magnifierKey = nil
        holdMagnifier(false)
        isAnnotating = true
        awaitsAnnotation = false
        // A frame set up here lists its own keys, out of the pointer's way from where it was; in-place annotation's
        // toolbar names its own, so the panel goes until then.
        setupPointer = pointer
        putKeysAway()
        refreshShortcuts()
        toolbar.isHidden = true
        selfTimerBar.isHidden = true
        withoutAnimation {
            showCoveredEdge(nil)
            for layer in [room, windowTint, outline, border, snapEdges, lockedOutline, lockedBorder, guideLines, crosshair, crosshairOutline, loupeShadow, loupe, loupeRim, hintPill.layer, sizePill.layer, loupePill.layer] {
                layer.isHidden = true
            }
            for badge in lockedBadges { badge.layer.isHidden = true }
        }
    }

    /// Holds the display for pending window snapshots or a frozen area. Keep the selection
    /// visible, block further edits and let Escape cancel while the requested pixels arrive.
    func awaitAnnotation() {
        magnifierKey = nil
        holdMagnifier(false)
        isAnnotating = true
        awaitsAnnotation = true
        if showsSystemCrosshair { window?.invalidateCursorRects(for: self) }
        putKeysAway()
        refreshShortcuts()
        toolbar.isHidden = true
        selfTimerBar.isHidden = true
        // Keep only the confirmed edges. The input aids would otherwise stay over the frozen area.
        withoutAnimation {
            for layer in [guideLines, crosshair, crosshairOutline, loupeShadow, loupe, loupeRim, loupePill.layer] {
                layer.isHidden = true
            }
            updateSelectionLayers()
        }
    }

    /// A secondary display shows only the portion of the confirmed window within its panel.
    func showConfirmedWindowOutlines(_ frames: [CGRect]) {
        let path = Self.combinedPath(Self.windowPaths(frames, on: display))
        withoutAnimation {
            outline.path = path
            outline.isHidden = false
            border.path = path
            border.isHidden = false
            showCoveredEdge(nil)
        }
    }

    /// Returns the display from a hosted setup view (such as All-In-One's framed area) back to the
    /// selection overlay, keeping its captured frame and frozen backdrop intact.
    func leaveAnnotation(mode: Mode, windows: [WindowTarget], showsToolbar: Bool, pointer globalPointer: CGPoint) {
        isAnnotating = false
        awaitsAnnotation = false
        setupPointer = nil
        putKeysAway()
        for subview in subviews where subview !== toolbar && subview !== selfTimerBar {
            subview.removeFromSuperview()
        }
        resetSelection(mode: mode, windows: windows)
        hasStartedAreaSelection = false
        showsReading = false
        isDraggingSelection = false
        transientContent.isHidden = mode != .area
        toolbar.isHidden = !showsToolbar
        toolbar.alphaValue = 1
        markSelection(window: false, areaOnly: toolbar.areaOnly)
        selfTimerBar.isHidden = toolbar.isHidden || selfTimerDelay == nil
        selfTimerBar.alphaValue = 1
        layoutToolbar()
        layoutSelfTimerBar()
        updateHelp()
        window?.invalidateCursorRects(for: self)
        withoutAnimation {
            restoreSelectionLayers()
            updateSelectionLayers()
        }
        movePointer(to: globalPointer)
    }

    /// Puts the crosshair and magnifier where the pointer is now, for an overlay that appears a moment
    /// after its session began.
    ///
    /// The crosshair and magnifier show only on the display the pointer is over; window mode highlights
    /// the window under it on every display the window reaches, clearing stale pointer and hover state on
    /// displays the window does not intersect.
    func movePointer(to globalPointer: CGPoint) {
        guard !isSimulated, !isAnnotating else { return }
        if display.frame.contains(globalPointer) {
            withoutAnimation { updatePointer(local(globalPointer)) }
        } else if mode == .window {
            let hovered = windows.first { pointerHits($0, at: globalPointer) }
            let spanning = hovered.flatMap { !$0.frame.intersection(display.frame).isEmpty ? $0 : nil }
            withoutAnimation {
                let hadElement = pickedElement != nil || showsElementHint
                let hadPointer = pointer != nil
                pointer = nil
                leaveElements()
                if hoveredWindow != spanning || hadElement || (hadPointer && !selectedWindows.isEmpty) {
                    hoveredWindow = spanning
                    updateSelectionLayers()
                }
                for layer in [crosshair, crosshairOutline, loupeShadow, loupe, loupeRim, loupePill.layer] {
                    layer.isHidden = true
                }
                updateHintPill()
                placeShortcuts()
            }
        } else if pointer != nil {
            // Once the pointer has left this display it has no controls or layers to update here.
            withoutAnimation { updatePointer(nil) }
        }
    }

    /// Shows the magnifier on `point` (this view's points) while a corner or edge of a selection that was handed
    /// over (in-place annotation, a set-up frame) is dragged, so the edge can be placed to the pixel; nil hides it.
    /// `point` is the pixel just inside the selection where the dragged edges meet, which the lens centers on. Only a
    /// frozen screen has pixels to enlarge; on a live one the lens stays hidden.
    func showEdgeLoupe(at point: CGPoint?) {
        let layers: [CALayer] = [loupeShadow, loupe, loupeRim, loupePill.layer]
        withoutAnimation {
            guard let point, isAnnotating, chosenLoupeStyle != .off, let frame = capturedFrame, backdrop.contents != nil else {
                setEdgeReticle(visible: false)
                for layer in layers {
                    layer.isHidden = true
                    layer.zPosition = 0
                }
                return
            }
            let center = magnifiedLensCenter(for: point)
            for layer in [loupe, loupeRim, loupeShadow] { layer.position = center }
            // Always enlarged and opaque: the actual-size picker's see-through lens is for aiming before a press.
            // The next session's appearance puts back what Settings chose.
            loupeImage.opacity = 1
            loupe.backgroundColor = .white
            loupeShadow.fillColor = .white
            loupeShadow.shadowOpacity = loupeLook.border.shadowOpacity
            let pixel = pixelCoordinate(at: point)
            loupeImage.contentsRect = contentsRect(around: pixel, in: frame.image)
            let color = frame.color(atPixel: pixel.x, pixel.y)
            setEdgeReticle(visible: true)
            updateLoupeCenter(for: color)
            loupePill.swatch = color?.cgColor
            let value = color.map { $0.string(in: colorFormat) }
            loupePill.text = value.map { "\(pixel.x), \(pixel.y)   \($0)" } ?? "\(pixel.x), \(pixel.y)"
            positionLoupeReading(at: point, lensCenter: center)
            // Above the frame and the dimming that what was handed over draws over the screen, as its views lie
            // over this view's own layers.
            for layer in layers {
                layer.isHidden = false
                layer.zPosition = 1
            }
            loupePill.layer.isHidden = !loupeLook.showsReading
        }
    }

    /// Where the magnified lens goes for a target at `point`: below and to the right of it, on the other side where
    /// the display's edge would cut it off.
    private func magnifiedLensCenter(for point: CGPoint) -> CGPoint {
        let diameter = loupeDiameter
        let offset = Theme.Loupe.offset
        var center = CGPoint(x: point.x + offset + diameter / 2, y: point.y - offset - diameter / 2)
        if center.x + diameter / 2 > bounds.maxX - 6 { center.x = point.x - offset - diameter / 2 }
        if center.y - diameter / 2 - 32 < bounds.minY + 6 { center.y = point.y + offset + diameter / 2 }
        return center
    }

    // MARK: Parts of a window

    var canStepAreaElements: Bool {
        guard mode == .area, let pid = wheelTarget?.pid else { return false }
        return pid != getpid()
    }

    private var wheelTarget: WindowTarget? {
        if mode == .window { return canPickWindowElement ? hoveredWindow : nil }
        guard snapsToElements, followsElements, !isDraggingSelection, !isAnnotating,
              adjustmentState == .none, selectedWindows.isEmpty else { return nil }
        return highlightedWindow?.window
    }

    /// In window mode, the wheel turned toward you goes into the part of the hovered window under the pointer, one
    /// level at a time (a panel, then the list in it, then a button), and turned away comes back out to the window. A
    /// click then takes that part as an area. The parts are read through Accessibility on the first turn in, for the
    /// window and point at hand; with the permission off the reading says how to give it. While an area is chosen and
    /// snaps to parts, the wheel steps through the highlighted window's, read already as the pointer moved.
    override func scrollWheel(with event: NSEvent) {
        guard let window = wheelTarget, let pid = window.pid, pid != getpid() else {
            return super.scrollWheel(with: event)
        }
        // Up (away from you, as the device moves) is out; a flick's momentum steps nothing.
        let travel = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        var steps = 0
        if event.hasPreciseScrollingDeltas {
            guard event.momentumPhase == [] else { return }
            wheelTravel += travel
            steps = Int((wheelTravel / Self.wheelStep).rounded(.towardZero))
            wheelTravel -= CGFloat(steps) * Self.wheelStep
        } else if travel != 0 {
            steps = travel > 0 ? 1 : -1
        }
        let inward = -steps
        guard inward != 0 else { return }
        guard canReadElements() else {
            leaveElements()
            showsElementHint = true
            withoutAnimation { updateSelectionLayers() }
            return
        }
        if inward > 0, elementChain.isEmpty || elementPoint != pointer {
            // Scrolling into a group after moving within it must use the child at the new point.
            if mode == .area, !steppedElements { return }
            lookUpElements(in: window, pid: pid, going: inward)
            return
        }
        if inward < 0 { cancelElementLookup() }
        stepElements(by: inward)
    }

    /// Reads the parts of `window` under the pointer off the main thread, then goes `going` steps in.
    private func lookUpElements(in window: WindowTarget, pid: pid_t, going inward: Int) {
        guard elementLookup == nil, let pointer else { return }
        let point = global(pointer)
        let layout = displayLayout
        let read = readElements
        elementLookup = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let chain = await Task.detached(priority: .userInitiated) {
                read(point, window.frame, pid, layout)
            }.value
            guard let self, !Task.isCancelled else { return }
            elementLookup = nil
            guard wheelTarget == window, self.pointer == pointer, canReadElements() else { return }
            elementPoint = pointer
            stepElements(by: inward, replacingWith: selectableElements(chain, at: point))
        }
    }

    private func stepElements(by steps: Int, replacingWith chain: [WindowElement]? = nil) {
        let previous = pickedElement
        if let chain {
            // A move inside the selected group keeps that group but can change every child beneath it.
            elementChain = chain
            if let previous, let index = chain.lastIndex(where: { $0.frame == previous.frame }) {
                elementDepth = chain.count - index
            } else {
                elementDepth = 0
            }
        }
        elementDepth = min(max(elementDepth + steps, 0), elementChain.count)
        guard pickedElement != previous || showsElementHint else { return }
        showsElementHint = false
        steppedElements = mode == .area
        withoutAnimation { updateSelectionLayers() }
        announceValue()
    }

    // MARK: Snapping to parts

    /// The window, app, and point to read parts for now; nil when there is nothing to read.
    private var elementRequest: (window: WindowTarget, pid: pid_t, point: CGPoint)? {
        // OhMyShot's own windows are never asked: Accessibility would answer them off the main thread.
        guard mode == .area, let window = wheelTarget, let pid = window.pid, pid != getpid(),
              let pointer, window.frame.contains(global(pointer)) else { return nil }
        return (window, pid, global(pointer))
    }

    /// Coalesce pointer motion during an outstanding AX read. The next read starts at the latest point.
    private func followElements() {
        guard let request = elementRequest else { return }
        guard canReadElements() else {
            if !elementChain.isEmpty {
                leaveElements()
                withoutAnimation { updateSelectionLayers() }
            }
            return
        }
        if steppedElements, (pickedElement?.frame ?? request.window.frame).contains(request.point) { return }
        steppedElements = false
        guard elementLookup == nil, elementPoint != pointer else { return }
        let layout = displayLayout, read = readElements
        elementLookup = Task { [weak self] in
            var last: CGPoint?
            while let next = self?.elementRequest, next.point != last, self?.steppedElements == false {
                guard !Task.isCancelled else { return }
                last = next.point
                let chain = await Task.detached(priority: .userInitiated) {
                    read(next.point, next.window.frame, next.pid, layout)
                }.value
                guard !Task.isCancelled else { return }
                self?.snap(to: chain, of: next.window, at: next.point)
                try? await Task.sleep(for: Self.elementReadSpacing)
                guard !Task.isCancelled else { return }
            }
            self?.elementLookup = nil
        }
    }

    /// A setup bar needs at least its minimum area. Never offer a part that cannot be confirmed.
    private func selectableElements(_ chain: [WindowElement], at point: CGPoint) -> [WindowElement] {
        // Window mode can still lead to All-In-One's frame. Skip only the parts that
        // its setup would reject, keeping small window parts for ordinary screenshots.
        let minimum = max(mode == .area ? 8 : 0, delegate?.minimumKeyboardAreaSide(for: self) ?? 0)
        return chain.filter {
            let visible = $0.frame.intersection(display.frame)
            return visible.contains(point) && min(visible.width, visible.height) >= minimum
        }
    }

    private func snap(to chain: [WindowElement], of window: WindowTarget, at point: CGPoint) {
        guard let now = elementRequest, now.window == window, now.point == point,
              !steppedElements, canReadElements() else { return }
        let before = pickedElement
        elementPoint = pointer
        elementChain = selectableElements(chain, at: point)
        elementDepth = elementChain.firstIndex { min($0.frame.width, $0.frame.height) >= Self.snapSide }
            .map { elementChain.count - $0 } ?? 0
        let needsRedraw = pickedElement != before || showsElementHint
        showsElementHint = false
        if needsRedraw { withoutAnimation { updateSelectionLayers() } }
    }

    /// The part of `window` a press at `point` takes, for a click to frame; nil for the whole window. Where the
    /// pointer has left the drawn part and the next is still being read, what holds that part is taken, and drawn.
    func pressElement(of window: WindowTarget, at point: CGPoint) -> CGRect? {
        guard highlightedWindow?.window == window, snappedElement != nil else { return nil }
        while let element = pickedElement, !element.frame.contains(point) { elementDepth -= 1 }
        withoutAnimation { updateSelectionLayers() }
        return snappedElement?.frame
    }

    private func cancelElementLookup() {
        elementLookup?.cancel()
        elementLookup = nil
    }

    /// Back to the window itself, the parts read for another window or point forgotten.
    private func leaveElements() {
        cancelElementLookup()
        elementPoint = nil
        elementChain = []
        elementDepth = 0
        wheelTravel = 0
        steppedElements = false
        showsElementHint = false
    }

    /// The reading says how to let the wheel go into windows: the Accessibility permission is off.
    private(set) var showsElementHint = false

    /// Draws the controller's selection: the part of it on this display, the size reading if this
    /// display has it. The All-In-One bar steps out of the way while a region is being dragged.
    private(set) var isDraggingSelection = false

    func show(selection: SelectionModel, showsReading: Bool, isDragging: Bool) {
        let keysBefore = (isDraggingSelection, isKeyboardFraming)
        let wasNative = showsSystemCrosshair
        self.selection = selection
        self.showsReading = showsReading
        self.isDraggingSelection = isDragging
        let hidesPicker = usesCenteredPicker && !hasStartedAreaSelection && (isDragging || selection.rect != nil)
        // A click with no drag leaves no selection: the lens comes back, so the hidden pointer is never lost.
        let restoresPicker = usesCenteredPicker && hasStartedAreaSelection && !isDragging && selection.rect == nil
        if hidesPicker { hasStartedAreaSelection = true }
        if restoresPicker { hasStartedAreaSelection = false }
        let toolbarAlpha: CGFloat = isDragging && selection.rect != nil ? 0 : 1
        let selfTimerAlpha: CGFloat = isDragging ? 0 : 1
        // The bars fading or coming back under the pointer hand the pointer between the arrow and the crosshair.
        let toolbarFades = (!toolbar.isHidden && toolbar.alphaValue != toolbarAlpha)
            || (!selfTimerBar.isHidden && selfTimerBar.alphaValue != selfTimerAlpha)
        if !toolbar.isHidden { toolbar.alphaValue = toolbarAlpha }
        if !selfTimerBar.isHidden { selfTimerBar.alphaValue = selfTimerAlpha }
        let cursorChanged = wasNative != showsSystemCrosshair
        if cursorChanged { window?.invalidateCursorRects(for: self) }
        withoutAnimation {
            updateSelectionLayers()
            if hidesPicker || restoresPicker || toolbarFades || cursorChanged { updatePointer(pointer) }
            updateHintPill()
        }
        // A drag, and the keyboard's frame, have keys of their own; as the selection grows, the panel only keeps off it.
        if keysBefore == (isDraggingSelection, isKeyboardFraming) {
            placeShortcuts()
        } else if purpose.takesPicture || snapsToElements {
            updateHelp()
        } else {
            refreshShortcuts()
        }
    }

    /// Whether the pointer is over a floating bar, where the system's arrow shows and the crosshair and magnifier
    /// don't: the bar would cover them, and the pointer would be nowhere to be seen.
    func wantsSystemCursor(at globalPoint: CGPoint) -> Bool {
        guard !isAnnotating else { return false }
        if showsHand { return true }
        let point = local(globalPoint)
        if !toolbar.isHidden && toolbar.alphaValue > 0 && toolbar.frame.contains(point) { return true }
        if !selfTimerBar.isHidden && selfTimerBar.alphaValue > 0 && selfTimerBar.frame.contains(point) { return true }
        return false
    }

    /// What the shortcut panel keeps off where a corner allows: the selection's part on this display, its size, and the
    /// magnifier with its reading.
    var shortcutContent: [CGRect] {
        var rects = [sizePill.layer, loupe, loupePill.layer].filter { !$0.isHidden }.map(\.frame)
        if mode == .area, let rect = (adjusted ?? selection.rect)?.intersection(display.frame), !rect.isNull, !rect.isEmpty {
            rects.append(local(rect))
        }
        return rects
    }

    /// Puts the pointer somewhere without mouse input, for scripted checks; the real (hidden) pointer
    /// cannot move it after that.
    func simulate(pointer globalPointer: CGPoint) {
        isSimulated = true
        withoutAnimation { updatePointer(local(globalPointer)) }
    }

    override func layout() {
        super.layout()
        layoutToolbar()
        layoutSelfTimerBar()
        withoutAnimation { updateHintPill() }
        placeShortcuts()
    }

    /// A frame set up for what comes next lists its keys in the panel from the moment it is on the display.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview is ShortcutListing { refreshShortcuts() }
    }

    /// A frame set up for what comes next takes its keys from the panel as it leaves.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard subview is ShortcutListing else { return }
        departingSubview = subview
        refreshShortcuts()
        departingSubview = nil
    }

    /// The system cursor stays responsive during first-frame rendering. A centered lens marks its
    /// own target. A mouse drag nudged with the keyboard needs a drawn crosshair at the offset corner.
    var tracksSystemPointer = false
    var showsSystemCrosshair: Bool {
        if purpose == .text { return true }
        guard mode == .area else { return false }
        if isDraggingSelection, selection.isNudged, !selection.usesKeyboard { return false }
        if magnifierHeld || purpose.showsSystemCrosshair(with: captureLoupeStyle) { return true }
        guard tracksSystemPointer, purpose.takesPicture, loupeLook.position == .beside else { return false }
        return captureLoupeStyle == .magnified || captureLoupeStyle == .square
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if showsSystemCrosshair, !isAnnotating { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        withoutAnimation { applyAppearance() }
    }

    // MARK: - Input

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    // Pointer moves go to the controller, which passes them to every display: the key panel hears moves
    // over other displays too, and drawing them here left a stray magnifier at this display's edge.
    override func mouseMoved(with event: NSEvent) {
        if showsSystemCrosshair, !isAnnotating, !showsHand,
           !wantsSystemCursor(at: global(convert(event.locationInWindow, from: nil))) { NSCursor.crosshair.set() }
        guard !isSimulated, !isAnnotating, !isKeyboardFraming else { return }
        delegate?.overlayView(self, didSeeShiftHeld: event.modifierFlags.contains(.shift))
        delegate?.overlayView(self, didSeeCommandHeld: event.modifierFlags.contains(.command))
        delegate?.overlayView(self, didMovePointerTo: global(convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        // Cursor rects only work in the key panel; on other displays the crosshair is set here.
        mouseMoved(with: event)
    }

    /// The text selection's edge: 1 pt, or 2 pt with Increase Contrast so it holds over blue content.
    static func textSelectionEdge(increasedContrast: Bool) -> CGFloat {
        increasedContrast ? 2 : 1
    }

    override func mouseExited(with event: NSEvent) {
        guard !isSimulated, !isAnnotating, !isKeyboardFraming, pointer != nil else { return }
        withoutAnimation { updatePointer(nil) }
    }

    // Area mode hands the press to the controller, which keeps one selection for every display: drag
    // events keep coming here even once the pointer is over another display, in global space.
    // Picking a color takes the pixel when the mouse is released; the ruler draws its box here, on the
    // display the press began on.
    override func mouseDown(with event: NSEvent) {
        guard !isAnnotating else { return }
        if mode == .window {
            // Alpha can resolve before mouse-up. Keep the target the user saw when pressing.
            windowPress = (hoveredWindow, pickedElement?.frame)
            withoutAnimation { updateSelectionLayers() }
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        switch purpose {
        case .color:
            break
        case .measure:
            measure?.beginBox(at: point)
            refreshShortcuts()
        case .screenshot, .text, .annotate, .record, .scroll:
            delegate?.overlayView(self, didPressAt: global(point))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, !isAnnotating else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch purpose {
        case .color:
            delegate?.overlayView(self, didMovePointerTo: global(point))
        case .measure:
            let inside = CGPoint(x: min(max(point.x, 0), bounds.maxX), y: min(max(point.y, 0), bounds.maxY))
            measure?.dragBox(to: inside)
            delegate?.overlayView(self, didMovePointerTo: global(inside))
        case .screenshot, .text, .annotate, .record, .scroll:
            delegate?.overlayView(self, didDragTo: global(point), modifiers: event.modifierFlags)
        }
    }

    /// Cycles through overlapping windows under the pointer, or all on-screen windows when fewer than two lie under it.
    func cycleWindow(backward: Bool = false) {
        guard mode == .window, !windows.isEmpty else { return }
        hoveredWindow = WindowCatalog.cycledTarget(
            from: hoveredWindow, at: pointer.map(global), in: windows, backward: backward, hits: pointerHits
        )
        withoutAnimation { updateSelectionLayers() }
        announceValue()
        delegate?.overlayView(self, didCycleWindow: hoveredWindow)
    }

    func setHoveredWindow(_ target: WindowTarget?) {
        guard mode == .window, hoveredWindow != target else { return }
        hoveredWindow = target
        withoutAnimation { updateSelectionLayers() }
    }

    private func toggleSelectedWindow(_ window: WindowTarget) {
        setSelectedWindows(OverlayController.toggledWindow(window, in: selectedWindows))
        announceValue()
        delegate?.overlayView(self, didChangeSelectedWindows: selectedWindows)
    }

    override func mouseUp(with event: NSEvent) {
        guard !isAnnotating, !isKeyboardFraming else { return }
        if mode == .window {
            let press = windowPress ?? (hoveredWindow, pickedElement?.frame)
            windowPress = nil
            if canAddWindows, event.modifierFlags.contains(.shift), let target = press.target {
                toggleSelectedWindow(target)
                return
            }
            confirmWindowSelection(target: press.target, element: press.element, modifiers: event.modifierFlags)
            return
        }
        switch purpose {
        case .color:
            delegate?.overlayView(self, didPickColorAt: global(convert(event.locationInWindow, from: nil)), modifiers: event.modifierFlags, keyboard: false)
        case .measure:
            guard isDraggingMeasureBox else { return }
            finishMeasureBox(with: event.modifierFlags)
        case .screenshot, .text, .annotate, .record, .scroll:
            delegate?.overlayView(self, didReleaseWith: event.modifierFlags)
        }
    }

    func finishMeasureBox(with modifiers: NSEvent.ModifierFlags) {
        measure?.endBox(snapping: modifiers.intersection([.command, .shift, .option, .control]).isEmpty)
        setAccessibilityValue(measure?.accessibilityValue)
        refreshShortcuts()
        announceValue()
    }

    /// AppKit can hand a Control-click over as a right-click. While an area is chosen Control is a key of the selection,
    /// so its press, drag, and release stay the left button's.
    private func isControlPress(_ event: NSEvent) -> Bool {
        [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) && mode == .area && !purpose.picksPixels
    }

    override func rightMouseDragged(with event: NSEvent) {
        isControlPress(event) ? mouseDragged(with: event) : super.rightMouseDragged(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        isControlPress(event) ? mouseUp(with: event) : super.rightMouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if !isAnnotating, isControlPress(event) { return mouseDown(with: event) }
        guard !isAnnotating else {
            super.rightMouseDown(with: event)
            return
        }
        if purpose == .measure, isDraggingMeasureBox {
            measure?.cancelBox()
            setAccessibilityValue(measure?.accessibilityValue)
            refreshShortcuts()
            return
        }
        // Measure's menu, with something to pin or clear; with neither, a right-click cancels, as it does elsewhere.
        if let menu = measureMenu() {
            delegate?.overlayView(self, showMenu: menu, at: convert(event.locationInWindow, from: nil))
            return
        }
        if isDraggingSelection {
            delegate?.overlayViewDidResetDrag(self)
        } else {
            delegate?.overlayViewDidCancel(self)
        }
    }

    /// Shift is about to choose windows in All-In-One: the highlight goes out to the whole window, and back.
    func holdShift(_ held: Bool) {
        guard held != shiftHeld else { return }
        shiftHeld = held
        if isAllInOne, pickedElement != nil { withoutAnimation { updateSelectionLayers() } }
    }

    func holdCommand(_ held: Bool) {
        guard held != commandHeld else { return }
        let style = captureLoupeStyle
        commandHeld = held
        guard captureLoupeStyle != style else { return withoutAnimation { updateGuideLines() } }
        restyleLoupe()
    }

    func holdMagnifier(_ held: Bool) {
        guard held != magnifierHeld else { return }
        magnifierHeld = held
        restyleLoupe()
        // The size reading makes way for the lens.
        withoutAnimation { updateSelectionLayers() }
    }

    private func restyleLoupe() {
        withoutAnimation {
            window?.invalidateCursorRects(for: self)
            layoutLoupe()
            applyAppearance()
            updatePointer(pointer)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        // AppKit keeps a key's release to itself while Command is down.
        if let magnifierKey, !event.modifierFlags.contains(.command), !CGEventSource.keyState(.combinedSessionState, key: magnifierKey) {
            releaseMagnifier()
        }
        guard !isAnnotating else { return }
        delegate?.overlayView(self, didSeeCommandHeld: event.modifierFlags.contains(.command))
        guard !isKeyboardFraming else { return }
        delegate?.overlayView(self, didSeeShiftHeld: event.modifierFlags.contains(.shift))
        delegate?.overlayView(self, didChangeModifiers: event.modifierFlags)
    }

    override func keyDown(with event: NSEvent) {
        // In-place annotation answers its own keys; what it leaves reaches here and goes no further, so
        // Space never switches to choosing a window under it. Until it has begun, Escape cancels here.
        guard !isAnnotating else {
            if awaitsAnnotation, event.keyCode == 53 {
                delegate?.overlayViewDidCancel(self)
            } else {
                super.keyDown(with: event)
            }
            return
        }
        handleShortcut(event)
        // What a key does can change what works next: a corner set, a box begun, a delay chosen.
        refreshShortcuts()
    }

    /// ⌘C copies the ruler's measurement; the overlay stays for the next one. Any ⌘ key first puts away the keys ? showed,
    /// as any other key does, ⌘Z in a framed area too.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) { _ = delegate?.overlayViewDidPutKeysAway(self) ?? putKeysAway() }
        guard purpose == .measure, event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" else {
            return super.performKeyEquivalent(with: event)
        }
        guard canUseMeasurement(), let text = measure?.measurement else { return true }
        delegate?.overlayView(self, didCopyMeasurement: text, ending: false)
        measure?.flashCopied()
        return true
    }

    /// How far in from the display's top or bottom edge the keys sit.
    static let keysInset: CGFloat = 40

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { delegate?.overlayViewDidReleaseSpace(self) }
        if event.keyCode == magnifierKey { releaseMagnifier() }
    }

    private func releaseMagnifier() {
        magnifierKey = nil
        delegate?.overlayView(self, didHoldMagnifier: false)
    }

    /// Marks what All-In-One's next area is for on the bar; nil for a plain capture.
    func markPurpose(_ choice: AllInOneBar.Choice?) {
        toolbar.markPurpose(choice)
        toolbar.usesWindowPreview(opensWindowChooser, allInOne: isAllInOne)
        layoutToolbar()
        layoutSelfTimerBar()
    }

    func chooseSelfTimerDelay(_ seconds: Int) {
        guard selfTimerDelay != nil else { return }
        let clamped = max(seconds, 1)
        let changed = clamped != selfTimerDelay
        setSelfTimerDelay(clamped)
        if changed {
            VoiceOver.announce(String(localized: "Self-Timer: \(clamped) seconds", bundle: .module), from: self)
            delegate?.overlayView(self, didChangeSelfTimerDelay: clamped)
        }
    }

    func markSelection(window: Bool, areaOnly: Bool) {
        let locksArea = areaOnly && mode == .area
        if isAllInOne, mode == .area, !locksArea {
            toolbar.select(.auto, highlightingWindow: window)
        } else {
            toolbar.select(mode == .window ? .window : .area)
        }
        if locksArea != toolbar.areaOnly {
            toolbar.markAreaOnly(locksArea)
            updateHelp()
        }
    }

    /// Highlights the window under the pointer on this display, or nil for none; with `followingElements`, the
    /// highlight goes on into its parts where areas snap to them.
    func highlight(_ window: OverlayController.HoveredWindow?, followingElements: Bool = true) {
        let changed = window != highlightedWindow || followingElements != followsElements
        followsElements = followingElements
        if !followingElements, mode == .area { leaveElements() }
        highlightedWindow = window
        if changed {
            withoutAnimation { updateSelectionLayers() }
            if snapsToElements { updateHelp() }
        }
        followElements()
    }

    /// Keeps multi-window selections (All-In-One area-mode Shift-clicks or window-mode cross-display
    /// Shift-clicks) visible and synchronized across every display.
    func setSelectedWindows(_ windows: [WindowTarget]) {
        guard selectedWindows != windows else { return }
        let changesActions = selectedWindows.isEmpty != windows.isEmpty
        selectedWindows = windows
        if !selectedWindows.isEmpty { leaveElements() }
        withoutAnimation {
            if changesActions { updateHintPill() }
            updateSelectionLayers()
        }
        if changesActions { updateHelp() } else { placeShortcuts() }
    }

    /// Shows the screen as it is now instead of as it was frozen, for a recording set up from a frozen All-In-One.
    func showLive() {
        withoutAnimation { backdrop.contents = nil }
    }

    func toolbarChose(_ choice: AllInOneBar.Choice) {
        // Text, scrolling, or recording: what the next area is for.
        if let next = choice.purpose {
            delegate?.overlayView(self, didChooseMode: next)
            return
        }
        switch choice {
        case .auto where isAllInOne:
            delegate?.overlayViewDidRequestAutomaticSelection(self)
        case .area where isAllInOne:
            // All-In-One's Area is a plain capture of an area: whatever the next area was for is let go.
            delegate?.overlayView(self, didChooseMode: .screenshot(nil))
        case .area where mode != .area:
            delegate?.overlayView(self, didSwitchTo: .area)
        case .window:
            if opensWindowChooser {
                delegate?.overlayViewDidRequestWindowPicker(self)
            } else if mode != .window {
                delegate?.overlayView(self, didSwitchTo: .window)
            }
        case .fullscreen:
            delegate?.overlayViewDidRequestDisplayCapture(self)
        case .color:
            delegate?.overlayViewDidRequestColor(self)
        case .measure:
            delegate?.overlayViewDidRequestMeasure(self)
        case .cancel:
            delegate?.overlayViewDidCancel(self)
        default:
            break
        }
    }

    // MARK: - Drawing

    private func buildLayers() {
        guard let root = layer else { return }
        backdrop.frame = bounds
        backdrop.contentsGravity = .resize
        backdrop.magnificationFilter = .nearest

        room.frame = bounds
        room.fillRule = .evenOdd

        transientContent.frame = bounds
        transientContent.masksToBounds = true

        for line in [outline, crosshairOutline] {
            line.lineWidth = Theme.Overlay.borderWidth + 2
            line.fillColor = nil
            line.lineJoin = .round
            line.lineCap = .round
        }
        for line in [border, crosshair] {
            line.strokeColor = .white
            line.lineWidth = Theme.Overlay.borderWidth
            line.fillColor = nil
            line.lineJoin = .round
            line.lineCap = .round
        }
        snapEdges.fillColor = nil
        snapEdges.lineCap = .round
        for line in [lockedOutline, lockedBorder] {
            line.fillColor = nil
            line.lineJoin = .round
            line.lineCap = .round
        }

        buildLoupeLayers()
        layOutGuideLines()
        sizePill.setScale(display.backingScale)
        hintPill.setScale(display.backingScale)
        loupePill.setScale(display.backingScale)
        keyList.setScale(display.backingScale)
        // Over what a frame set up for its next step draws on this view (its views lie over this view's own layers),
        // and over the lens raised there.
        keyList.layer.zPosition = 2
        shortcutPanel.setScale(display.backingScale)
        // Over a frame set up for its next step too, but under the lens raised over it while an edge is dragged.
        shortcutPanel.layer.zPosition = 0.5
        windowPreviewLayer.frame = bounds
        windowPreviewLayer.masksToBounds = true
        occludedWindowOutline.frame = bounds
        occludedWindowShade.frame = bounds
        for sublayer in [backdrop, transientContent, room, windowPreviewLayer, windowTint, outline, border, occludedWindowShade, occludedWindowOutline, snapEdges, lockedOutline, lockedBorder, guideLines, crosshairOutline, crosshair, loupeShadow, loupe, loupeRim, hintPill.layer, sizePill.layer, loupePill.layer, shortcutPanel.layer, keyList.layer] {
            root.addSublayer(sublayer)
        }
        withoutAnimation {
            applyAppearance()
            updateSelectionLayers()
        }
    }

    private func buildLoupeLayers() {
        layoutLoupe()
        loupe.masksToBounds = true
        loupe.backgroundColor = .white
        loupeImage.magnificationFilter = .nearest
        loupeImage.contentsGravity = .resize
        loupeGrid.strokeColor = CGColor(gray: 0, alpha: 0.08)
        loupeGrid.lineWidth = 1 / display.backingScale
        loupeCenter.fillColor = nil
        loupeCenter.lineWidth = 1.5
        loupeCenterOutline.fillColor = nil
        loupeCenterOutline.lineWidth = 3
        loupe.addSublayer(loupeImage)
        loupeRoom.fillRule = .evenOdd
        loupeRoom.strokeColor = .white
        loupeRoom.lineWidth = 1
        loupe.addSublayer(loupeRoom)
        loupe.addSublayer(loupeGrid)
        loupeCross.fillColor = CGColor(gray: 0, alpha: 0.42)
        loupe.addSublayer(loupeCross)
        loupe.addSublayer(loupeCenterOutline)
        loupe.addSublayer(loupeCenter)

        // A soft shadow under the lens and a white rim around it, both outside the masked lens.
        loupeShadow.fillColor = .white
        loupeShadow.shadowOpacity = 0.28
        loupeShadow.shadowRadius = 12
        loupeShadow.shadowOffset = CGSize(width: 0, height: -4)
        loupeRim.strokeColor = .white
        loupeRim.fillColor = nil
    }

    private var usesSquareLens: Bool { captureLoupeStyle == .square && purpose != .color }
    private var loupePixelsAcross: Int {
        usesCenteredPicker ? Theme.Loupe.pixelsAcross : loupeLook.zoom.pixelsAcross(usesSquareLens ? captureLoupeSize : .medium)
    }
    private var loupeDiameter: CGFloat {
        usesCenteredPicker ? captureLoupeSize.diameter : CGFloat(loupePixelsAcross) * loupeLook.zoom.cell
    }

    /// Reused views may switch both size and purpose between sessions; keep every lens layer in sync.
    private func layoutLoupe() {
        let diameter = loupeDiameter
        let lensBounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        loupe.bounds = lensBounds
        let radius = usesSquareLens ? Theme.Loupe.squareRadius : diameter / 2
        loupe.cornerRadius = radius
        loupeImage.frame = lensBounds
        loupeGrid.frame = lensBounds
        loupeGrid.path = Self.gridPath(size: diameter, cells: loupePixelsAcross)
        loupeGrid.isHidden = usesCenteredPicker || usesSquareLens || !loupeLook.showsLines
        loupeCross.path = Self.lensCrossPath(size: diameter, cells: loupePixelsAcross)
        loupeCross.isHidden = !usesSquareLens || !loupeLook.showsLines || magnifierHeld
        loupeRoom.frame = lensBounds
        loupeRoom.isHidden = !magnifierHeld
        // The cross leaves its middle clear to mark the target; without it the cell is outlined, as in the round lens.
        loupeCenter.opacity = loupeCross.isHidden && !magnifierHeld ? 1 : 0
        loupeCenterOutline.opacity = loupeCenter.opacity
        loupeCenter.frame = lensBounds
        loupeCenterOutline.frame = lensBounds
        showsEdgeReticle = false
        layoutLoupeReticle()
        loupeShadow.bounds = lensBounds
        loupeShadow.path = CGPath(roundedRect: lensBounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        loupeShadow.shadowPath = loupeShadow.path
        loupeRim.bounds = lensBounds
        let rim = loupeLook.border.width / 2
        loupeRim.lineWidth = loupeLook.border.width
        loupeRim.path = CGPath(
            roundedRect: lensBounds.insetBy(dx: -rim, dy: -rim), cornerWidth: radius + rim, cornerHeight: radius + rim, transform: nil
        )
    }

    private func setEdgeReticle(visible: Bool) {
        guard showsEdgeReticle != visible else { return }
        showsEdgeReticle = visible
        layoutLoupeReticle()
    }

    private func layoutLoupeReticle() {
        let center = loupeDiameter / 2
        let cell = loupeDiameter / CGFloat(loupePixelsAcross)
        let gap = cell / 2
        let path: CGPath
        if showsEdgeReticle {
            // Leave the sampled pixel clear while the four arms mark its center.
            let end = 2.25 * cell
            let reticle = CGMutablePath()
            reticle.addLines(between: [CGPoint(x: center - end, y: center), CGPoint(x: center - gap, y: center)])
            reticle.addLines(between: [CGPoint(x: center + gap, y: center), CGPoint(x: center + end, y: center)])
            reticle.addLines(between: [CGPoint(x: center, y: center - end), CGPoint(x: center, y: center - gap)])
            reticle.addLines(between: [CGPoint(x: center, y: center + gap), CGPoint(x: center, y: center + end)])
            path = reticle
        } else {
            let cellFrame = CGRect(x: center - gap, y: center - gap, width: cell, height: cell)
            path = CGPath(roundedRect: cellFrame, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        }
        loupeCenter.path = path
        loupeCenterOutline.path = path
    }

    private func applyAppearance() {
        let dimming = increasedContrast ? Theme.Overlay.dimmingIncreasedContrast : Theme.Overlay.dimming
        room.fillColor = CGColor(gray: 0, alpha: dimming)
        loupeRoom.fillColor = room.fillColor
        let outlineOpacity = increasedContrast ? Theme.Overlay.outlineOpacityIncreasedContrast : Theme.Overlay.outlineOpacity
        outline.strokeColor = CGColor(gray: 0, alpha: outlineOpacity)
        crosshairOutline.strokeColor = CGColor(gray: 0, alpha: outlineOpacity)
        // Let the original screen show through the centered preview, with an opaque reticle.
        // Both white backing discs must go as well, or lowering image opacity reveals only white.
        let translucentPicker = usesCenteredPicker && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        loupeImage.opacity = translucentPicker ? 0.75 : 1
        loupe.backgroundColor = translucentPicker ? .clear : .white
        loupeShadow.fillColor = translucentPicker ? .clear : .white
        loupeShadow.shadowOpacity = translucentPicker ? 0 : loupeLook.border.shadowOpacity
        updateLoupeCenter(for: pointer.flatMap { color(at: global($0)) })
        let isDark = effectiveAppearance.isDark
        sizePill.applyAppearance(dark: isDark, contrast: increasedContrast)
        hintPill.applyAppearance(dark: isDark, contrast: increasedContrast)
        loupePill.applyAppearance(dark: isDark, contrast: increasedContrast)
        keyList.applyAppearance(dark: isDark, contrast: increasedContrast)
        shortcutPanel.applyAppearance(
            dark: isDark, contrast: increasedContrast, opaque: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
        for badge in lockedBadges { badge.applyAppearance(dark: isDark, contrast: increasedContrast) }
        // Text: the selection reads as selected text (the system's selection color, lightly filled,
        // edged in the accent), over an undimmed screen. Screenshot: a white edge over a soft outline.
        let text = purpose == .text
        let accent = Theme.cgColor(.controlAccentColor, for: effectiveAppearance)
        measure?.applyAppearance(dark: isDark, contrast: increasedContrast, accent: accent)
        border.lineWidth = text ? Self.textSelectionEdge(increasedContrast: increasedContrast) : Theme.Overlay.borderWidth
        border.strokeColor = text ? accent : .white
        occludedWindowOutline.fillColor = nil
        occludedWindowOutline.strokeColor = CGColor(gray: 1, alpha: increasedContrast ? 0.8 : 0.62)
        occludedWindowOutline.lineWidth = Theme.Overlay.borderWidth
        occludedWindowOutline.lineDashPattern = [4, 3]
        occludedWindowShade.fillColor = nil
        occludedWindowShade.strokeColor = CGColor(gray: 0, alpha: outlineOpacity)
        occludedWindowShade.lineWidth = Theme.Overlay.borderWidth + 2
        occludedWindowShade.lineDashPattern = [4, 3]
        // Resolved for this appearance before the alpha is applied: applying it first fixes the
        // dynamic color to its light value.
        border.fillColor = text
            ? Theme.cgColor(.selectedTextBackgroundColor, for: effectiveAppearance).copy(alpha: isDark ? 0.45 : 0.35)
            : nil
        windowTint.fillColor = accent.copy(alpha: increasedContrast ? 0.5 : 0.35)
        // An edge that snapped is the accent and a half point heavier than the others (a point heavier on the
        // text selection's thin edge), so it reads without the color.
        snapEdges.strokeColor = accent
        snapEdges.lineWidth = border.lineWidth + (text ? 1 : 0.5)
        // Locked windows in multi-select wear an accent outline over a white contrast stroke so they stand
        // clearly apart from the hovered window.
        lockedOutline.strokeColor = CGColor(gray: 1, alpha: increasedContrast ? 1 : 0.85)
        lockedOutline.lineWidth = increasedContrast ? 5.5 : 4.5
        lockedBorder.strokeColor = accent
        lockedBorder.lineWidth = increasedContrast ? 3 : 2.5
    }

    /// The actual-size lens, when Settings choose it for screenshots and Annotate Area: its center cell is the target,
    /// in place of the crosshair, until the first press. Pick Color and the live recording/scrolling selectors keep the
    /// magnified lens.
    private var usesCenteredPicker: Bool { captureLoupeStyle == .actualSize && purpose.takesPicture }

    /// Choose against the sampled screen pixel, independent of the app's Light/Dark appearance.
    /// The opposite outline keeps the target legible when its neighboring pixels differ sharply.
    private func updateLoupeCenter(for color: ScreenColor?) {
        let picking = showsEdgeReticle || usesCenteredPicker || purpose == .color
        let lightStroke = color.map {
            $0.wcagContrast(with: Self.reticleWhite) >= $0.wcagContrast(with: Self.reticleBlack)
        } ?? true
        loupeCenter.strokeColor = picking
            ? (lightStroke ? .white : .black)
            : Theme.cgColor(.controlAccentColor, for: effectiveAppearance)
        let outlineOpacity = increasedContrast ? Theme.Overlay.outlineOpacityIncreasedContrast : Theme.Overlay.outlineOpacity
        loupeCenterOutline.strokeColor = CGColor(gray: lightStroke ? 0 : 1, alpha: outlineOpacity)
        loupeCenterOutline.isHidden = !picking
    }

    private func pointerHits(_ target: WindowTarget, at point: CGPoint) -> Bool {
        delegate?.pointerHitsWindow(target, at: point) ?? target.frame.contains(point)
    }

    private func updateWindowPointer(_ point: CGPoint?, hadPointer: Bool) {
        let hovered = point.flatMap { point in windows.first { pointerHits($0, at: global(point)) } }
        if hovered != hoveredWindow || (hadPointer != (point != nil) && !selectedWindows.isEmpty) {
            hoveredWindow = hovered
            updateSelectionLayers()
        } else if let point, !elementChain.isEmpty {
            // Out of the part the wheel went into (or, at the window, out of the smallest part read), the parts
            // read are for somewhere else: back to the window, read again on the next turn in.
            let here = global(point)
            let held = pickedElement?.frame ?? elementChain[0].frame
            if !held.contains(here) {
                leaveElements()
                updateSelectionLayers()
            }
        }
    }

    private func updatePointer(_ point: CGPoint?) {
        let hadPointer = pointer != nil
        if mode == .window || steppedElements, elementLookup != nil, point != pointer { cancelElementLookup() }
        pointer = point
        // The panel goes where the pointer is, and keeps out of its way and the magnifier's; C takes a color only with
        // the pointer here, so its coming and going changes the keys too.
        defer { hadPointer == (point != nil) ? placeShortcuts() : refreshShortcuts() }
        updateGuideLines()
        updateHintPill()
        let pointerLayers: [CALayer] = [crosshair, crosshairOutline, loupeShadow, loupe, loupeRim, loupePill.layer]
        if let point, wantsSystemCursor(at: global(point)) {
            pointerLayers.forEach { $0.isHidden = true }
            if hoveredWindow != nil {
                hoveredWindow = nil
                updateSelectionLayers()
            }
            measure?.movePointer(to: nil)
            return
        }
        if mode == .window {
            updateWindowPointer(point, hadPointer: hadPointer)
            pointerLayers.forEach { $0.isHidden = true }
            return
        }
        guard let point, purpose != .text else {
            if purpose == .color { setAccessibilityValue(nil) }
            pointerLayers.forEach { $0.isHidden = true }
            measure?.movePointer(to: nil)
            return
        }
        let native = showsSystemCrosshair
        if !native {
            let path = Self.crosshairPath(at: point)
            crosshair.path = path
            crosshairOutline.path = path
        }
        crosshair.isHidden = native
        crosshairOutline.isHidden = native
        if purpose == .measure {
            // The ruler reads the screen itself; no magnifier. Its lines cross at the pointer, so the drawn
            // crosshair shows only while they do not: before the pixels are in, or while a box is up.
            for layer in [loupe, loupeRim, loupeShadow, loupePill.layer] { layer.isHidden = true }
            measure?.movePointer(to: point)
            updateMeasureCrosshair()
            return
        }

        updateSelectionLoupe(at: point)
    }

    private var hidesSelectionLoupe: Bool {
        if isAnnotating { return true }
        if magnifierHeld { return false }
        if usesCenteredPicker { return hasStartedAreaSelection }
        return purpose.showsSystemCrosshair(with: captureLoupeStyle)
    }

    private func updateSelectionLoupe(at point: CGPoint) {
        if hidesSelectionLoupe {
            for layer in [loupeShadow, loupe, loupeRim, loupePill.layer] { layer.isHidden = true }
            return
        }

        let isCentered = usesCenteredPicker || magnifierHeld || loupeLook.position == .centered
        let center = isCentered ? point : magnifiedLensCenter(for: point)
        for layer in [loupe, loupeRim, loupeShadow] { layer.position = center }

        let pixel = pixelCoordinate(at: point)
        if let frame = capturedFrame {
            positionLensImage(in: frame, at: point, pixel: pixel)
            if isCentered && !magnifierHeld {
                crosshair.isHidden = true
                crosshairOutline.isHidden = true
            }
        }
        for layer in [loupe, loupeRim, loupeShadow] { layer.isHidden = capturedFrame == nil }
        updateLoupeReading(at: point, pixel: pixel, center: center)
    }

    private func positionLensImage(in frame: CapturedFrame, at point: CGPoint, pixel: (x: Int, y: Int)) {
        if usesCenteredPicker {
            // The actual-size lens matches the backdrop even when clipped by the display edge.
            let diameter = loupeDiameter
            loupeImage.contentsRect = CGRect(
                x: (point.x - diameter / 2) / bounds.width, y: (point.y - diameter / 2) / bounds.height,
                width: diameter / bounds.width, height: diameter / bounds.height
            )
        } else if magnifierHeld {
            magnifyEdge(at: point)
        } else {
            loupeImage.contentsRect = contentsRect(around: pixel, in: frame.image)
        }
    }

    private func updateLoupeReading(at point: CGPoint, pixel: (x: Int, y: Int), center: CGPoint) {
        loupePill.layer.isHidden = !loupeLook.showsReading || magnifierHeld
        // The centered reticle adapts to the sampled color even when its label is off.
        guard !loupePill.layer.isHidden || usesCenteredPicker else { return }
        let color = capturedFrame?.color(atPixel: pixel.x, pixel.y)
        updateLoupeCenter(for: color)
        guard !loupePill.layer.isHidden else { return }
        loupePill.swatch = color?.cgColor
        let value = color.map { $0.string(in: colorFormat) }
        loupePill.text = value.map { "\(pixel.x), \(pixel.y)   \($0)" } ?? "\(pixel.x), \(pixel.y)"
        if purpose == .color { setAccessibilityValue(value) }
        positionLoupeReading(at: point, lensCenter: loupe.isHidden ? nil : center)
    }

    /// The edge between captured pixels nearest `point`, where a drag puts the selection's own, in the middle of the lens.
    private func magnifyEdge(at point: CGPoint) {
        let scale = display.pixelsPerPoint
        let edge = CGPoint(x: (point.x * scale).rounded() / scale, y: (point.y * scale).rounded() / scale)
        let side = CGFloat(loupePixelsAcross) / scale
        loupeImage.contentsRect = CGRect(
            x: (edge.x - side / 2) / bounds.width, y: (edge.y - side / 2) / bounds.height,
            width: side / bounds.width, height: side / bounds.height
        )
        loupeEdge = edge
        updateLoupeRoom()
    }

    /// Where the lens Z brings is, for what makes way for it.
    var magnifierFrame: CGRect? {
        guard magnifierHeld, let pointer else { return nil }
        return CGRect(x: pointer.x, y: pointer.y, width: 0, height: 0).insetBy(dx: -loupeDiameter / 2, dy: -loupeDiameter / 2)
    }

    func updateLoupeRoom() {
        guard magnifierHeld, let loupeEdge else { return }
        let zoom = loupeDiameter * display.pixelsPerPoint / CGFloat(loupePixelsAcross)
        var transform = CGAffineTransform(translationX: loupeDiameter / 2, y: loupeDiameter / 2)
            .scaledBy(x: zoom, y: zoom).translatedBy(x: -loupeEdge.x, y: -loupeEdge.y)
        loupeRoom.path = room.path?.copy(using: &transform)
    }

    private func positionLoupeReading(at point: CGPoint, lensCenter: CGPoint?) {
        let pillSize = loupePill.layer.bounds.size
        var pillOrigin: CGPoint
        if let center = lensCenter {
            let distance = loupeDiameter / 2 + 8
            pillOrigin = CGPoint(x: center.x - pillSize.width / 2, y: center.y - distance - pillSize.height)
            if center.y > point.y || pillOrigin.y < bounds.minY + 6 {
                pillOrigin.y = center.y + distance
            }
        } else {
            let offset = Theme.Loupe.offset
            pillOrigin = CGPoint(x: point.x + offset, y: point.y - offset - pillSize.height)
        }
        pillOrigin.x = min(max(pillOrigin.x, bounds.minX + 6), max(bounds.minX + 6, bounds.maxX - pillSize.width - 6))
        pillOrigin.y = min(max(pillOrigin.y, bounds.minY + 6), max(bounds.minY + 6, bounds.maxY - pillSize.height - 6))
        loupePill.layer.frame.origin = pillOrigin
    }

    private func layoutToolbar() {
        let size = toolbar.fittingSize
        toolbar.frame = CGRect(x: (bounds.width - size.width) / 2, y: 40, width: size.width, height: size.height)
    }

    private func layoutSelfTimerBar() {
        let size = selfTimerBar.fittingSize
        let y: CGFloat = !toolbar.isHidden ? toolbar.frame.maxY + 10 : 40
        let x = ((bounds.width - size.width) / 2).rounded()
        selfTimerBar.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The captured pixel under a point, counted from the display's top-left corner.
    func pixelCoordinate(at point: CGPoint) -> (x: Int, y: Int) {
        let scale = display.pixelsPerPoint
        let x = Int((point.x * scale).rounded(.down))
        let y = Int(((bounds.height - point.y) * scale).rounded(.down))
        let maxX = Int(display.pixelSize.width) - 1, maxY = Int(display.pixelSize.height) - 1
        return (min(max(x, 0), maxX), min(max(y, 0), maxY))
    }

    /// The part of the frame the magnifier shows: `pixelsAcross` pixels centered on `pixel`. Layer
    /// contents are addressed bottom-up, so the row is flipped.
    private func contentsRect(around pixel: (x: Int, y: Int), in image: CGImage) -> CGRect {
        let across = CGFloat(loupePixelsAcross)
        let half = (across - 1) / 2
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let left = CGFloat(pixel.x) - half
        let bottom = height - CGFloat(pixel.y) - 1 - half
        return CGRect(x: left / width, y: bottom / height, width: across / width, height: across / height)
    }

    /// A small crosshair with a gap at the center so the target pixel stays visible.
    private static func crosshairPath(at point: CGPoint) -> CGPath {
        let path = CGMutablePath()
        let gap: CGFloat = 4, arm: CGFloat = 13
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
            path.addLines(between: [
                CGPoint(x: point.x + dx * gap, y: point.y + dy * gap),
                CGPoint(x: point.x + dx * arm, y: point.y + dy * arm),
            ])
        }
        return path
    }

    /// A bar a pixel wide each way across the lens, but for the pixel in the middle.
    private static func lensCrossPath(size: CGFloat, cells: Int) -> CGPath {
        let path = CGMutablePath()
        let cell = size / CGFloat(cells)
        let arm = (size - cell) / 2
        for start in [0, arm + cell] {
            path.addRect(CGRect(x: start, y: arm, width: arm, height: cell))
            path.addRect(CGRect(x: arm, y: start, width: cell, height: arm))
        }
        return path
    }

    /// Four lines out from the pointer's own crosshair, each dark over a light edge, to read on anything.
    private func layOutGuideLines() {
        let pixel = 1 / display.backingScale
        let gap: CGFloat = 14
        let center = CGPoint(x: bounds.width, y: bounds.height)
        guideLines.bounds = CGRect(x: 0, y: 0, width: 2 * bounds.width, height: 2 * bounds.height)
        for (gray, alpha, width) in [(1.0, 0.45, 3 * pixel), (0.0, 0.65, pixel)] {
            let lines = [
                CGRect(x: 0, y: center.y - width / 2, width: center.x - gap, height: width),
                CGRect(x: center.x + gap, y: center.y - width / 2, width: center.x - gap, height: width),
                CGRect(x: center.x - width / 2, y: 0, width: width, height: center.y - gap),
                CGRect(x: center.x - width / 2, y: center.y + gap, width: width, height: center.y - gap),
            ]
            for frame in lines {
                let line = CALayer()
                line.frame = frame
                line.backgroundColor = CGColor(gray: gray, alpha: alpha)
                guideLines.addSublayer(line)
            }
        }
        guideLines.isHidden = true
    }

    private func updateGuideLines() {
        let asked = guideLinesShow == .always || guideLinesShow == .whileCommandHeld && commandHeld
        guard asked, let pointer, mode == .area, !isAnnotating, purpose.showsGuideLines, !wantsSystemCursor(at: global(pointer)) else {
            guideLines.isHidden = true
            return
        }
        // Through the middle of the pixel under the pointer.
        let scale = display.backingScale
        guideLines.position = CGPoint(x: (floor(pointer.x * scale) + 0.5) / scale, y: (floor(pointer.y * scale) + 0.5) / scale)
        guideLines.isHidden = false
    }

    private static func gridPath(size: CGFloat, cells: Int) -> CGPath {
        let path = CGMutablePath()
        let step = size / CGFloat(cells)
        for index in 1..<cells {
            let offset = CGFloat(index) * step
            path.addLines(between: [CGPoint(x: offset, y: 0), CGPoint(x: offset, y: size)])
            path.addLines(between: [CGPoint(x: 0, y: offset), CGPoint(x: size, y: offset)])
        }
        return path
    }

    // MARK: - Coordinates

    func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - display.frame.minX, y: point.y - display.frame.minY)
    }

    func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    }

    private func clearTransientContent() {
        transientContent.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    func global(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + display.frame.minX, y: point.y + display.frame.minY)
    }
}

@MainActor
func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}
