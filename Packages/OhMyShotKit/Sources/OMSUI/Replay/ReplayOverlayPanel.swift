import AppKit
import OMSCore
import OMSDesign
import SwiftUI

/// Snapshot of a recently saved Instant Replay clip displayed in the Overlay's quick gallery strip.
public struct ReplayRecentClip: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let durationText: String
    public let resolutionText: String
    public let createdAt: Date
    public let fileURL: URL

    public init(
        id: UUID,
        title: String,
        durationText: String,
        resolutionText: String,
        createdAt: Date,
        fileURL: URL
    ) {
        self.id = id
        self.title = title
        self.durationText = durationText
        self.resolutionText = resolutionText
        self.createdAt = createdAt
        self.fileURL = fileURL
    }
}

/// Display entry presented in the Instant Replay Overlay when targeting selected displays.
public struct ReplayDisplayChoice: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let isSelected: Bool
    public let revision: UInt64

    public init(id: CGDirectDisplayID, name: String, isSelected: Bool, revision: UInt64 = 0) {
        self.id = id
        self.name = name
        self.isSelected = isSelected
        self.revision = revision
    }
}

/// Live state and callbacks backing OhMyShot's Instant Replay Quick Control Overlay.
@Observable
public final class ReplayOverlayModel {
    public enum Phase: Equatable { case off, starting, waiting, ready, saving, paused, unavailable }
    public enum Feedback: Equatable { case success(String), warning(String) }
    public enum PermissionAction: Equatable {
        case screenSettings, microphoneSettings, requestMicrophone, requestingMicrophone, microphoneUnavailable
    }

    public var isEnabled = false
    public var isRunning = false
    public var isStarting = false
    public var isSaving = false
    public var isPausedLowPower = false
    public var displayPause: String?
    public var accessWarning: String?
    public var permissionAction: PermissionAction?
    public var hasDisconnectedDisplays = false
    public var hasTemporaryDisplay = false

    public var bufferedSeconds: TimeInterval = 0 {
        didSet { discardUnavailableLength() }
    }
    public var hasVideo = false
    public var duration: ReplayDuration = .seconds30 {
        didSet { discardUnavailableLength() }
    }
    public var quickSaveDuration: ReplayDuration = .seconds30
    public var microphoneMuted = false
    public var microphoneAvailable = true
    public var microphoneStalled = false
    public var systemAudioStalled = false

    public var sound: ReplaySound = .all
    public var targetMode: ReplayTargetMode = .activeDisplay
    public var displays: [ReplayDisplayChoice] = []
    public var captureDisplayCount = 0
    public var feedback: Feedback?
    private var selectedLength: ReplayDuration?
    var pendingDisplayChange: (() -> Void)?

    public var recentClips: [ReplayRecentClip] = []
    public var thumbnails: [UUID: NSImage] = [:]
    @ObservationIgnored public var onSetEnabled: ((Bool) -> Void)?
    @ObservationIgnored public var onOpenPermission: ((Permission) -> Void)?
    @ObservationIgnored public var onUseComputerAudio: (() -> Void)?
    @ObservationIgnored public var onSave: ((TimeInterval?) -> Void)?
    @ObservationIgnored public var onSetQuickSaveDuration: ((ReplayDuration) -> Void)?
    @ObservationIgnored public var customShortcuts: () -> [CustomCaptureShortcut] = { [] }
    @ObservationIgnored public var onToggleMicrophoneMute: (() -> Void)?
    @ObservationIgnored public var onSelectTargetMode: ((ReplayTargetMode) -> Void)?
    @ObservationIgnored public var onToggleDisplay: ((ReplayDisplayChoice) -> Void)?
    @ObservationIgnored public var onForgetDisconnected: (() -> Void)?
    @ObservationIgnored public var onOpenClip: ((UUID) -> Void)?
    @ObservationIgnored public var onCopyClip: ((UUID) -> Bool)?
    @ObservationIgnored public var onRevealClip: ((UUID) -> Void)?
    @ObservationIgnored public var onOpenSettings: (() -> Void)?
    @ObservationIgnored public var onOpenHistory: (() -> Void)?
    @ObservationIgnored public var onWillShow: (() -> Void)?
    @ObservationIgnored public var onRefreshTelemetry: (() -> Void)?
    @ObservationIgnored public var onDismiss: (() -> Void)?

    public init() {}

    public var phase: Phase {
        if isSaving { return .saving }
        if isEnabled, isPausedLowPower || displayPause != nil { return .paused }
        if isEnabled, accessWarning != nil { return .unavailable }
        if isRunning { return hasVideo ? .ready : .waiting }
        if isStarting { return .starting }
        return isEnabled ? .unavailable : .off
    }

    var visibleFeedback: Feedback? {
        if case .warning(let message) = feedback {
            if phase == .unavailable && message == accessWarning { return nil }
            if phase == .paused && message == displayPause { return nil }
        }
        return feedback
    }

    public var clipLengths: [ReplayDuration] {
        ReplayDuration.allCases.filter { $0.seconds < duration.seconds && $0.seconds <= bufferedSeconds }
    }

    public var clipLength: ReplayDuration? {
        get { selectedLength }
        set { selectedLength = newValue.flatMap { clipLengths.contains($0) ? $0 : nil } }
    }

    func chooseQuickSaveDuration(_ length: ReplayDuration) {
        guard length.seconds <= duration.seconds, length != quickSaveDuration else { return }
        quickSaveDuration = length
        onSetQuickSaveDuration?(length)
    }

    private func discardUnavailableLength() {
        if let selectedLength, !clipLengths.contains(selectedLength) { self.selectedLength = nil }
    }

    public func changeDisplays(losesBufferedVideo: Bool, perform: @escaping () -> Void) {
        if losesBufferedVideo { pendingDisplayChange = perform }
        else { perform() }
    }

    public func performPrimaryAction() {
        switch phase {
        case .unavailable where permissionAction == .screenSettings:
            onOpenPermission?(.screenRecording)
        case .unavailable where permissionAction == .microphoneSettings:
            onOpenPermission?(.microphone)
        case .unavailable where permissionAction == .requestingMicrophone:
            break
        case .off, .unavailable:
            feedback = nil
            onSetEnabled?(true)
        case .ready:
            feedback = nil
            onSave?(clipLength?.seconds)
        case .starting, .waiting, .saving, .paused:
            break
        }
    }

    func beginPresentation() {
        selectedLength = nil
        feedback = nil
        pendingDisplayChange = nil
        onWillShow?()
    }

    public var bufferProgress: Double {
        guard isRunning, duration.seconds > 0 else { return 0 }
        return min(max(bufferedSeconds / duration.seconds, 0), 1)
    }

    public var formattedBuffered: String {
        Self.clockText(bufferedSeconds)
    }

    public var formattedMaxDuration: String {
        Self.clockText(duration.seconds)
    }

    public static func clockText(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}

/// Floating, non-activating controls for buffering and saving Instant Replay.
public final class ReplayOverlayPanel {
    public let model: ReplayOverlayModel
    static let panelWidth: CGFloat = 368
    fileprivate static let shadowMargin = Theme.Shadow.radius * 2 + Theme.Shadow.drop

    private var panel: NSPanel?
    private var hosting: NSHostingView<ReplayOverlayContainer>?
    private var windowLease: ActiveResources.Lease?
    private var outsideClick = OutsideClickWatch()
    private var refreshTask: Task<Void, Never>?

    public init(model: ReplayOverlayModel = ReplayOverlayModel()) {
        self.model = model
        model.onDismiss = { [weak self] in self?.hide() }
    }

    isolated deinit {
        hide()
    }

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public var hasPendingDisplayChange: Bool { model.pendingDisplayChange != nil }
    public func cancelPendingDisplayChange() { model.pendingDisplayChange = nil }

    public func toggle(on screenFrame: CGRect? = nil) {
        if isVisible {
            hide()
        } else {
            show(on: screenFrame)
        }
    }

    public func show(on screenFrame: CGRect? = nil) {
        model.beginPresentation()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hosting?.layoutSubtreeIfNeeded()
        let fitting = hosting?.fittingSize ?? CGSize(width: Self.panelWidth + Self.shadowMargin * 2, height: 340 + Self.shadowMargin * 2)
        let cardSize = CGSize(
            width: Self.panelWidth,
            height: ceil(max(1, fitting.height - Self.shadowMargin * 2))
        )
        let visible = screenFrame ?? activeScreenVisibleFrame()
        let cardOrigin = CGPoint(
            x: visible.midX - cardSize.width / 2,
            y: visible.maxY - cardSize.height - 24
        )
        let targetFrame = CGRect(origin: cardOrigin, size: cardSize).insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin).integral
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.setFrame(targetFrame.offsetBy(dx: 0, dy: 10), display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Theme.Motion.slide
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1
            }
        }

        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        panel.makeFirstResponder(nil)
        panel.makeKey()
        outsideClick.start { [weak self] in self?.hide() }
        updateTelemetryRefresh()
    }

    public func hide() {
        model.pendingDisplayChange = nil
        refreshTask?.cancel()
        refreshTask = nil
        outsideClick.stop()
        guard let panel, panel.isVisible else {
            windowLease = nil
            return
        }
        panel.orderOut(nil)
        windowLease = nil
    }

    private func fitHeight(_ height: CGFloat) {
        guard let panel, panel.isVisible else { return }
        let newTotalHeight = ceil(height)
        var frame = panel.frame
        let delta = newTotalHeight - frame.height
        guard abs(delta) > 1 else { return }
        frame.origin.y -= delta
        frame.size.height = newTotalHeight
        panel.setFrame(frame.integral, display: true)
    }

    private func activeScreenVisibleFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    public func updateTelemetryRefresh() {
        guard isVisible, model.isRunning else {
            refreshTask?.cancel()
            refreshTask = nil
            return
        }
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval: Duration = self?.model.hasVideo == true ? .seconds(1) : .milliseconds(200)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.isVisible, self.model.isRunning else { break }
                self.model.onRefreshTelemetry?()
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = ReplayControlPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.panelWidth + Self.shadowMargin * 2, height: 340 + Self.shadowMargin * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.sharingType = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.onDismiss = { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: ReplayOverlayContainer(model: model) { [weak self] in self?.fitHeight($0) })
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        hosting = host
        return panel
    }
}

final class ReplayControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onDismiss: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

struct ReplayOverlayContainer: View {
    let model: ReplayOverlayModel
    var shortcutName = CaptureShortcut.saveReplay.name
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        ReplayOverlayView(model: model, shortcutName: shortcutName)
            .shadow(
                color: .black.opacity(Double(Theme.Shadow.opacity)),
                radius: Theme.Shadow.radius,
                y: Theme.Shadow.drop
            )
            .padding(ReplayOverlayPanel.shadowMargin)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
    }
}
