import AppKit
import AVFoundation
import OMSCore
import OMSDesign
import QuartzCore

/// The recording bar: after choosing what to record, a small glass capsule under it holding what the
/// recording is kept as (a movie or a GIF), what it takes along (the Mac's sound, the microphone, clicks),
/// and Record.
///
/// Built as the All-In-One bar is: glass because it is small, an opaque window-colored backing inside so
/// the screen never shows through its symbols, a solid capsule with Reduce Transparency, chips concentric
/// with the capsule. Video and GIF are chosen as the All-In-One bar's modes are; a choice that is on takes
/// the selected fill and an accent symbol, as a tool in hand does on the in-place toolbar. A GIF has no
/// sound, so the two sound chips step back while it is chosen, keeping their state for the next movie.
final class RecordingBar: NSView {
    enum Toggle: CaseIterable {
        case systemAudio
        case microphone
        case camera
        case clicks
        case keystrokes
    }

    var onOutput: ((RecordingOutput) -> Void)?
    var onToggle: ((Toggle) -> Void)?
    /// A microphone was chosen from the microphone's menu: its unique ID, empty for the system's default,
    /// or nil for none.
    var onMicrophone: ((String?) -> Void)?
    /// A camera was chosen from the camera's menu, as a microphone is; access to it is granted by then.
    var onCamera: ((String?) -> Void)?
    /// The camera bubble's look was changed from the camera's menu.
    var onCameraStyle: ((CameraStyle) -> Void)?
    /// The camera's menu moved the bubble to a corner, or filled what is recorded with the camera, or went back.
    var onCameraCommand: ((CameraBubbleCommand) -> Void)?
    /// Whether the camera fills what is recorded, for Fill the Recording's checkmark.
    var cameraFills: () -> Bool = { false }
    /// Output resolution chosen from the resolution chip or compact options menu.
    var onResolution: ((RecordingResolution) -> Void)?
    /// Target file size (MB, 0 = off) and auto-stop flag chosen from the target-size chip or options menu.
    var onTargetSize: ((Int, Bool) -> Void)?
    /// Cursor camera settings changed (clickToZoom, clickZoomScale, followMouse, followZoomScale).
    var onCursorCamera: ((Bool, Double, Bool, Double) -> Void)?
    var onRecord: (() -> Void)?
    var onCancel: (() -> Void)?

    func onChoiceChange(_ receive: @escaping (RecordingChoices.Change) -> Void) {
        onOutput = { receive(.output($0)) }
        onToggle = { receive(.toggle($0)) }
        onMicrophone = { receive(.microphone($0)) }
        onCamera = { receive(.camera($0)) }
        onCameraStyle = { receive(.cameraStyle($0)) }
        onResolution = { receive(.resolution($0)) }
        onTargetSize = { receive(.targetSize(mb: $0, stops: $1)) }
        onCursorCamera = { receive(.cursorCamera(click: $0, clickScale: $1, follow: $2, followScale: $3)) }
    }

    /// The all-windows selector requires an explicit selection before Record can run.
    var canRecord = true {
        didSet { recordButton.isEnabled = canRecord }
    }

    static let height: CGFloat = 42
    private static let inset: CGFloat = 6
    private static let chip = CapsuleBar.chip

    private let container: NSView
    private let backing = NSView()
    private let stack = NSStackView()
    private var outputs: [RecordingOutput: BarButton] = [:]
    private var toggles: [Toggle: BarButton] = [:]
    private let recordButton: BarButton
    private let continuesMovie: Bool
    private let cancelButton: BarButton
    private var output: RecordingOutput = .video
    private var states: [Toggle: Bool] = [:]
    private var microphoneID = ""
    private var cameraID = ""
    private var cameraStyle = CameraStyle()
    private var resolution: RecordingResolution = .native
    private var targetSizeMB = 0
    private var stopsAtTargetSize = false
    private var clickToZoom = false
    private var clickZoomScale = 2.5
    private var followMouse = false
    private var followZoomScale = 2.0
    private var sourcePixelSize: CGSize = .zero
    private var showsResolutionChip: Bool
    /// A window is recorded on its own: what the app shows over the screen can't be in it.
    private(set) var recordsWindow: Bool
    private var optionsButton: BarButton?
    private var cursorCameraButton: BarButton?
    private var resolutionButton: BarButton?
    private var targetSizeButton: BarButton?
    private var targetSizeWidth: NSLayoutConstraint?
    private var hovered: NSButton?
    /// The name of the microphone or camera a chip that is on records, by its ID (empty for the system's default).
    private let deviceName: (Toggle, String) -> String?
    /// The names looked up so far, so each device is looked up once.
    private var deviceNames: [String: String] = [:]
    /// Subtle live input-level indicator tucked along the bottom of the Microphone chip while armed.
    private let micMeterTrack = CALayer()
    private let micMeterFill = CALayer()
    private var levelMonitor: (any MicrophoneLevelMonitoring)?
    private var monitoredMicrophoneID: String?
    private var levelMonitoringStopped = false
    /// Current normalized microphone input level (0...1) shown in the setup bar, for tests.
    private(set) var microphoneInputLevel: CGFloat = 0
    /// Whether the bar owns a starting or active microphone monitor, for tests.
    var isMonitoringMicrophoneLevel: Bool { levelMonitor != nil }
    /// Injectable hooks for deterministic unit testing of microphone permission & live monitoring.
    var microphoneAuthorizationStatus: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }
    var requestMicrophoneAccess: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    var makeLevelMonitor: () -> any MicrophoneLevelMonitoring = { LiveMicrophoneLevelMonitor() }

    /// `deviceName` names the microphone or camera a chip records; by default the device itself is asked, once access
    /// to it is granted (asking starts the system's capture machinery, and only for that one device).
    init(
        choices: RecordingChoices, recordsWindow: Bool = false, showsResolution: Bool = false,
        sourcePixelSize: CGSize = .zero, compact: Bool = false,
        deviceName: @escaping (Toggle, String) -> String? = RecordingBar.lookUpDevice
    ) {
        self.continuesMovie = choices.continuesMovie
        self.recordsWindow = recordsWindow
        self.showsResolutionChip = showsResolution
        self.sourcePixelSize = sourcePixelSize
        self.deviceName = deviceName
        container = GlassSurface.makeContainer()
        recordButton = BarButton(title: String(localized: "Record", bundle: .module), image: NSImage(), target: nil, action: nil)
        cancelButton = BarButton(title: String(localized: "Cancel", bundle: .module), image: NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        CapsuleBar.installShell(on: self, container: container)

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        // Built with room, so no chip's size breaks before the bar is first placed (`rearrange`).
        stack.makeRoom()
        if !compact {
            for output in RecordingOutput.barChoices where !continuesMovie || output == .video {
                stack.addArrangedSubview(makeOutput(output))
            }
            CapsuleBar.addDivider(to: stack)
        }
        for toggle in Toggle.allCases {
            let button = makeToggle(toggle)
            if !compact || toggle == .systemAudio || toggle == .microphone { stack.addArrangedSubview(button) }
        }
        if compact {
            let button = BarButton(title: String(localized: "Options", bundle: .module), image: NSImage(), target: self, action: #selector(showOptions(_:)))
            configureChip(button)
            button.horizontalPadding = 10
            button.imagePosition = .noImage
            button.font = Theme.Typeface.label(size: 12)
            button.toolTip = String(localized: "Recording options", bundle: .module)
            button.setAccessibilityRole(.popUpButton)
            optionsButton = button
            stack.addArrangedSubview(button)
        } else {
            let cursorCamButton = makeCursorCameraButton()
            cursorCameraButton = cursorCamButton
            stack.addArrangedSubview(cursorCamButton)

            let resButton = makeResolutionButton()
            resolutionButton = resButton
            resButton.isHidden = !showsResolutionChip
            stack.addArrangedSubview(resButton)

            let sizeButton = makeTargetSizeButton()
            targetSizeButton = sizeButton
            stack.addArrangedSubview(sizeButton)
        }
        CapsuleBar.addDivider(to: stack)
        configureRecordButton()
        stack.addArrangedSubview(recordButton)
        configureCancelButton()
        stack.addArrangedSubview(cancelButton)
        stack.setCustomSpacing(4, after: recordButton)

        GlassSurface.install(content: stack, backing: backing, in: container)
        update(choices)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Recording", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        tearDownMicrophoneMonitor()
    }

    override var fittingSize: NSSize {
        stack.fittingSize
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            tearDownMicrophoneMonitor()
        } else {
            syncMicrophoneMonitoring()
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        tearDownMicrophoneMonitor()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncMicrophoneMonitoring()
    }

    /// Dismisses the meter and requests teardown before recording begins or when the bar closes.
    func stopLevelMonitoring() {
        levelMonitoringStopped = true
        tearDownMicrophoneMonitor()
    }

    override func layout() {
        super.layout()
        CapsuleBar.layoutShell(on: self, container: container, backing: backing, stack: stack)
    }

    /// Shows the choices as they are now, updating whether a standalone window is targeted, whether the resolution
    /// picker applies, and the source's native pixel dimensions when given.
    func update(
        _ choices: RecordingChoices, recordsWindow: Bool? = nil,
        showsResolution: Bool? = nil, sourcePixelSize: CGSize? = nil
    ) {
        if let recordsWindow { self.recordsWindow = recordsWindow }
        if let showsResolution { self.showsResolutionChip = showsResolution }
        if let sourcePixelSize { self.sourcePixelSize = sourcePixelSize }
        output = choices.output
        microphoneID = choices.microphoneID
        cameraID = choices.cameraID
        cameraStyle = choices.cameraStyle
        resolution = choices.resolution
        targetSizeMB = choices.targetSizeMB
        stopsAtTargetSize = choices.stopsAtTargetSize
        clickToZoom = choices.clickToZoom
        clickZoomScale = choices.clickZoomScale
        followMouse = choices.followMouse
        followZoomScale = choices.followZoomScale
        updateCursorCameraChip()
        updateResolutionChip()
        updateTargetSizeChip()
        optionsButton?.title = switch choices.output {
        case .video, .audio: String(localized: "Options", bundle: .module)
        case .gif: String(localized: "GIF", bundle: .module)
        case .studio: String(localized: "Studio", bundle: .module)
        }
        optionsButton?.setAccessibilityLabel(String(localized: "Recording options", bundle: .module))
        for (candidate, button) in outputs {
            let isSelected = candidate == output
            button.state = isSelected ? .on : .off
            // The symbol carries the accent; the label stays in the label color so it reads on any tint.
            button.contentTintColor = isSelected ? .controlAccentColor : .labelColor
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: Theme.Typeface.label(size: 12, weight: isSelected ? .semibold : .medium),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        // A GIF has no sound: the sound chips show off and can't be pressed, and keep their state.
        // Studio draws the keys and composites the camera itself, so a window recorded for it can show both.
        let studio = choices.output == .studio
        let allowsOverlays = !self.recordsWindow || studio
        states = [
            .systemAudio: choices.recordsSystemAudio, .clicks: choices.showsClicks,
            .keystrokes: choices.showsKeystrokes && allowsOverlays && keysAllowed,
            .camera: choices.camera && allowsOverlays && cameraAllowed(choices),
            .microphone: choices.recordsMicrophone && microphoneAllowed(choices),
        ]
        for (toggle, button) in toggles {
            let on = states[toggle] ?? false
            let enabled = switch toggle {
            case .systemAudio, .microphone: choices.output.hasAudio
            case .clicks: true
            case .keystrokes, .camera: allowsOverlays
            }
            // Without access, the chip steps back but can still be pressed: it asks, or says where to turn it on.
            let blocked = (toggle == .keystrokes && !keysAllowed) || (toggle == .camera && !cameraAllowed(choices))
                || (toggle == .microphone && !microphoneAllowed(choices))
            button.isEnabled = enabled
            button.state = on ? .on : .off
            button.contentTintColor = on ? .controlAccentColor : enabled && !blocked ? .labelColor : .tertiaryLabelColor
            // A microphone or camera on is named, in the tooltip and to VoiceOver, as a pop-up button names its choice.
            let device = on && (toggle == .microphone || toggle == .camera) ? name(of: toggle, id: toggle == .microphone ? microphoneID : cameraID) : nil
            button.toolTip = !enabled
                ? toggle == .keystrokes ? String(localized: "A window is recorded on its own, without keys shown over it", bundle: .module)
                : toggle == .camera ? String(localized: "A window is recorded on its own, without the camera over it", bundle: .module)
                : String(localized: "GIFs have no sound", bundle: .module)
                : blocked
                ? toggle == .keystrokes ? String(localized: "Input Monitoring is off. Turn on OhMyShot in System Settings › Privacy & Security › Input Monitoring.", bundle: .module)
                : toggle == .microphone ? String(localized: "Microphone access is off, so the recording would have no microphone sound. Turn on OhMyShot in System Settings › Privacy & Security › Microphone.", bundle: .module)
                : String(localized: "Camera access is off. Turn on OhMyShot in System Settings › Privacy & Security › Camera.", bundle: .module)
                : device.map { toggle == .microphone ? String(localized: "Microphone: \($0)", bundle: .module) : String(localized: "Camera: \($0)", bundle: .module) }
                ?? help(for: toggle, studio: studio)
            let value = switch toggle {
            case .microphone: on ? device ?? String(localized: "On", bundle: .module) : String(localized: "No Microphone", bundle: .module)
            case .camera: on ? device ?? String(localized: "On", bundle: .module) : String(localized: "No Camera", bundle: .module)
            default: on ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module)
            }
            button.setAccessibilityValue(value)
            button.setAccessibilityHelp(button.toolTip)
        }
        applyAppearance()
        syncMicrophoneMonitoring()
    }

    /// The device a chip records, looked up the first time it is asked for.
    private func name(of toggle: Toggle, id: String) -> String? {
        let key = "\(toggle)-\(id)"
        if let known = deviceNames[key] { return known }
        let found = deviceName(toggle, id)
        deviceNames[key] = found
        return found
    }

    /// The microphone or camera itself, named once access to it is granted: before that, asking would be for nothing.
    nonisolated static func lookUpDevice(_ toggle: Toggle, id: String) -> String? {
        switch toggle {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? Microphones.name(of: id) : nil
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? Cameras.name(of: id) : nil
        default: nil
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// Layer colors are fixed values, resolved for this view's appearance and again when it changes;
    /// Increase Contrast doubles the chip fills and firms up the hairline.
    private func applyAppearance() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let (selected, hover) = CapsuleBar.paintShell(on: self, container: container, backing: backing, contrast: contrast)
            for (candidate, button) in outputs {
                button.layer?.backgroundColor = candidate == output ? selected : button === hovered ? hover : .clear
            }
            for (toggle, button) in toggles {
                button.layer?.backgroundColor = states[toggle] == true ? selected : button === hovered && button.isEnabled ? hover : .clear
            }
            for button in [recordButton, cancelButton] + [optionsButton].compactMap({ $0 }) {
                button.layer?.backgroundColor = button === hovered ? hover : .clear
            }
            if let cursorCameraButton {
                let active = output != .gif && (clickToZoom || followMouse)
                cursorCameraButton.layer?.backgroundColor = active ? selected : (cursorCameraButton === hovered && cursorCameraButton.isEnabled) ? hover : .clear
            }
            if let resolutionButton {
                let active = effectiveResolution != .native
                resolutionButton.layer?.backgroundColor = active ? selected : resolutionButton === hovered ? hover : .clear
            }
            if let targetSizeButton {
                let active = targetSizeMB > 0
                targetSizeButton.layer?.backgroundColor = active ? selected : targetSizeButton === hovered ? hover : .clear
            }
            micMeterTrack.backgroundColor = NSColor.labelColor.withAlphaComponent(contrast ? 0.3 : 0.16).cgColor
            micMeterFill.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    private func makeOutput(_ output: RecordingOutput) -> BarButton {
        let (symbol, title, help): (String, String, String) = switch output {
        case .video, .audio:
            ("video", String(localized: "Video", bundle: .module), String(localized: "Keep the recording as an MP4 movie", bundle: .module))
        case .gif:
            ("photo.stack", String(localized: "GIF", bundle: .module), String(localized: "Keep the recording as an animated GIF, without sound", bundle: .module))
        case .studio:
            ("wand.and.sparkles", String(localized: "Studio", bundle: .module), String(localized: "Record for the Studio window: zooms that follow the pointer, a smooth cursor, and a background", bundle: .module))
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        let button = BarButton(title: title, image: image ?? NSImage(), target: self, action: #selector(outputClicked(_:)))
        configureChip(button)
        button.setButtonType(.onOff)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.toolTip = help
        button.setAccessibilityRole(.radioButton)
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(help)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
        outputs[output] = button
        return button
    }

    private func help(for toggle: Toggle, studio: Bool = false) -> String {
        switch toggle {
        case .systemAudio: String(localized: "Record what the Mac plays", bundle: .module)
        case .microphone: String(localized: "Choose a microphone to record", bundle: .module)
        case .camera: String(localized: "Show your camera in the recording", bundle: .module)
        case .clicks:
            studio
                ? String(localized: "Record clicks for Studio — you can toggle or adjust them after recording", bundle: .module)
                : String(localized: "Show clicks in the recording", bundle: .module)
        case .keystrokes:
            studio
                ? String(localized: "Record keystrokes for Studio — you can toggle or adjust them after recording", bundle: .module)
                : String(localized: "Show the keys you press in the recording", bundle: .module)
        }
    }

    private func makeToggle(_ toggle: Toggle) -> BarButton {
        let (symbol, title): (String, String) = switch toggle {
        case .systemAudio: ("speaker.wave.2", String(localized: "Computer Audio", bundle: .module))
        case .microphone: ("mic", String(localized: "Microphone", bundle: .module))
        case .camera: ("web.camera", String(localized: "Camera", bundle: .module))
        case .clicks: ("cursorarrow.click.2", String(localized: "Show Clicks", bundle: .module))
        case .keystrokes: ("keyboard", String(localized: "Show Keystrokes", bundle: .module))
        }
        let help = help(for: toggle)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let button = BarButton(title: "", image: image ?? NSImage(), target: self, action: #selector(toggled(_:)))
        configureChip(button)
        button.setButtonType(.onOff)
        button.imagePosition = .imageOnly
        button.toolTip = help
        button.setAccessibilityRole(toggle == .microphone || toggle == .camera ? .popUpButton : .checkBox)
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(help)
        button.widthAnchor.constraint(equalToConstant: Self.chip).isActive = true
        if toggle == .microphone {
            configureMicrophoneMeter(on: button)
        }
        toggles[toggle] = button
        return button
    }

    private static let micMeterWidth: CGFloat = 14
    private static let micMeterHeight: CGFloat = 2.5

    private func configureMicrophoneMeter(on button: BarButton) {
        let noAnim: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
        micMeterTrack.frame = CGRect(
            x: (Self.chip - Self.micMeterWidth) / 2,
            y: 3,
            width: Self.micMeterWidth,
            height: Self.micMeterHeight
        )
        micMeterTrack.cornerRadius = Self.micMeterHeight / 2
        micMeterTrack.masksToBounds = true
        micMeterTrack.actions = noAnim
        micMeterTrack.isHidden = true

        micMeterFill.frame = CGRect(x: 0, y: 0, width: 0, height: Self.micMeterHeight)
        micMeterFill.cornerRadius = Self.micMeterHeight / 2
        micMeterFill.actions = noAnim
        micMeterTrack.addSublayer(micMeterFill)
        button.layer?.addSublayer(micMeterTrack)
    }

    private func syncMicrophoneMonitoring() {
        let shouldMonitor = !levelMonitoringStopped
            && window != nil
            && !isHiddenOrHasHiddenAncestor
            && states[.microphone] == true
            && microphoneAuthorizationStatus() == .authorized
        guard shouldMonitor else {
            tearDownMicrophoneMonitor()
            return
        }
        if levelMonitor != nil, monitoredMicrophoneID == microphoneID {
            return
        }
        tearDownMicrophoneMonitor()
        let monitor = makeLevelMonitor()
        levelMonitor = monitor
        monitoredMicrophoneID = microphoneID
        monitor.start(deviceID: microphoneID) { [weak self, weak monitor] event in
            guard let self, let monitor, self.levelMonitor === monitor else { return }
            switch event {
            case .level(let level): setMicrophoneInputLevel(level, visible: true)
            case .failed: tearDownMicrophoneMonitor()
            }
        }
    }

    private func tearDownMicrophoneMonitor() {
        let monitor = levelMonitor
        levelMonitor = nil
        monitoredMicrophoneID = nil
        monitor?.stop()
        setMicrophoneInputLevel(0, visible: false)
    }

    private func setMicrophoneInputLevel(_ level: CGFloat, visible: Bool) {
        let clamped = min(max(level, 0), 1)
        microphoneInputLevel = clamped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        micMeterTrack.isHidden = !visible
        let fillWidth: CGFloat = clamped > 0.02
            ? max(Self.micMeterHeight, (Self.micMeterWidth * clamped).rounded(.toNearestOrAwayFromZero))
            : 0
        micMeterFill.frame = CGRect(x: 0, y: 0, width: fillWidth, height: Self.micMeterHeight)
        CATransaction.commit()
    }

    private func configureRecordButton() {
        // The one red in the app: what records, as everywhere on the Mac.
        let dot = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium).applying(.init(paletteColors: [.white, .systemRed])))
        recordButton.image = dot
        recordButton.target = self
        recordButton.action = #selector(recordClicked)
        configureChip(recordButton)
        recordButton.imagePosition = .imageLeading
        recordButton.imageHugsTitle = true
        let label = continuesMovie ? String(localized: "Continue", bundle: .module) : String(localized: "Record", bundle: .module)
        let help = continuesMovie
            ? String(localized: "Record the next part and save both parts as a new movie (Return)", bundle: .module)
            : String(localized: "Start recording (Return)", bundle: .module)
        recordButton.attributedTitle = NSAttributedString(string: label, attributes: [
            .font: Theme.Typeface.label(size: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ])
        recordButton.toolTip = help
        recordButton.setAccessibilityLabel(label)
        recordButton.setAccessibilityHelp(help)
        recordButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
    }

    private func configureCancelButton() {
        cancelButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Cancel", bundle: .module))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        configureChip(cancelButton)
        cancelButton.imagePosition = .imageOnly
        cancelButton.contentTintColor = .labelColor
        cancelButton.toolTip = String(localized: "Cancel (Esc)", bundle: .module)
        cancelButton.setAccessibilityLabel(String(localized: "Cancel", bundle: .module))
        cancelButton.widthAnchor.constraint(equalToConstant: Self.chip).isActive = true
    }

    private func configureChip(_ button: BarButton) {
        button.configureChip { [weak self] button, inside in
            guard let self else { return }
            if inside { hovered = button } else if hovered === button { hovered = nil }
            applyAppearance()
        }
    }

    @objc private func showOptions(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "Format", bundle: .module)))
        for (index, output) in RecordingOutput.barChoices.enumerated() where !continuesMovie || output == .video {
            let title = switch output {
            case .video, .audio: String(localized: "Video", bundle: .module)
            case .gif: String(localized: "GIF", bundle: .module)
            case .studio: String(localized: "Studio", bundle: .module)
            }
            let item = NSMenuItem(title: title, action: #selector(optionFormat(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = output == self.output ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for toggle in [Toggle.clicks, .keystrokes] {
            guard let button = toggles[toggle], button.isEnabled else { continue }
            let item = NSMenuItem(title: button.accessibilityLabel() ?? "", action: #selector(optionToggle(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Toggle.allCases.firstIndex(of: toggle) ?? 0
            item.state = button.state
            menu.addItem(item)
        }
        if let cameraButton = toggles[.camera], cameraButton.isEnabled {
            let item = NSMenuItem(title: cameraButton.accessibilityLabel() ?? String(localized: "Camera", bundle: .module), action: nil, keyEquivalent: "")
            item.state = cameraButton.state
            item.submenu = makeCameraMenu()
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if output != .gif {
            let cursorItem = NSMenuItem(title: String(localized: "Cursor Zoom & Follow", bundle: .module), action: nil, keyEquivalent: "")
            cursorItem.state = (clickToZoom || followMouse) ? .on : .off
            cursorItem.submenu = makeCursorCameraMenu()
            menu.addItem(cursorItem)
        }
        let resolutionItem = NSMenuItem(title: String(localized: "Resolution", bundle: .module), action: nil, keyEquivalent: "")
        resolutionItem.submenu = makeResolutionMenu()
        menu.addItem(resolutionItem)
        let sizeItem = NSMenuItem(title: String(localized: "Target File Size", bundle: .module), action: nil, keyEquivalent: "")
        sizeItem.submenu = makeTargetSizeMenu()
        menu.addItem(sizeItem)
        menu.popUp(under: sender)
    }

    // MARK: Cursor Zoom & Follow

    private func makeCursorCameraButton() -> BarButton {
        let image = NSImage(systemSymbolName: "scope", accessibilityDescription: String(localized: "Cursor Zoom & Follow", bundle: .module))?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        let button = BarButton(title: "", image: image ?? NSImage(), target: self, action: #selector(showCursorCameraMenu(_:)))
        configureChip(button)
        button.imagePosition = .imageOnly
        button.setAccessibilityRole(.popUpButton)
        button.setAccessibilityLabel(String(localized: "Cursor Zoom & Follow", bundle: .module))
        button.widthAnchor.constraint(equalToConstant: Self.chip).isActive = true
        return button
    }

    private func updateCursorCameraChip() {
        guard let button = cursorCameraButton else { return }
        let enabled = output != .gif
        let active = enabled && (clickToZoom || followMouse)
        button.isEnabled = enabled
        button.state = active ? .on : .off
        button.contentTintColor = active ? .controlAccentColor : enabled ? .labelColor : .tertiaryLabelColor
        let tip: String
        let value: String
        if !enabled {
            tip = String(localized: "Cursor zoom and follow mouse are available for Video and Studio recordings", bundle: .module)
            value = String(localized: "Off", bundle: .module)
        } else if clickToZoom && followMouse {
            let clickText = SettingsStore.recordingZoomLabel(clickZoomScale)
            let followText = SettingsStore.recordingZoomLabel(followZoomScale)
            tip = String(localized: "Click to Zoom (\(clickText)) & Follow Mouse (\(followText))", bundle: .module)
            value = tip
        } else if clickToZoom {
            let clickText = SettingsStore.recordingZoomLabel(clickZoomScale)
            tip = String(localized: "Click to Zoom: \(clickText)", bundle: .module)
            value = tip
        } else if followMouse {
            let followText = SettingsStore.recordingZoomLabel(followZoomScale)
            tip = String(localized: "Follow Mouse: \(followText)", bundle: .module)
            value = tip
        } else {
            tip = String(localized: "Click to zoom (up to 10×) or follow the mouse during recording", bundle: .module)
            value = String(localized: "Off", bundle: .module)
        }
        button.toolTip = tip
        button.setAccessibilityValue(value)
        button.setAccessibilityHelp(tip)
    }

    @objc private func showCursorCameraMenu(_ sender: NSButton) {
        makeCursorCameraMenu().popUp(under: sender)
    }

    func makeCursorCameraMenu() -> NSMenu {
        let menu = NSMenu()
        func addGroup(
            _ title: String, toggle: String, level: String, enabled: Bool, scale: Double,
            toggleAction: Selector, levelAction: Selector
        ) {
            menu.addItem(.sectionHeader(title: title))
            let toggleItem = NSMenuItem(title: toggle, action: toggleAction, keyEquivalent: "")
            toggleItem.target = self
            toggleItem.state = enabled ? .on : .off
            menu.addItem(toggleItem)

            let levelItem = NSMenuItem(title: level, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for preset in SettingsStore.recordingZoomPresets(including: scale) {
                let item = NSMenuItem(title: SettingsStore.recordingZoomLabel(preset), action: levelAction, keyEquivalent: "")
                item.target = self
                item.representedObject = preset
                item.state = scale == preset ? .on : .off
                submenu.addItem(item)
            }
            levelItem.submenu = submenu
            menu.addItem(levelItem)
        }
        addGroup(
            String(localized: "Click to Zoom", bundle: .module),
            toggle: String(localized: "Zoom on Clicks (Sharp Text)", bundle: .module),
            level: String(localized: "Click Zoom Level (\(SettingsStore.recordingZoomLabel(clickZoomScale)))", bundle: .module),
            enabled: clickToZoom, scale: clickZoomScale,
            toggleAction: #selector(clickToZoomToggled(_:)), levelAction: #selector(clickZoomScaleChosen(_:))
        )
        menu.addItem(.separator())
        addGroup(
            String(localized: "Follow Mouse", bundle: .module),
            toggle: String(localized: "Follow Mouse Pointer", bundle: .module),
            level: String(localized: "Follow Zoom Level (\(SettingsStore.recordingZoomLabel(followZoomScale)))", bundle: .module),
            enabled: followMouse, scale: followZoomScale,
            toggleAction: #selector(followMouseToggled(_:)), levelAction: #selector(followZoomScaleChosen(_:))
        )
        return menu
    }

    @objc private func clickToZoomToggled(_ sender: NSMenuItem) {
        onCursorCamera?(!clickToZoom, clickZoomScale, followMouse, followZoomScale)
    }

    @objc private func clickZoomScaleChosen(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? Double else { return }
        onCursorCamera?(true, preset, followMouse, followZoomScale)
    }

    @objc private func followMouseToggled(_ sender: NSMenuItem) {
        onCursorCamera?(clickToZoom, clickZoomScale, !followMouse, followZoomScale)
    }

    @objc private func followZoomScaleChosen(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? Double else { return }
        onCursorCamera?(clickToZoom, clickZoomScale, true, preset)
    }

    // MARK: Resolution & Target File Size

    private var effectiveResolution: RecordingResolution {
        guard sourcePixelSize.width > 0, sourcePixelSize.height > 0 else { return resolution }
        return resolution.isApplicable(toWidth: Int(sourcePixelSize.width), height: Int(sourcePixelSize.height)) ? resolution : .native
    }

    private func makeResolutionButton() -> BarButton {
        let button = BarButton(title: RecordingResolution.native.shortTag, image: NSImage(), target: self, action: #selector(showResolutionMenu(_:)))
        configureChip(button)
        button.horizontalPadding = 9
        button.imagePosition = .noImage
        button.setAccessibilityRole(.popUpButton)
        button.setAccessibilityLabel(String(localized: "Resolution", bundle: .module))
        return button
    }

    private func makeTargetSizeButton() -> BarButton {
        let image = NSImage(systemSymbolName: "target", accessibilityDescription: String(localized: "Target File Size", bundle: .module))?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        let button = BarButton(title: "", image: image ?? NSImage(), target: self, action: #selector(showTargetSizeMenu(_:)))
        configureChip(button)
        button.imagePosition = .imageOnly
        button.imageHugsTitle = true
        button.setAccessibilityRole(.popUpButton)
        button.setAccessibilityLabel(String(localized: "Target File Size", bundle: .module))
        let width = button.widthAnchor.constraint(equalToConstant: Self.chip)
        width.isActive = true
        targetSizeWidth = width
        return button
    }

    private func updateResolutionChip() {
        guard let button = resolutionButton else { return }
        button.isHidden = !showsResolutionChip
        let shown = effectiveResolution
        let active = shown != .native
        button.title = shown.shortTag
        button.attributedTitle = NSAttributedString(string: shown.shortTag, attributes: [
            .font: Theme.Typeface.label(size: 12, weight: active ? .semibold : .medium),
            .foregroundColor: active ? NSColor.controlAccentColor : NSColor.labelColor,
        ])
        let detail: String
        if sourcePixelSize.width > 0, sourcePixelSize.height > 0 {
            let resolved = shown.resolvedSize(sourceWidth: Int(sourcePixelSize.width), sourceHeight: Int(sourcePixelSize.height))
            detail = String(localized: "Resolution: \(shown.shortTag) (\(resolved.width) × \(resolved.height))", bundle: .module)
        } else {
            detail = String(localized: "Resolution: \(shown.shortTag)", bundle: .module)
        }
        button.toolTip = detail
        button.setAccessibilityValue(shown.shortTag)
        button.setAccessibilityHelp(detail)
    }

    private func updateTargetSizeChip() {
        guard let button = targetSizeButton else { return }
        let active = targetSizeMB > 0
        button.contentTintColor = active ? .controlAccentColor : .labelColor
        if active {
            let formatted = RecordingSizeTarget.formatTargetMB(targetSizeMB)
            button.imagePosition = .imageLeading
            button.horizontalPadding = 8
            button.title = formatted
            button.attributedTitle = NSAttributedString(string: formatted, attributes: [
                .font: Theme.Typeface.label(size: 11.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ])
            targetSizeWidth?.isActive = false
            let tip = stopsAtTargetSize
                ? String(localized: "Target file size: \(formatted) (stops automatically at limit)", bundle: .module)
                : String(localized: "Target file size: \(formatted) (report after recording)", bundle: .module)
            button.toolTip = tip
            button.setAccessibilityValue(formatted)
            button.setAccessibilityHelp(tip)
        } else {
            button.imagePosition = .imageOnly
            button.horizontalPadding = 0
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            targetSizeWidth?.isActive = true
            let tip = String(localized: "Target file size: Off", bundle: .module)
            button.toolTip = tip
            button.setAccessibilityValue(String(localized: "Off", bundle: .module))
            button.setAccessibilityHelp(tip)
        }
    }

    @objc private func showResolutionMenu(_ sender: NSButton) {
        makeResolutionMenu().popUp(under: sender)
    }

    func makeResolutionMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "Resolution", bundle: .module)))
        let hasSize = sourcePixelSize.width > 0 && sourcePixelSize.height > 0
        let options = hasSize
            ? RecordingResolution.applicableOptions(forWidth: Int(sourcePixelSize.width), height: Int(sourcePixelSize.height))
            : RecordingResolution.allCases
        let checked = effectiveResolution
        for option in options {
            let title: String
            if hasSize {
                let resolved = option.resolvedSize(sourceWidth: Int(sourcePixelSize.width), sourceHeight: Int(sourcePixelSize.height))
                title = "\(option.shortTag) (\(resolved.width) × \(resolved.height))"
            } else {
                title = option.shortTag
            }
            let item = NSMenuItem(title: title, action: #selector(resolutionChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == checked ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func resolutionChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let chosen = RecordingResolution(rawValue: raw) else { return }
        onResolution?(chosen)
    }

    @objc private func showTargetSizeMenu(_ sender: NSButton) {
        makeTargetSizeMenu().popUp(under: sender)
    }

    func makeTargetSizeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "Target File Size", bundle: .module)))
        var values = RecordingSizeTarget.presetsMB
        if targetSizeMB > 0, !values.contains(targetSizeMB) {
            values.append(targetSizeMB)
            values.sort()
        }
        for megabytes in values {
            let title = megabytes == 0
                ? String(localized: "Off", bundle: .module)
                : RecordingSizeTarget.formatTargetMB(megabytes)
            let item = NSMenuItem(title: title, action: #selector(targetSizeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = megabytes
            item.state = megabytes == targetSizeMB ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let autoStop = NSMenuItem(
            title: String(localized: "Stop Automatically at Limit", bundle: .module),
            action: #selector(targetSizeAutoStopToggled(_:)),
            keyEquivalent: ""
        )
        autoStop.target = self
        autoStop.isEnabled = targetSizeMB > 0
        autoStop.state = stopsAtTargetSize ? .on : .off
        menu.addItem(autoStop)
        return menu
    }

    @objc private func targetSizeChosen(_ sender: NSMenuItem) {
        onTargetSize?(sender.tag, stopsAtTargetSize)
    }

    @objc private func targetSizeAutoStopToggled(_ sender: NSMenuItem) {
        guard targetSizeMB > 0 else { return }
        onTargetSize?(targetSizeMB, !stopsAtTargetSize)
    }

    @objc private func optionFormat(_ item: NSMenuItem) {
        guard RecordingOutput.barChoices.indices.contains(item.tag) else { return }
        onOutput?(RecordingOutput.barChoices[item.tag])
    }

    @objc private func optionToggle(_ item: NSMenuItem) {
        guard Toggle.allCases.indices.contains(item.tag), let button = toggles[Toggle.allCases[item.tag]] else { return }
        toggled(button)
    }

    @objc private func outputClicked(_ sender: NSButton) {
        guard let output = outputs.first(where: { $0.value === sender })?.key else { return }
        // A radio choice: pressing the chosen one again keeps it.
        sender.state = output == self.output ? .on : .off
        onOutput?(output)
    }

    /// Whether Input Monitoring lets the keys be seen; asking for it says nothing about the screen.
    private var keysAllowed: Bool {
        CGPreflightListenEventAccess()
    }

    /// Whether the microphone chosen can be recorded: access not refused. Asked immediately when a microphone
    /// is chosen on the setup bar, or when recording starts (`RecordingCoordinator`).
    private func microphoneAllowed(_ choices: RecordingChoices) -> Bool {
        guard choices.recordsMicrophone else { return true }
        let status = microphoneAuthorizationStatus()
        return status == .authorized || status == .notDetermined
    }

    /// Whether the camera may be shown: checked only once the camera is chosen, since asking starts the
    /// system's capture machinery.
    private func cameraAllowed(_ choices: RecordingChoices) -> Bool {
        guard choices.camera else { return true }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return status == .authorized || status == .notDetermined
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let toggle = toggles.first(where: { $0.value === sender })?.key else { return }
        if toggle == .keystrokes, states[.keystrokes] != true, !keysAllowed {
            // Asked here, before anything records, never once recording has begun: the system's prompt the
            // first time, after that a word on where to turn it on.
            sender.state = .off
            if PermissionCenter.hasAsked(.inputMonitoring) {
                NSSound.beep()
                VoiceOver.announce(String(localized: "Input Monitoring is off. Turn on OhMyShot in System Settings, Privacy and Security, Input Monitoring.", bundle: .module), from: self)
            } else {
                PermissionCenter.markAsked(.inputMonitoring)
                _ = CGRequestListenEventAccess()
            }
            return
        }
        guard toggle == .microphone || toggle == .camera else { return onToggle?(toggle) ?? () }
        // Microphones and cameras are chosen from a menu; the chip shows the choice once it is made.
        sender.state = states[toggle] == true ? .on : .off
        if toggle == .microphone {
            showMicrophoneMenu(from: sender)
        } else {
            makeCameraMenu().popUp(under: sender)
        }
    }

    /// No microphone, or one of the Mac's: the one recorded is checked, the system's default when none was
    /// chosen by name.
    private func showMicrophoneMenu(from button: NSButton) {
        let menu = NSMenu()
        let recording = states[.microphone] == true
        let none = NSMenuItem(title: String(localized: "No Microphone", bundle: .module), action: #selector(microphoneChosen(_:)), keyEquivalent: "")
        none.target = self
        none.state = recording ? .off : .on
        menu.addItem(none)
        menu.addItem(.separator())
        let (devices, defaultID) = Microphones.available()
        if devices.isEmpty {
            if microphoneAuthorizationStatus() == .notDetermined {
                let fallback = NSMenuItem(title: String(localized: "Default Microphone", bundle: .module), action: #selector(microphoneChosen(_:)), keyEquivalent: "")
                fallback.target = self
                fallback.representedObject = ""
                fallback.state = recording ? .on : .off
                menu.addItem(fallback)
            } else {
                let empty = NSMenuItem(title: String(localized: "No microphone found", bundle: .module), action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            }
        }
        let chosen = devices.contains { $0.id == microphoneID } ? microphoneID : defaultID
        for device in devices {
            let item = NSMenuItem(title: device.name, action: #selector(microphoneChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.id == defaultID && microphoneID.isEmpty ? "" : device.id
            item.state = recording && device.id == chosen ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(under: button)
    }

    @objc private func microphoneChosen(_ sender: NSMenuItem) {
        chooseMicrophone(sender.representedObject as? String)
    }

    /// Selects microphone `id` (empty for system default, nil for none). When microphone access has not
    /// been determined yet, requests it immediately before enabling so the live input-level indicator can start.
    func chooseMicrophone(_ id: String?) {
        guard let id else {
            onMicrophone?(nil)
            return
        }
        switch microphoneAuthorizationStatus() {
        case .authorized:
            onMicrophone?(id)
        case .notDetermined:
            let request = requestMicrophoneAccess
            Task { [weak self] in
                guard await request(), let self else { return }
                self.deviceNames = self.deviceNames.filter { !$0.key.hasPrefix("\(Toggle.microphone)-") }
                self.onMicrophone?(id)
            }
        default:
            NSSound.beep()
            VoiceOver.announce(
                String(localized: "Microphone access is off, so the recording would have no microphone sound. Turn on OhMyShot in System Settings, Privacy and Security, Microphone.", bundle: .module),
                from: self
            )
            onMicrophone?(id)
        }
    }

    /// No camera, or one of the Mac's, then the bubble's shape, size, where it is while it shows, and whether it is
    /// mirrored.
    private func makeCameraMenu() -> NSMenu {
        let menu = NSMenu()
        let showing = states[.camera] == true
        let none = NSMenuItem(title: String(localized: "No Camera", bundle: .module), action: #selector(cameraChosen(_:)), keyEquivalent: "")
        none.target = self
        none.state = showing ? .off : .on
        menu.addItem(none)
        menu.addItem(.separator())
        let (devices, defaultID) = Cameras.available()
        if devices.isEmpty {
            let empty = NSMenuItem(title: String(localized: "No camera found", bundle: .module), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        let chosen = devices.contains { $0.id == cameraID } ? cameraID : defaultID
        for device in devices {
            let item = NSMenuItem(title: device.name, action: #selector(cameraChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.id == defaultID && cameraID.isEmpty ? "" : device.id
            item.state = showing && device.id == chosen ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Shape", bundle: .module)))
        for shape in CameraStyle.Shape.allCases {
            let title = shape == .circle ? String(localized: "Circle", bundle: .module) : String(localized: "Rounded Square", bundle: .module)
            let item = NSMenuItem(title: title, action: #selector(cameraShapeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = shape.rawValue
            item.state = cameraStyle.shape == shape ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.sectionHeader(title: String(localized: "Size", bundle: .module)))
        for size in CameraStyle.Size.allCases {
            let title = switch size {
            case .small: String(localized: "Small", bundle: .module)
            case .medium: String(localized: "Medium", bundle: .module)
            case .large: String(localized: "Large", bundle: .module)
            }
            let item = NSMenuItem(title: title, action: #selector(cameraSizeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size.rawValue
            item.state = cameraStyle.size == size ? .on : .off
            menu.addItem(item)
        }
        if showing {
            // Where the bubble is, as dragging it and double-clicking it say with the pointer.
            menu.addItem(.sectionHeader(title: String(localized: "Position", bundle: .module)))
            for corner in CameraBubbleCommand.Corner.allCases {
                let title = switch corner {
                case .topLeft: String(localized: "Top Left", bundle: .module)
                case .topRight: String(localized: "Top Right", bundle: .module)
                case .bottomLeft: String(localized: "Bottom Left", bundle: .module)
                case .bottomRight: String(localized: "Bottom Right", bundle: .module)
                }
                let item = NSMenuItem(title: title, action: #selector(cameraCornerChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = corner.rawValue
                menu.addItem(item)
            }
            let fill = NSMenuItem(title: String(localized: "Fill the Recording", bundle: .module), action: #selector(cameraFillToggled(_:)), keyEquivalent: "")
            fill.target = self
            fill.state = cameraFills() ? .on : .off
            menu.addItem(fill)
        }
        menu.addItem(.separator())
        let mirror = NSMenuItem(title: String(localized: "Mirror", bundle: .module), action: #selector(cameraMirrorToggled(_:)), keyEquivalent: "")
        mirror.target = self
        mirror.state = cameraStyle.mirrored ? .on : .off
        menu.addItem(mirror)
        return menu
    }

    @objc private func cameraChosen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return onCamera?(nil) ?? () }
        // Shown only with access: asked for the first time, refused with a word where to turn it on.
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            onCamera?(id)
        case .notDetermined:
            Task {
                guard await AVCaptureDevice.requestAccess(for: .video) else { return }
                onCamera?(id)
            }
        default:
            // Chosen all the same, so the chip steps back and says where access is turned on; no bubble shows.
            NSSound.beep()
            VoiceOver.announce(String(localized: "Camera access is off. Turn on OhMyShot in System Settings, Privacy and Security, Camera.", bundle: .module), from: self)
            onCamera?(id)
        }
    }

    @objc private func cameraShapeChosen(_ sender: NSMenuItem) {
        guard let shape = (sender.representedObject as? String).flatMap(CameraStyle.Shape.init(rawValue:)) else { return }
        cameraStyle.shape = shape
        onCameraStyle?(cameraStyle)
    }

    @objc private func cameraSizeChosen(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? String).flatMap(CameraStyle.Size.init(rawValue:)) else { return }
        cameraStyle.size = size
        onCameraStyle?(cameraStyle)
    }

    @objc private func cameraCornerChosen(_ sender: NSMenuItem) {
        guard let corner = (sender.representedObject as? String).flatMap(CameraBubbleCommand.Corner.init(rawValue:)) else { return }
        onCameraCommand?(.move(corner))
    }

    @objc private func cameraFillToggled(_ sender: NSMenuItem) {
        onCameraCommand?(.toggleFill)
    }

    @objc private func cameraMirrorToggled(_ sender: NSMenuItem) {
        cameraStyle.mirrored.toggle()
        onCameraStyle?(cameraStyle)
    }

    @objc private func recordClicked() {
        onRecord?()
    }

    @objc private func cancelClicked() {
        onCancel?()
    }
}

#if DEBUG
/// The recording bar alone, for rendering checks.
public enum RecordingBarDemo {
    /// A window behind the desktop picture holding the bar with `choices`, with room for its shadow.
    public static func hiddenWindow(choices: RecordingChoices, recordsWindow: Bool = false, dark: Bool) -> NSWindow {
        let bar = RecordingBar(choices: choices, recordsWindow: recordsWindow)
        bar.stopLevelMonitoring()
        let size = bar.fittingSize
        let room: CGFloat = 24
        let window = debugToolbarRenderWindow(size: size, margin: room, dark: dark)
        let content = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        bar.frame = CGRect(x: room, y: room, width: size.width, height: size.height)
        content.addSubview(bar)
        window.contentView = content
        window.orderFront(nil)
        return window
    }
}
#endif
