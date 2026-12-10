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

    public init(id: CGDirectDisplayID, name: String, isSelected: Bool) {
        self.id = id
        self.name = name
        self.isSelected = isSelected
    }
}

/// Live state and callbacks backing OhMyShot's Instant Replay Quick Control Overlay.
@Observable
public final class ReplayOverlayModel {
    public var isEnabled = false
    public var isRunning = false
    public var isStarting = false
    public var isSaving = false
    public var isPausedLowPower = false

    public var bufferedSeconds: TimeInterval = 0
    public var duration: ReplayDuration = .seconds30
    public var estimatedBytes: Int = 0
    public var microphoneLevel: Double = 0
    public var microphoneMuted = false
    public var microphoneAvailable = true

    public var resolution: RecordingResolution = .p1080
    public var frameRate: Int = 60
    public var prefersHEVC = true
    public var sound: ReplaySound = .all
    public var targetMode: ReplayTargetMode = .activeDisplay
    public var hudPosition: ReplayHUDPosition = .topRight
    public var displays: [ReplayDisplayChoice] = []

    public var saveShortcutLabel: String?
    public var toggleShortcutLabel: String?
    public var overlayShortcutLabel: String?

    public var recentClips: [ReplayRecentClip] = []
    public var thumbnails: [UUID: NSImage] = [:]
    public var copiedClipID: UUID?

    @ObservationIgnored public var onToggleEnabled: (() -> Void)?
    @ObservationIgnored public var onSave: ((TimeInterval?) -> Void)?
    @ObservationIgnored public var onToggleMicrophoneMute: (() -> Void)?
    @ObservationIgnored public var onSelectDuration: ((ReplayDuration) -> Void)?
    @ObservationIgnored public var onSelectResolution: ((RecordingResolution) -> Void)?
    @ObservationIgnored public var onSelectFrameRate: ((Int) -> Void)?
    @ObservationIgnored public var onSelectHEVC: ((Bool) -> Void)?
    @ObservationIgnored public var onSelectSound: ((ReplaySound) -> Void)?
    @ObservationIgnored public var onSelectTargetMode: ((ReplayTargetMode) -> Void)?
    @ObservationIgnored public var onToggleDisplay: ((CGDirectDisplayID) -> Void)?
    @ObservationIgnored public var onSelectHUDPosition: ((ReplayHUDPosition) -> Void)?
    @ObservationIgnored public var onOpenClip: ((UUID) -> Void)?
    @ObservationIgnored public var onCopyClip: ((UUID) -> Bool)?
    @ObservationIgnored public var onRevealClip: ((UUID) -> Void)?
    @ObservationIgnored public var onOpenSettings: (() -> Void)?
    @ObservationIgnored public var onOpenHistory: (() -> Void)?
    @ObservationIgnored public var onRefreshTelemetry: (() -> Void)?
    @ObservationIgnored public var onDismiss: (() -> Void)?

    public init() {}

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

    public var formattedMemory: String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, estimatedBytes)), countStyle: .memory)
    }

    public static func clockText(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}

/// Native macOS floating Instant Replay control panel styled strictly to match OhMyShot's
/// `CaptureLauncherView` and `Theme` tokens (Light & Dark adaptive, system AccentColor, `ChipFill` tiles,
/// `Theme.Material.cardFill` surface, and `Theme.Shadow` lift).
public final class ReplayOverlayPanel {
    public let model: ReplayOverlayModel
    private static let panelWidth: CGFloat = 420
    private static let shadowMargin: CGFloat = 30

    private var panel: NSPanel?
    private var hosting: NSHostingView<ReplayOverlayContainer>?
    private var windowLease: ActiveResources.Lease?
    private var outsideClick = OutsideClickWatch()
    private var keyMonitor: Any?
    private var refreshTask: Task<Void, Never>?

    public init(model: ReplayOverlayModel = ReplayOverlayModel()) {
        self.model = model
        model.onDismiss = { [weak self] in self?.hide() }
    }

    isolated deinit {
        hide()
    }

    /// Exposed internally for UI tests and snapshot verification.
    var previewContentView: NSView? { panel?.contentView }

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    public func toggle(on screenFrame: CGRect? = nil) {
        if isVisible {
            hide()
        } else {
            show(on: screenFrame)
        }
    }

    public func show(on screenFrame: CGRect? = nil) {
        model.onRefreshTelemetry?()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hosting?.layoutSubtreeIfNeeded()
        let fitting = hosting?.fittingSize ?? CGSize(width: Self.panelWidth + Self.shadowMargin * 2, height: 340 + Self.shadowMargin * 2)
        let cardSize = CGSize(
            width: Self.panelWidth,
            height: ceil(max(220, fitting.height - Self.shadowMargin * 2))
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
        startMonitors()
        startTelemetryRefresh()
    }

    public func hide() {
        refreshTask?.cancel()
        refreshTask = nil
        stopMonitors()
        guard let panel, panel.isVisible else {
            windowLease = nil
            return
        }
        panel.orderOut(nil)
        windowLease = nil
    }

    public func resizeToFitIfVisible() {
        guard let panel, panel.isVisible else { return }
        hosting?.layoutSubtreeIfNeeded()
        let fitting = hosting?.fittingSize ?? CGSize(width: Self.panelWidth + Self.shadowMargin * 2, height: 340 + Self.shadowMargin * 2)
        let newTotalHeight = ceil(max(220 + Self.shadowMargin * 2, fitting.height))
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

    private func startMonitors() {
        outsideClick.start { [weak self] in
            self?.hide()
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { // Escape
                    self?.hide()
                    return nil
                }
                return event
            }
        }
    }

    private func stopMonitors() {
        outsideClick.stop()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func startTelemetryRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.isVisible else { break }
                self.model.onRefreshTelemetry?()
                self.resizeToFitIfVisible()
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NonActivatingOverlayPanel(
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
        let host = NSHostingView(rootView: ReplayOverlayContainer(model: model, shadowMargin: Self.shadowMargin))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        hosting = host
        return panel
    }
}

private final class NonActivatingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct ReplayOverlayContainer: View {
    let model: ReplayOverlayModel
    let shadowMargin: CGFloat

    var body: some View {
        ReplayOverlayView(model: model)
            .shadow(
                color: .black.opacity(Double(Theme.Shadow.opacity)),
                radius: Theme.Shadow.radius,
                y: Theme.Shadow.drop
            )
            .padding(shadowMargin)
            .fixedSize()
    }
}

struct ReplayOverlayView: View {
    let model: ReplayOverlayModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool { colorScheme == .dark }
    private var increasedContrast: Bool { colorSchemeContrast == .increased }

    private var cardFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor)
        }
        return Color(cgColor: Theme.Material.cardFill(dark: isDark))
    }

    private var tileFill: Color {
        Color(cgColor: Theme.ChipFill.hoverColor(dark: isDark, contrast: increasedContrast))
    }

    private var tileSelectedFill: Color {
        Color(cgColor: Theme.ChipFill.selectedColor(dark: isDark, contrast: increasedContrast))
    }

    private var hairlineColor: Color {
        Color(cgColor: Theme.Material.edge(dark: isDark, contrast: increasedContrast))
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { model.isEnabled },
            set: { newValue in
                if newValue != model.isEnabled {
                    model.onToggleEnabled?()
                }
            }
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            bufferMeterBar
            primaryActionRow
            if model.isRunning, model.duration.quickSliceOptions.count > 1 {
                quickSliceRow
            }
            Divider()
            settingsGrid
            if model.targetMode == .selectedDisplays, !model.displays.isEmpty {
                displaySelectionRow
            }
            if !model.recentClips.isEmpty {
                Divider()
                recentReplaysSection
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(cardFill, in: shape)
        .overlay(
            shape.strokeBorder(hairlineColor, lineWidth: Theme.Material.edgeWidth(contrast: increasedContrast))
        )
    }

    // MARK: - Header (mirrors CaptureLauncherView header)

    private var headerSection: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tileFill)
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.isRunning ? Color.accentColor : .secondary)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text("Instant Replay", bundle: .module)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    if model.isRunning {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color(nsColor: .systemRed))
                                .frame(width: 6, height: 6)
                            Text(model.isSaving ? String(localized: "Saving…", bundle: .module) : String(localized: "Buffering", bundle: .module))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if model.isPausedLowPower {
                        Text("Low Power", bundle: .module)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else if model.isStarting {
                        Text("Starting…", bundle: .module)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: telemetrySummary)
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            OverlaySwitch(isOn: enabledBinding)
                .help(Text("Turn Instant Replay on or off", bundle: .module))

            OverlayHeaderButton(symbol: "gearshape", help: String(localized: "Instant Replay Settings…", bundle: .module)) {
                model.onDismiss?()
                model.onOpenSettings?()
            }
            OverlayHeaderButton(symbol: "xmark", help: String(localized: "Close", bundle: .module)) {
                model.onDismiss?()
            }
        }
    }

    private var telemetrySummary: String {
        if model.isPausedLowPower {
            return String(localized: "Paused while Low Power Mode is on", bundle: .module)
        }
        if model.isRunning {
            return "\(model.formattedBuffered) / \(model.formattedMaxDuration) · \(model.formattedMemory)"
        }
        return String(localized: "Turn on to keep the last \(model.duration.localizedTitle) in memory", bundle: .module)
    }

    private var bufferMeterBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tileFill)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: model.isRunning ? max(5, geo.size.width * model.bufferProgress) : 0)
                    .animation(.easeOut(duration: 0.2), value: model.bufferProgress)
            }
        }
        .frame(height: 3)
    }

    // MARK: - Primary Save CTA & Live Mic Mute

    private var primaryActionRow: some View {
        HStack(spacing: 6) {
            Button {
                model.onSave?(nil)
            } label: {
                HStack(spacing: 7) {
                    if model.isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    Text("Save Last \(model.duration.shortLabel)", bundle: .module)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 4)
                    if let keys = model.saveShortcutLabel, !keys.isEmpty {
                        Text(verbatim: keys)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(model.isRunning ? Color.white.opacity(0.22) : tileSelectedFill)
                            )
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .frame(maxWidth: .infinity)
                .foregroundStyle(model.isRunning ? Color.white : Color.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(model.isRunning ? Color.accentColor : tileFill)
                )
            }
            .buttonStyle(.plain)
            .disabled(!model.isRunning || model.isSaving)

            if model.sound.keepsMicrophone {
                micToggleButton
            }
        }
    }

    private var micToggleButton: some View {
        let muted = model.microphoneMuted || !model.microphoneAvailable
        return Button {
            model.onToggleMicrophoneMute?()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(muted ? Color(nsColor: .systemRed) : .primary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(tileSelectedFill)
                        Capsule()
                            .fill(muted ? Color.clear : Color.accentColor)
                            .frame(width: muted ? 0 : geo.size.width * min(max(model.microphoneLevel, 0), 1))
                    }
                }
                .frame(width: 22, height: 2.5)
            }
            .frame(width: 40, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(muted ? Color(nsColor: .systemRed).opacity(isDark ? 0.18 : 0.10) : tileFill)
            )
            .overlay {
                if increasedContrast {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(hairlineColor, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!model.microphoneAvailable)
        .help(muted ? Text("Unmute Microphone", bundle: .module) : Text("Mute Microphone", bundle: .module))
    }

    // MARK: - Quick Sub-Duration Save Chips

    private var quickSliceRow: some View {
        let shorterSlices = model.duration.quickSliceOptions.filter { $0 != model.duration }
        return HStack(spacing: 5) {
            Text("Quick save", bundle: .module)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            ForEach(shorterSlices) { slice in
                QuickSliceChip(label: slice.shortLabel, disabled: model.isSaving) {
                    model.onSave?(slice.seconds)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Inline Controls Grid (mirrors CaptureLauncher neutral tiles)

    private var settingsGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                controlTile(title: String(localized: "Length", bundle: .module), symbol: "clock.arrow.circlepath") {
                    Menu {
                        ForEach(ReplayDuration.allCases) { option in
                            Button {
                                model.onSelectDuration?(option)
                            } label: {
                                if option == model.duration {
                                    Label(option.localizedTitle, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: option.localizedTitle)
                                }
                            }
                        }
                    } label: {
                        menuValueLabel(model.duration.shortLabel)
                    }
                    .menuStyle(.borderlessButton)
                }

                controlTile(title: String(localized: "Quality", bundle: .module), symbol: "sparkles.tv") {
                    Menu {
                        ForEach(RecordingResolution.allCases) { option in
                            Button {
                                model.onSelectResolution?(option)
                            } label: {
                                if option == model.resolution {
                                    Label(option.shortTag, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: option.shortTag)
                                }
                            }
                        }
                        Divider()
                        ForEach(SettingsStore.replayFrameRates, id: \.self) { fps in
                            Button {
                                model.onSelectFrameRate?(fps)
                            } label: {
                                let label = "\(fps) fps"
                                if fps == model.frameRate {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: label)
                                }
                            }
                        }
                        Divider()
                        Button {
                            model.onSelectHEVC?(!model.prefersHEVC)
                        } label: {
                            let label = String(localized: "HEVC (smaller memory)", bundle: .module)
                            if model.prefersHEVC {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(verbatim: label)
                            }
                        }
                    } label: {
                        menuValueLabel("\(model.resolution.shortTag) · \(model.frameRate)")
                    }
                    .menuStyle(.borderlessButton)
                }

                controlTile(title: String(localized: "Audio", bundle: .module), symbol: "speaker.wave.2") {
                    Menu {
                        ForEach(ReplaySound.allCases, id: \.self) { option in
                            Button {
                                model.onSelectSound?(option)
                            } label: {
                                let label = soundShortTitle(option)
                                if option == model.sound {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: label)
                                }
                            }
                        }
                    } label: {
                        menuValueLabel(soundCompactBadge(model.sound))
                    }
                    .menuStyle(.borderlessButton)
                }
            }

            GridRow {
                controlTile(title: String(localized: "Display", bundle: .module), symbol: "display") {
                    Menu {
                        ForEach(ReplayTargetMode.allCases) { option in
                            Button {
                                model.onSelectTargetMode?(option)
                            } label: {
                                if option == model.targetMode {
                                    Label(option.localizedTitle, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: option.localizedTitle)
                                }
                            }
                        }
                    } label: {
                        menuValueLabel(targetCompactBadge(model.targetMode))
                    }
                    .menuStyle(.borderlessButton)
                }

                controlTile(title: String(localized: "Status HUD", bundle: .module), symbol: "rectangle.inset.topright.filled") {
                    Menu {
                        ForEach(ReplayHUDPosition.allCases) { option in
                            Button {
                                model.onSelectHUDPosition?(option)
                            } label: {
                                if option == model.hudPosition {
                                    Label(option.localizedTitle, systemImage: "checkmark")
                                } else {
                                    Text(verbatim: option.localizedTitle)
                                }
                            }
                        }
                    } label: {
                        menuValueLabel(model.hudPosition.localizedTitle)
                    }
                    .menuStyle(.borderlessButton)
                }

                controlTile(title: String(localized: "Codec", bundle: .module), symbol: "cpu") {
                    Button {
                        model.onSelectHEVC?(!model.prefersHEVC)
                    } label: {
                        Text(verbatim: model.prefersHEVC ? "HEVC" : "H.264")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var displaySelectionRow: some View {
        HStack(spacing: 6) {
            ForEach(model.displays) { display in
                Button {
                    model.onToggleDisplay?(display.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: display.isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(display.isSelected ? Color.accentColor : .secondary)
                        Text(verbatim: display.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(display.isSelected ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(display.isSelected ? tileSelectedFill : tileFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Recent Replays Gallery

    private var recentReplaysSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Recent Replays", bundle: .module)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.onDismiss?()
                    model.onOpenHistory?()
                } label: {
                    Text("Capture History…", bundle: .module)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(model.recentClips.prefix(4)) { clip in
                    recentClipCard(clip)
                }
                if model.recentClips.count < 4 {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func recentClipCard(_ clip: ReplayRecentClip) -> some View {
        let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomLeading) {
                if let thumb = model.thumbnails[clip.id] {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 92, height: 54)
                        .clipped()
                } else {
                    ZStack {
                        tileFill
                        Image(systemName: "film")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 92, height: 54)
                }

                Text(verbatim: clip.durationText)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(4)
            }
            .clipShape(thumbShape)
            .overlay(
                thumbShape.strokeBorder(
                    Color(cgColor: Theme.PictureBorder.color(dark: isDark, contrast: increasedContrast)),
                    lineWidth: Theme.PictureBorder.width(contrast: increasedContrast)
                )
            )
            .contentShape(thumbShape)
            .onTapGesture {
                model.onDismiss?()
                model.onOpenClip?(clip.id)
            }

            HStack(spacing: 4) {
                Text(verbatim: clip.title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    if model.onCopyClip?(clip.id) == true {
                        model.copiedClipID = clip.id
                    }
                } label: {
                    Image(systemName: model.copiedClipID == clip.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(model.copiedClipID == clip.id ? Color(nsColor: .systemGreen) : .secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Copy Replay", bundle: .module))

                Button {
                    model.onDismiss?()
                    model.onRevealClip?(clip.id)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Show in Finder", bundle: .module))
            }
        }
        .frame(width: 92)
    }

    // MARK: - Helpers

    private func controlTile<Content: View>(title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(verbatim: title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tileFill, in: shape)
        .overlay {
            if increasedContrast {
                shape.strokeBorder(hairlineColor, lineWidth: 1)
            }
        }
    }

    private func menuValueLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func soundShortTitle(_ sound: ReplaySound) -> String {
        switch sound {
        case .all: String(localized: "System and Microphone", bundle: .module)
        case .system: String(localized: "System Only", bundle: .module)
        case .microphone: String(localized: "Microphone Only", bundle: .module)
        case .none: String(localized: "No Sound", bundle: .module)
        }
    }

    private func soundCompactBadge(_ sound: ReplaySound) -> String {
        switch sound {
        case .all: String(localized: "Sys + Mic", bundle: .module)
        case .system: String(localized: "System", bundle: .module)
        case .microphone: String(localized: "Mic Only", bundle: .module)
        case .none: String(localized: "Muted", bundle: .module)
        }
    }

    private func targetCompactBadge(_ mode: ReplayTargetMode) -> String {
        switch mode {
        case .activeDisplay: String(localized: "Active", bundle: .module)
        case .primaryDisplay: String(localized: "Primary", bundle: .module)
        case .selectedDisplays: String(localized: "Selected", bundle: .module)
        }
    }
}

private struct OverlayHeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let fill = hovered
            ? Color(cgColor: Theme.ChipFill.hoverColor(dark: colorScheme == .dark, contrast: colorSchemeContrast == .increased))
            : Color.clear
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(Text(verbatim: help))
    }
}

private struct QuickSliceChip: View {
    let label: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let dark = colorScheme == .dark
        let contrast = colorSchemeContrast == .increased
        let fill = hovered
            ? Color(cgColor: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast))
            : Color(cgColor: Theme.ChipFill.hoverColor(dark: dark, contrast: contrast))
        Button(action: action) {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3)
                .background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
    }
}

/// Hand-drawn macOS-proportioned switch so it stays vivid in non-activating floating panels
/// (AppKit dims standard `NSSwitch` controls whenever the hosting panel is non-key).
private struct OverlaySwitch: View {
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark
        let contrast = colorSchemeContrast == .increased
        let offFill = Color(cgColor: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast))
        Button {
            if reduceMotion {
                isOn.toggle()
            } else {
                withAnimation(.easeOut(duration: Theme.Motion.fade)) {
                    isOn.toggle()
                }
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Color.accentColor : offFill)
                    .frame(width: 30, height: 17)
                Circle()
                    .fill(Color.white)
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Instant Replay", bundle: .module))
        .accessibilityValue(isOn ? Text("On", bundle: .module) : Text("Off", bundle: .module))
    }
}
