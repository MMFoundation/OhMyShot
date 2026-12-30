import AppKit
import CoreGraphics
import OMSCore
import QuartzCore

/// A separate preview. The screen filter excludes this app; the video uses only finalized cues.
@MainActor
public final class RecordingCaptionsPanel: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let canvas: CaptionCanvas
    private let region: CGRect
    private var style: RecordingCaptionSettings
    private var lease: ActiveResources.Lease?
    private var positioning = false
    public var onPlacement: ((CGRect) -> Void)?

    public init(style: RecordingCaptionSettings, region: CGRect) {
        let initial = style.sized(for: region)
        self.style = initial
        self.region = region
        let frame = initial.frame(in: region)
        let size = CGSize(width: max(156, frame.width), height: max(48, frame.height))
        let bounds = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                        backing: .buffered, defer: false)
        canvas = CaptionCanvas(frame: CGRect(origin: .zero, size: size))
        super.init()
        panel.identifier = NSUserInterfaceItemIdentifier("OhMyShot.LiveCaptions")
        panel.title = String(localized: "Live Captions", bundle: .module)
        panel.contentView = canvas
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.isMovableByWindowBackground = true
        panel.worksWhenModal = true
        panel.minSize = CGSize(width: 156, height: 48)
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.delegate = self
        canvas.style = style
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.staticText)
        canvas.setAccessibilityLabel(panel.title)
        canvas.setAccessibilityHelp(String(localized: "Drag the captions to move them. Drag a corner to resize.", bundle: .module))
    }

    public func apply(_ options: RecordingCaptionSettings) {
        let previous = style.placement
        style = options.sized(for: region)
        canvas.style = style
        canvas.needsDisplay = true
        guard previous != style.placement else { return }
        positioning = true
        defer { positioning = false }
        panel.setFrame(style.frame(in: region), display: true)
    }

    public func show(_ text: String) {
        guard !text.isEmpty else { return hide() }
        if lease == nil { lease = ActiveResources.shared.acquire(.window) }
        canvas.text = text
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    public func hide() {
        panel.orderOut(nil)
        canvas.text = ""
        lease = nil
    }

    public func close() {
        hide()
        panel.delegate = nil
        onPlacement = nil
        panel.close()
    }

    public func windowDidMove(_ notification: Notification) { moved() }
    public func windowDidResize(_ notification: Notification) { moved() }

    private func moved() {
        guard panel.isVisible, !positioning else { return }
        style.place(panel.frame, in: region)
        onPlacement?(style.box)
    }

    #if DEBUG
    var previewWindow: NSPanel { panel }
    #endif
}

private final class CaptionCanvas: NSView {
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            setAccessibilityValue(text)
            needsDisplay = true
        }
    }
    var style = RecordingCaptionSettings()
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? 1
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard !text.isEmpty, let image = RecordingCaptionImage.draw(text, in: size, style: style, scale: scale) else { return }
        NSGraphicsContext.current?.cgContext.draw(image, in: bounds)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds.insetBy(dx: 8, dy: 8), cursor: .openHand)
    }
}
