import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// The keys pressed while recording, shown near the bottom of what is recorded and recorded with it: a
/// large reading capsule (its materials, light or dark with the system, and its rounded face) that fades a
/// moment after the last key.
///
/// Its window is on screen, clear, for as long as the recording runs, so the recording's content filter can
/// take it in from the start; only the capsule comes and goes.
public final class KeystrokeDisplay {
    private var panel: NSPanel?
    let capsule = CALayer()
    let label = CATextLayer()
    private var caption: KeystrokeCaption
    private var fade: Task<Void, Never>?
    private var isPaused = false

    /// How far up from the bottom of what is recorded the capsule reaches: the control bar keeps above it.
    public static let reservedHeight: CGFloat = bottom + height

    /// The capsule's distance from the bottom of what is recorded.
    private static let bottom: CGFloat = 28
    /// How long a caption stays after its last key.
    private static let lingering: Duration = .milliseconds(1400)
    private static let fontSize: CGFloat = 26
    private static let height: CGFloat = 52
    /// Room around the capsule for its shadow: twice its blur (8) and its drop (2).
    private static let margin: CGFloat = 8 * 2 + 2
    private static let padding: CGFloat = 22
    private static let panelHeight = height + 2 * margin

    public init(mode: KeystrokeMode) {
        caption = KeystrokeCaption(mode: mode)
    }

    /// The window, for the recording's filter to take in; nil until shown.
    public var windowID: CGWindowID? {
        panel.map { CGWindowID($0.windowNumber) }
    }

    /// Puts the (empty) display at the bottom of `area`, in global points.
    public func show(in area: CGRect) {
        guard let frame = Self.panelFrame(in: area) else { return hide() }
        let panel = self.panel ?? makePanel()
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        self.panel = panel
        resume()
        layout()
    }

    static func panelFrame(in area: CGRect) -> CGRect? {
        // Keep at least 13-point type and leave room for a glyph even for a narrow area.
        guard scale(in: area.size) >= 0.5 else { return nil }
        let height = min(panelHeight, area.height)
        let y = min(area.minY + bottom - margin, area.maxY - height)
        return CGRect(x: area.minX, y: y, width: area.width, height: height)
    }

    private static func scale(in size: CGSize) -> CGFloat {
        min(1, size.width / (2 * (margin + padding) + 40), size.height / panelHeight)
    }

    /// Clear the layers immediately while retaining the window in the capture filter.
    public func pause() {
        isPaused = true
        fade?.cancel()
        fade = nil
        caption.clear()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        capsule.removeAllAnimations()
        label.removeAllAnimations()
        capsule.opacity = 0
        label.string = nil
        CATransaction.commit()
    }

    public func resume() {
        isPaused = false
    }

    public func hide() {
        pause()
        panel?.orderOut(nil)
        panel = nil
    }

    func updateCaption(for key: Keystroke) -> Bool {
        guard !isPaused, caption.add(key) else { return false }
        label.string = caption.text
        return true
    }

    /// Takes a key pressed; shows it when the mode does.
    public func take(_ key: Keystroke) {
        guard panel != nil, updateCaption(for: key) else { return }
        applyAppearance()
        layout()
        setVisible(true)
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: Self.lingering)
            guard !Task.isCancelled, let self else { return }
            setVisible(false)
            caption.clear()
        }
    }

    func makePanel() -> NSPanel {
        let panel = RecordedOverlayPanel.make()
        guard let host = panel.contentView?.layer else { return panel }
        capsule.opacity = 0
        capsule.shadowColor = .black
        capsule.shadowOpacity = 0.18
        label.alignmentMode = .center
        label.truncationMode = .start
        capsule.addSublayer(label)
        host.addSublayer(capsule)
        return panel
    }

    /// The reading capsule's materials, for the system's appearance now; under Increase Contrast, the 1 pt
    /// contrast hairline.
    private func applyAppearance() {
        let dark = NSApp.effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        capsule.backgroundColor = Theme.Material.capsuleFill(dark: dark)
        capsule.borderWidth = Theme.Material.edgeWidth(contrast: contrast)
        capsule.borderColor = Theme.Material.edge(dark: dark, contrast: contrast)
        label.foregroundColor = dark ? CGColor(gray: 1, alpha: 0.92) : CGColor(gray: 0, alpha: 0.85)
        CATransaction.commit()
    }

    /// The capsule around the caption, centered at the bottom of the panel.
    private func layout() {
        guard let panel, let view = panel.contentView else { return }
        layout(in: view.bounds.size, backingScale: panel.backingScaleFactor)
    }

    func layout(in size: CGSize, backingScale: CGFloat) {
        let scale = Self.scale(in: size)
        guard scale >= 0.5 else { return }
        let height = Self.height * scale
        let padding = Self.padding * scale
        let font = Theme.Typeface.reading(size: Self.fontSize * scale, weight: .semibold)
        let text = (label.string as? String) ?? ""
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let width = min(max(textWidth + 2 * padding, height), size.width - Self.margin * 2 * scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        capsule.frame = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
        capsule.cornerRadius = height / 2
        capsule.shadowRadius = 8 * scale
        capsule.shadowOffset = CGSize(width: 0, height: -2 * scale)
        capsule.shadowPath = CGPath(roundedRect: capsule.bounds, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        let lineHeight = ceil(font.ascender - font.descender)
        label.font = font
        label.fontSize = font.pointSize
        label.frame = CGRect(x: padding, y: (height - lineHeight) / 2, width: width - 2 * padding, height: lineHeight)
        label.contentsScale = backingScale
        CATransaction.commit()
    }

    private func setVisible(_ visible: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : Theme.Motion.fade)
        capsule.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    #if DEBUG
    /// Shows `keys` in a display behind the desktop picture, for rendering checks; returns its window.
    public func debugShowBehindWallpaper(_ keys: [Keystroke], width: CGFloat) -> NSWindow? {
        let screen = NSScreen.screens.first?.frame ?? .zero
        show(in: CGRect(x: screen.midX - width / 2, y: screen.midY - 60, width: width, height: 120))
        panel?.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        for key in keys { take(key) }
        fade?.cancel()
        return panel
    }
    #endif
}
