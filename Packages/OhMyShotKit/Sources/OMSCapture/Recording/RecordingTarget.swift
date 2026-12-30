import CoreGraphics
import OMSCore

/// What a recording takes: part of a display, a window on its own, or a whole display.
public enum RecordingTarget: Equatable, Sendable {
    /// An area of one display, in AppKit's global space.
    case area(CGRect)
    /// One window, wherever it goes, without what covers it.
    case window(WindowTarget)
    /// The whole display the choice was made on.
    case display
}

/// What the recording bar sets before a recording starts; remembered between recordings. Record Audio takes the sound
/// chosen here too.
public struct RecordingChoices: Equatable, Sendable {
    /// A movie or a GIF (or sound alone, for Record Audio).
    public var output: RecordingOutput
    /// A single continuation produces another video without changing the user's normal format.
    public private(set) var continuesMovie = false

    public mutating func continueMovie() {
        continuesMovie = true
        output = .video
    }

    /// What the Mac plays; never in a GIF.
    public var systemAudio: Bool
    /// The microphone; never in a GIF.
    public var microphone: Bool
    /// Which microphone, by its unique ID; empty for the system's default input.
    public var microphoneID: String
    /// Clicks drawn as the system draws them.
    public var showsClicks: Bool
    /// Show keystrokes over the recording. Only Studio can add them to a window recording.
    public var showsKeystrokes: Bool
    /// Show the camera in a bubble. Only Studio can add it to a window recording.
    public var camera: Bool
    /// Which camera, by its unique ID; empty for the system's default.
    public var cameraID: String
    public var cameraStyle: CameraStyle
    /// Output resolution cap for window and display recordings (`.native` keeps full source pixels).
    public var resolution: RecordingResolution
    /// Optional target file size in decimal megabytes (`0` disables size tracking and limits).
    public var targetSizeMB: Int
    /// Whether recording automatically stops when the live file approaches `targetSizeMB`.
    public var stopsAtTargetSize: Bool
    /// Optional click-to-zoom during recording (up to 10× with sharp text rendering).
    public var clickToZoom: Bool
    /// Zoom factor when click-to-zoom is enabled (1.2× to 10×).
    public var clickZoomScale: Double
    /// Optional continuous follow-mouse camera during recording.
    public var followMouse: Bool
    /// Zoom factor when follow-mouse is enabled (1.2× to 10×).
    public var followZoomScale: Double

    public init(
        output: RecordingOutput = .video, systemAudio: Bool = false, microphone: Bool = false, microphoneID: String = "",
        showsClicks: Bool = false, showsKeystrokes: Bool = false, camera: Bool = false, cameraID: String = "",
        cameraStyle: CameraStyle = CameraStyle(), resolution: RecordingResolution = .native,
        targetSizeMB: Int = 0, stopsAtTargetSize: Bool = false,
        clickToZoom: Bool = false, clickZoomScale: Double = 2.5,
        followMouse: Bool = false, followZoomScale: Double = 2.0
    ) {
        self.output = output
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.microphoneID = microphoneID
        self.showsClicks = showsClicks
        self.showsKeystrokes = showsKeystrokes
        self.camera = camera
        self.cameraID = cameraID
        self.cameraStyle = cameraStyle
        self.resolution = resolution
        self.targetSizeMB = RecordingSizeTarget.clampedMB(targetSizeMB)
        self.stopsAtTargetSize = stopsAtTargetSize
        self.clickToZoom = clickToZoom
        self.clickZoomScale = SettingsStore.clampedRecordingZoom(clickZoomScale)
        self.followMouse = followMouse
        self.followZoomScale = SettingsStore.clampedRecordingZoom(followZoomScale)
    }

    /// Whether cursor-camera effects (click-to-zoom or follow-mouse) apply to this recording.
    public var usesCursorCamera: Bool {
        output != .gif && output.recordsScreen && (clickToZoom || followMouse)
    }

    /// Target file size in decimal bytes, or `0` when disabled.
    public var targetSizeBytes: Int {
        RecordingSizeTarget.bytes(forMB: targetSizeMB)
    }

    /// Whether the recording takes what the Mac plays: chosen, and not a GIF.
    public var recordsSystemAudio: Bool {
        systemAudio && output.hasAudio
    }

    /// Whether the recording takes the microphone: chosen, and not a GIF.
    public var recordsMicrophone: Bool {
        microphone && output.hasAudio
    }

    /// Whether anything is left to record: the screen, or for sound alone, a sound.
    public var recordsAnything: Bool {
        output.recordsScreen || recordsSystemAudio || recordsMicrophone
    }
}

extension RecordingChoices {
    /// Edits shared by the recording setup and the compact window picker.
    enum Change {
        case output(RecordingOutput)
        case toggle(RecordingBar.Toggle)
        case microphone(String?)
        case camera(String?)
        case cameraStyle(CameraStyle)
        case resolution(RecordingResolution)
        case targetSize(mb: Int, stops: Bool)
        case cursorCamera(click: Bool, clickScale: Double, follow: Bool, followScale: Double)
    }

    mutating func apply(_ change: Change) {
        switch change {
        case .output(let output):
            if !continuesMovie { self.output = output }
        case .toggle(let toggle):
            switch toggle {
            case .systemAudio: systemAudio.toggle()
            case .microphone: microphone.toggle()
            case .camera: camera.toggle()
            case .clicks: showsClicks.toggle()
            case .keystrokes: showsKeystrokes.toggle()
            }
        // Choosing none keeps the last device ID for the next time it is enabled.
        case .microphone(let id):
            microphone = id != nil
            if let id { microphoneID = id }
        case .camera(let id):
            camera = id != nil
            if let id { cameraID = id }
        case .cameraStyle(let style): cameraStyle = style
        case .resolution(let resolution): self.resolution = resolution
        case .targetSize(let mb, let stops):
            targetSizeMB = RecordingSizeTarget.clampedMB(mb)
            stopsAtTargetSize = stops
        case .cursorCamera(let click, let clickScale, let follow, let followScale):
            clickToZoom = click
            clickZoomScale = SettingsStore.clampedRecordingZoom(clickScale)
            followMouse = follow
            followZoomScale = SettingsStore.clampedRecordingZoom(followScale)
        }
    }
}
