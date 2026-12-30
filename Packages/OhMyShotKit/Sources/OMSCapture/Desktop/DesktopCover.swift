import AppKit
import OMSCore
import OSLog
import QuartzCore

/// Hide Desktop Icons: a picture of the wallpaper laid over the icons on every display, one level above them, so
/// every window stays above it and Finder is never restarted. The picture is the wallpaper's own windows as they
/// show, a dynamic or a photo wallpaper alike; without Screen Recording it is drawn from the wallpaper's file.
///
/// Clicks land on the picture, so icons that cannot be seen are never selected or opened; the desktop's own menu
/// goes with them while the icons are hidden. Captures take the covers in (`windowIDs`): a screenshot shows the
/// desktop as it looks.
public final class DesktopCover {
    public private(set) var isShown = false
    /// Covers came or went: what can be captured is out of date.
    public var onChange: (() -> Void)?
    /// Whether the wallpaper's windows may be read (Screen Recording is on). When not, the picture is drawn from the
    /// wallpaper's file: asking ScreenCaptureKit would bring up macOS's permission prompt.
    public var canReadScreen: () -> Bool = { false }

    /// Keeps the covers, with the wallpaper's picture in them, ready while they are down, so a capture that hides the
    /// icons starts without waiting for the picture. It is taken again when the Space, the appearance, or the
    /// arrangement changes, and before reuse once it is `readyPictureLife` old, as a wallpaper may change on its own.
    public var staysReady = false {
        didSet {
            // A persistent cover can outlive the permission, even with preparation off.
            if isShown {
                if !staysReady, !canReadScreen() { refresh() }
                return
            }
            guard staysReady != oldValue else { return }
            if staysReady { refresh() } else { putAway() }
        }
    }
    private static let readyPictureLife: Duration = .seconds(600)
    var now: () -> ContinuousClock.Instant = { .now }
    /// When every display's wallpaper was last captured; nil when any was drawn from its file, so the next hide tries again.
    private var pictureTaken: ContinuousClock.Instant?

    /// The covers' windows, for the captures to take in.
    public var windowIDs: Set<CGWindowID> {
        guard isShown else { return [] }
        return Set(panels.values.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }

    /// Each cover's window, level, frame, and state, for scripted checks.
    public var debugSummary: String {
        guard !panels.isEmpty else { return "no covers" }
        return panels.values.map { panel in
            let contents = panel.contentView?.layer?.contents.map { $0 as CFTypeRef }
            let size = if let contents, CFGetTypeID(contents) == CGImage.typeID {
                "\((contents as! CGImage).width)x\((contents as! CGImage).height)"
            } else {
                contents == nil ? "no picture" : "a file's picture"
            }
            return "window \(panel.windowNumber) level \(panel.level.rawValue) frame \(NSStringFromRect(panel.frame)) visible=\(panel.isVisible) onActiveSpace=\(panel.isOnActiveSpace) canBecomeKey=\(panel.canBecomeKey) nonactivating=\(panel.styleMask.contains(.nonactivatingPanel)) ignoresMouse=\(panel.ignoresMouseEvents) picture=\(size)"
        }.joined(separator: "; ")
    }

    private enum Picture {
        case captured(CGImage)
        case file(NSImage, gravity: CALayerContentsGravity, fill: NSColor)
        case color(NSColor)
    }

    private let topology: DisplayTopology
    private let readWallpapers: ([DisplayInfo]) async throws -> [CGDirectDisplayID: CGImage]
    private var panels: [CGDirectDisplayID: CoverPanel] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Whether the user's persistent Hide Desktop Icons toggle is on.
    private var persistentShown = false
    /// Reference count for ephemeral captures/recordings ("Hide desktop icons while capturing").
    private var temporaryHideCount = 0
    private var lease: ActiveResources.Lease?
    /// A refresh asked for by a Space switch, a wake, or Dark Mode: one for a burst of them, once the switch is over.
    private(set) var pendingRefresh: Task<Void, Never>?
    private let wallpaper = WallpaperRefresh()

    public convenience init(topology: DisplayTopology, capturer: ScreenCapturer) {
        self.init(topology: topology, readWallpapers: capturer.captureWallpapers(of:))
    }

    init(topology: DisplayTopology, readWallpapers: @escaping ([DisplayInfo]) async throws -> [CGDirectDisplayID: CGImage]) {
        self.topology = topology
        self.readWallpapers = readWallpapers
    }

    /// Whether an ephemeral capture/recording currently holds a temporary hide lease.
    public var isTemporarilyHidden: Bool { temporaryHideCount > 0 }

    public func setShown(_ shown: Bool) {
        guard shown != persistentShown else { return }
        persistentShown = shown
        updateVisibility()
    }

    /// Reference-counted ephemeral hide for "Hide desktop icons while capturing": shows the cover without
    /// altering the persistent toggle, and tears it down automatically when the matching `endTemporaryHide()` ends.
    public func beginTemporaryHide() {
        temporaryHideCount += 1
        updateVisibility()
    }

    /// Releases one temporary hide lease acquired via `beginTemporaryHide()`.
    public func endTemporaryHide() {
        guard temporaryHideCount > 0 else { return }
        temporaryHideCount -= 1
        updateVisibility()
    }

    /// A replacement refresh must also finish before a capture can read the cover window IDs.
    public func waitForRefresh() async {
        await wallpaper.wait()
    }

    private func updateVisibility() {
        let shouldShow = persistentShown || temporaryHideCount > 0
        guard shouldShow != isShown else { return }
        isShown = shouldShow
        Log.capture.notice("Desktop icons \(shouldShow ? "hidden" : "shown", privacy: .public)")
        lease = shouldShow ? ActiveResources.shared.acquire(.window) : nil
        if shouldShow {
            bringForward()
        } else if staysReady && canReadScreen() {
            keepReady()
        } else {
            putAway()
        }
    }

    /// Whether every display has a cover with a picture that still stands.
    private var isReady: Bool {
        guard staysReady, pendingRefresh == nil, !wallpaper.isRunning, let pictureTaken, canReadScreen() else { return false }
        guard pictureTaken.duration(to: now()) < Self.readyPictureLife else { return false }
        return topology.layout.displays.allSatisfy { panels[$0.id] != nil }
    }

    private func bringForward() {
        if isReady {
            for panel in panels.values { panel.orderFrontRegardless() }
        } else if pendingRefresh != nil || !wallpaper.isRunning {
            refresh()
        }
    }

    private func keepReady() {
        for panel in panels.values { panel.orderOut(nil) }
        if let pictureTaken, pictureTaken.duration(to: now()) >= Self.readyPictureLife { refresh() }
    }

    private func putAway() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        wallpaper.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        for panel in panels.values { panel.orderOut(nil) }
        let hadPanels = !panels.isEmpty
        panels = [:]
        pictureTaken = nil
        if hadPanels {
            onChange?()
            MemoryRelief.returnFreedPages()
        }
    }

    /// Takes the wallpaper's picture again on the displays there are now: the arrangement, the Space, or the
    /// appearance changed (a dynamic wallpaper follows Dark Mode).
    public func refresh() {
        guard isShown || staysReady else { return }
        guard isShown || canReadScreen() else { return putAway() }
        observe()
        // A capture can start mid-animation. Keep the later, settled read for the next capture.
        if !staysReady {
            pendingRefresh?.cancel()
            pendingRefresh = nil
        }
        let layout = topology.layout
        let gone = panels.keys.filter { layout.display(id: $0) == nil }
        for id in gone {
            panels.removeValue(forKey: id)?.orderOut(nil)
        }
        wallpaper.start { [weak self] in
            guard let self else { return }
            let captured = await pictures(for: layout.displays)
            guard !Task.isCancelled else { return }
            let allowed = canReadScreen()
            guard isShown || (staysReady && allowed) else { return putAway() }
            updatePanels(on: layout.displays, captured: allowed ? captured : [:], removed: !gone.isEmpty)
        }
    }

    private func pictures(for displays: [DisplayInfo]) async -> [CGDirectDisplayID: CGImage] {
        guard canReadScreen() else { return [:] }
        do {
            return try await readWallpapers(displays)
        } catch {
            Log.capture.notice("Wallpaper not captured (\(String(describing: error), privacy: .public)): drawn from its file")
            return [:]
        }
    }

    private func updatePanels(on displays: [DisplayInfo], captured: [CGDirectDisplayID: CGImage], removed: Bool) {
        pictureTaken = displays.allSatisfy { captured[$0.id] != nil } ? now() : nil
        let added = displays.contains { panels[$0.id] == nil }
        for display in displays {
            show(captured[display.id].map(Picture.captured) ?? Self.drawnPicture(of: display), on: display)
        }
        // An existing panel keeps its window ID when shown again.
        if added || removed { onChange?() }
    }

    /// A refresh once a burst of Space switches, wakes, or appearance changes is over, the switch's animation done.
    func refreshSoon() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.pendingRefresh = nil
            self?.refresh()
        }
    }

    /// The wallpaper drawn from its file as the desktop draws it (scaled, cropped, or centered on its fill color),
    /// for when its windows cannot be read.
    private static func drawnPicture(of display: DisplayInfo) -> Picture {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display.id }) else { return .color(.windowBackgroundColor) }
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let fill = options[.fillColor] as? NSColor ?? .black
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen), let image = NSImage(contentsOf: url) else { return .color(fill) }
        let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        let clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        let gravity: CALayerContentsGravity = switch scaling {
        case .scaleAxesIndependently: .resize
        case .scaleNone: .center
        default: clips ? .resizeAspectFill : .resizeAspect
        }
        return .file(image, gravity: gravity, fill: fill)
    }

    private func show(_ picture: Picture, on display: DisplayInfo) {
        let panel = panels[display.id] ?? CoverPanel(display: display)
        panels[display.id] = panel
        panel.setFrame(display.frame, display: false)
        guard let layer = panel.contentView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch picture {
        case .captured(let image):
            layer.contents = image
            layer.contentsGravity = .resize
            layer.backgroundColor = NSColor.black.cgColor
        case .file(let image, let gravity, let fill):
            layer.contents = image
            layer.contentsGravity = gravity
            layer.backgroundColor = fill.cgColor
        case .color(let color):
            layer.contents = nil
            layer.backgroundColor = color.cgColor
        }
        layer.contentsScale = display.pixelsPerPoint
        CATransaction.commit()
        if isShown { panel.orderFrontRegardless() }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            }))
        }
        let distributed = DistributedNotificationCenter.default()
        for name in [
            Notification.Name("AppleInterfaceThemeChangedNotification"),
            Notification.Name("com.apple.desktop"),
            Notification.Name("AppleDesktopPictureChanged"),
        ] {
            observers.append((distributed, distributed.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            }))
        }
    }
}

/// One display's cover: borderless, opaque, on every Space and still through Mission Control, as the desktop is;
/// it never takes the keyboard or makes this app active.
private final class CoverPanel: NSPanel {
    init(display: DisplayInfo) {
        super.init(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        let view = NSView(frame: CGRect(origin: .zero, size: display.frame.size))
        view.wantsLayer = true
        view.layer?.contentsGravity = .resize
        view.autoresizingMask = [.width, .height]
        contentView = view
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Captures wait for the latest wallpaper. Replacing a slow read keeps its waiters, hiding releases them,
/// and cancelling one capture leaves the refresh running for the others.
final class WallpaperRefresh {
    private var task: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    var isRunning: Bool { task != nil }

    func start(_ update: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await update()
            if !Task.isCancelled { self?.finish() }
        }
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    private func finish() {
        task = nil
        for waiter in waiters.values { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        while task != nil, !Task.isCancelled {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters[id] = $0 }
            } onCancel: {
                Task { @MainActor [weak self] in self?.waiters.removeValue(forKey: id)?.resume() }
            }
        }
    }
}
