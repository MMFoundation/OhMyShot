import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// The measurements pinned from Measure (P, or its menu), kept over the live screen until they are cleared: each drawn
/// once, as the ruler drew it, in a window over the display it was measured on that clicks go through. Measure draws them
/// over its frozen screen too, so they stay in view while more are pinned.
///
/// One window a display holds all of that display's measurements, however many: a measurement's lines run out to the
/// nearest edges, and its readings keep inside the display, as the ruler drew them, so they are drawn in the display's
/// own points. The windows sit as pins do (`PinnedWindow`), but are never in a capture, even when pins are: a later
/// Measure's frozen screen would hold them, and its lines would stop at the pinned ones.
public final class PinnedMeasurements {
    /// Each display's measurements, oldest first, with the display as it was when they were pinned.
    private var pinned: [CGDirectDisplayID: (display: DisplayInfo, marks: [RulerMarks])] = [:]
    private var panels: [CGDirectDisplayID: PinnedMeasurementPanel] = [:]
    private let presentsWindows: Bool

    /// - Parameter presentsWindows: false in tests, which make the windows but never show them.
    public init(presentsWindows: Bool = true) {
        self.presentsWindows = presentsWindows
    }

    public var isEmpty: Bool { pinned.isEmpty }

    /// How many measurements are pinned, on every display.
    public var count: Int { pinned.values.reduce(0) { $0 + $1.marks.count } }

    /// Whether Measure's shortcut clears these rather than measure: while any are pinned and no overlay is up, or on its
    /// way. Pressed once more, it measures.
    public func clearsOnShortcut(overlayIsUp: Bool) -> Bool {
        !isEmpty && !overlayIsUp
    }

    /// The measurements pinned on `display`, oldest first.
    func marks(on display: CGDirectDisplayID) -> [RulerMarks] {
        pinned[display]?.marks ?? []
    }

    /// Pins `marks`, as the ruler drew them on `display`; one pinned there already stays as it is.
    func pin(_ marks: RulerMarks, on display: DisplayInfo) {
        var held = self.marks(on: display.id)
        guard !held.contains(marks) else { return }
        held.append(marks)
        pinned[display.id] = (display, held)
        let panel = panels[display.id] ?? PinnedMeasurementPanel(display: display)
        panels[display.id] = panel
        panel.show(held)
        if presentsWindows { panel.orderFrontRegardless() }
    }

    /// Takes every pinned measurement off the screen.
    public func clear() {
        guard !pinned.isEmpty else { return }
        pinned.removeAll()
        for panel in panels.values { panel.close() }
        panels.removeAll()
    }

    /// The displays changed. One that is gone, or no longer the size or scale it was, takes its measurements with it, since
    /// what they measured has moved; one that only moved keeps them, and its window goes with it.
    public func displaysChanged(to displays: [DisplayInfo]) {
        for (id, held) in pinned {
            if let display = displays.first(where: { $0.id == id }), display.frame.size == held.display.frame.size,
               display.pixelSize == held.display.pixelSize, display.backingScale == held.display.backingScale {
                pinned[id] = (display, held.marks)
                panels[id]?.place(on: display)
            } else {
                pinned[id] = nil
                panels.removeValue(forKey: id)?.close()
            }
        }
    }

    /// Each display's window, for tests.
    var debugPanels: [CGDirectDisplayID: PinnedMeasurementPanel] { panels }
}

/// The window over one display that its pinned measurements are drawn in: clear, with clicks going through it to what is
/// under it.
final class PinnedMeasurementPanel: NSPanel {
    private let canvas: PinnedMeasurementCanvas

    init(display: DisplayInfo) {
        canvas = PinnedMeasurementCanvas(display: display)
        super.init(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        PinnedWindow.configure(self, coversDisplay: true)
        hasShadow = false
        ignoresMouseEvents = true
        contentView = canvas
        place(on: display)
        setAccessibilityLabel(String(localized: "Pinned Measurements", bundle: .module))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// What is drawn, oldest first.
    var marks: [RulerMarks] { canvas.pinned.marks }

    func show(_ marks: [RulerMarks]) {
        canvas.pinned.show(marks)
    }

    /// Covers `display`, where it is now.
    func place(on display: DisplayInfo) {
        setFrame(display.frame, display: false)
    }
}

/// The pinned measurements' layers, in the display's points (y up), as Measure's overlay has them; in the light or dark
/// and the accent the system has now, and heavier under Increase Contrast.
private final class PinnedMeasurementCanvas: NSView {
    let pinned: PinnedRulerLayer
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(display: DisplayInfo) {
        pinned = PinnedRulerLayer(size: display.frame.size, backingScale: display.backingScale)
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        wantsLayer = true
        layer?.addSublayer(pinned.layer)
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        guard window != nil else { return }
        let redraw: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (workspace, workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main, using: redraw)),
            (.default, NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main, using: redraw)),
        ]
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        pinned.applyAppearance(
            dark: effectiveAppearance.isDark, contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            accent: Theme.cgColor(.controlAccentColor, for: effectiveAppearance)
        )
    }
}
