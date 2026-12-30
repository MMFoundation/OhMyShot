import AppKit
import OMSCore
import OMSDesign

/// What the overlay shows once something to record is chosen, before recording starts: the choice framed
/// on the dimmed screen, as in-place annotation frames its selection, with the recording bar under it.
///
/// An area keeps its frame's corners and can still be moved and resized; a window or the whole display is
/// framed as it is. A drag outside the frame chooses a new area. Return records, Escape cancels.
///
/// Flipped: points from the display's top-left corner, as the frame's drawing expects.
final class RecordingSetupView: AreaSetupView<RecordingBar> {
    /// What is chosen changed: the choices on the bar, or the area once an adjustment ends.
    var onChange: ((RecordingTarget, RecordingChoices) -> Void)?
    var onRecord: ((RecordingTarget, RecordingChoices) -> Void)?

    private(set) var target: RecordingTarget
    private(set) var choices: RecordingChoices
    /// Compact on-demand pixel size editor opened with Tab while adjusting a recording area.
    private let sizeCapsule = RecordingSizeCapsule()

    init(display: DisplayInfo, target: RecordingTarget, choices: RecordingChoices) {
        self.target = target
        self.choices = choices
        let isWindow: Bool = if case .window = target { true } else { false }
        let showsResolution = Self.showsResolution(for: target, display: display)
        let nativePixels = Self.nativePixelSize(for: target, display: display)
        super.init(
            display: display,
            bar: RecordingBar(choices: choices, recordsWindow: isWindow, showsResolution: showsResolution, sourcePixelSize: nativePixels)
        )
        bar.onChoiceChange { [weak self] change in self?.change(change) }
        bar.onRecord = { [weak self] in self?.record() }
        bar.onCancel = { [weak self] in self?.onCancel?() }
        sizeCapsule.isHidden = true
        sizeCapsule.sizeFields.onSize = { [weak self] width, height in self?.type(width: width, height: height) }
        sizeCapsule.sizeFields.onDone = { [weak self] in self?.dismissSizeCapsule() }
        addSubview(sizeCapsule)
        setAccessibilityLabel(String(localized: "Recording area", bundle: .module))
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Says what to do next, and what is chosen to begin with.
    override func begin() {
        onChange?(target, choices)
        VoiceOver.announce(startHelp, from: self)
    }

    private var startHelp: String {
        String(localized: "Press Return to start recording, or Escape to cancel.", bundle: .module)
    }

    override func accessibilityHelp() -> String? {
        guard adjustableArea != nil else { return startHelp }
        return String(localized: "Press Return to start recording. The arrow keys move the area; with Option they resize it. Tab edits its size in pixels. Press Escape to cancel.", bundle: .module)
    }

    /// An area can be moved and resized; a window or the whole display is framed as it is.
    override var adjustableArea: CGRect? {
        if case .area(let rect) = target { rect } else { nil }
    }

    override var frameRect: CGRect {
        switch target {
        case .area(let rect): AreaFrame.local(rect, on: display)
        case .window(let window): AreaFrame.local(window.frame, on: display).intersection(bounds)
        case .display: bounds
        }
    }

    override func areaAdjusted(_ area: CGRect) {
        target = .area(area)
        update()
    }

    override func adjustmentRestoration() -> () -> Void {
        guard adjustableArea == nil else { return super.adjustmentRestoration() }
        return { [weak self, target] in
            guard let self, self.target != target else { return }
            self.target = target
            update()
            onChange?(target, choices)
        }
    }

    override func primaryAction() {
        record()
    }

    override func adjustmentEnded() {
        onChange?(target, choices)
    }

    /// Return records; Tab types the size and the arrows move it while what is chosen is an area.
    override var frameShortcutRows: [ShortcutPanel.Row] {
        [ShortcutPanel.Row(key: KeyCap.returnKey, label: String(localized: "Start recording", bundle: .module))]
            + fitShortcut + (adjustableArea != nil ? sizeShortcut : []) + moveShortcut + closingShortcuts
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if !sizeCapsule.isHidden {
            let local = convert(point, from: superview)
            if let hit = sizeCapsule.hitTest(local) { return hit }
        }
        return super.hitTest(point)
    }

    override func mouseMoved(with event: NSEvent) {
        if !sizeCapsule.isHidden, sizeCapsule.frame.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.iBeam.set()
            return
        }
        super.mouseMoved(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if !sizeCapsule.isHidden, sizeCapsule.frame.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.iBeam.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if !sizeCapsule.isHidden { dismissSizeCapsule() }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if answersKeyList(event) { return }
        if event.keyCode == 48, adjustableArea != nil, !(window?.firstResponder is NSText) {
            showSizeCapsule()
            return
        }
        if event.keyCode == 53, !sizeCapsule.isHidden {
            dismissSizeCapsule()
            return
        }
        super.keyDown(with: event)
    }

    private static func showsResolution(for target: RecordingTarget, display: DisplayInfo) -> Bool {
        switch target {
        case .window, .display:
            return true
        case .area(let rect):
            return rect.insetBy(dx: 0.5, dy: 0.5).contains(display.frame.insetBy(dx: 1, dy: 1))
        }
    }

    private static func nativePixelSize(for target: RecordingTarget, display: DisplayInfo) -> CGSize {
        let size: CGSize = switch target {
        case .area(let rect): rect.size
        case .window(let window): window.frame.size
        case .display: display.frame.size
        }
        let scale = display.pixelsPerPoint
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        return CGSize(width: max(2, width - width % 2), height: max(2, height - height % 2))
    }

    /// The size the recording will have, in pixels: what the stream records, made even (including any resolution cap
    /// chosen for a window or full display).
    private var pixelSize: CGSize {
        let native = Self.nativePixelSize(for: target, display: display)
        guard Self.showsResolution(for: target, display: display) else { return native }
        let resolved = choices.resolution.resolvedSize(sourceWidth: Int(native.width), sourceHeight: Int(native.height))
        return CGSize(width: resolved.width, height: resolved.height)
    }

    private var pixelReading: String {
        "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
    }

    private var selectedWindow: WindowTarget? {
        guard case .window(let window) = target else { return nil }
        return window
    }

    private func update() {
        let window = selectedWindow
        let showsResolution = Self.showsResolution(for: target, display: display)
        let native = Self.nativePixelSize(for: target, display: display)
        bar.update(choices, recordsWindow: window != nil, showsResolution: showsResolution, sourcePixelSize: native)
        chrome.selection = frameRect
        chrome.selectionPath = window.flatMap { OverlayView.windowPath($0.frame, radius: $0.cornerRadius, on: display, flipped: true) }
        chrome.showsHandles = adjustableArea != nil
        if let window, !window.ownerName.isEmpty {
            chrome.reading = "\(window.ownerName)  ·  \(pixelReading)"
        } else {
            chrome.reading = pixelReading
        }
        if !sizeCapsule.isHidden { sizeCapsule.sizeFields.show(pixelSize) }
        placeBar()
        setAccessibilityValue(pixelReading)
    }

    override func placeBar() {
        super.placeBar()
        if adjustment != nil || adjustableArea == nil {
            sizeCapsule.isHidden = true
        } else if !sizeCapsule.isHidden {
            let size = sizeCapsule.fittingSize
            let room = bounds.insetBy(dx: 8, dy: 8)
            var origin = CGPoint(x: bar.frame.midX - size.width / 2, y: bar.frame.minY - size.height - 8)
            if origin.y < room.minY { origin.y = bar.frame.maxY + 8 }
            origin.x = min(max(origin.x, room.minX), max(room.minX, room.maxX - size.width))
            origin.y = min(max(origin.y, room.minY), max(room.minY, room.maxY - size.height))
            sizeCapsule.frame = CGRect(origin: origin, size: size).integral
            chrome.avoiding = bar.frame.union(sizeCapsule.frame)
        }
    }

    private func showSizeCapsule() {
        sizeCapsule.sizeFields.show(pixelSize)
        sizeCapsule.isHidden = false
        placeBar()
        sizeCapsule.sizeFields.focusWidth()
    }

    private func dismissSizeCapsule() {
        let shouldRestoreFocus = window?.firstResponder is NSText || (window?.firstResponder as? NSView)?.isDescendant(of: sizeCapsule) == true
        sizeCapsule.isHidden = true
        if shouldRestoreFocus { window?.makeFirstResponder(self) }
        placeBar()
    }

    private func type(width: Int?, height: Int?) {
        guard case .area(let rect) = target else { return }
        if setArea(typedArea(rect, width: width, height: height, keeping: nil)) {
            adjustmentEnded()
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    /// Whether the on-demand pixel size editor is currently open, for tests.
    var isEditingSize: Bool { !sizeCapsule.isHidden }

    // MARK: Choices

    private func change(_ change: RecordingChoices.Change) {
        let previous = choices
        choices.apply(change)
        switch change {
        case .output:
            guard choices.output != previous.output else { return }
            bar.update(choices)
            placeBar()
        case .resolution, .targetSize:
            guard choices != previous else { return }
            update()
        case .cursorCamera:
            update()
        case .toggle, .camera, .cameraStyle, .microphone:
            bar.update(choices)
        }
        onChange?(target, choices)
    }

    private func record() {
        if !sizeCapsule.isHidden { dismissSizeCapsule() }
        bar.stopLevelMonitoring()
        // A display chosen as an area that covers it whole is the display.
        if case .area(let rect) = target, rect.insetBy(dx: 0.5, dy: 0.5).contains(display.frame.insetBy(dx: 1, dy: 1)) {
            target = .display
        }
        onRecord?(target, choices)
    }

    #if DEBUG
    /// Presses Record as Return would, for scripted checks.
    func debugRecord() {
        record()
    }

    /// Turns a choice on or off as its chip would, for scripted checks.
    func debugToggle(_ toggle: RecordingBar.Toggle) {
        change(.toggle(toggle))
    }

    /// Chooses Video or GIF as its chip would, for scripted checks.
    func debugChoose(_ output: RecordingOutput) {
        change(.output(output))
    }
    #endif
}

/// Compact capsule holding `AreaSizeFields`, shown above the recording bar on demand when Tab is pressed.
private final class RecordingSizeCapsule: CapsuleBar {
    let sizeFields = AreaSizeFields()

    override init() {
        super.init()
        addView(sizeFields)
        setAccessibilityLabel(String(localized: "Recording area size", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
