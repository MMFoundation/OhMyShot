import Foundation
import OMSCore

/// Edits that can shorten the rolling window or change the running capture.
/// Mute, the HUD, Quick Save and Replay Off deliberately bypass this check.
public enum ReplaySettingsChange: Equatable, Sendable {
    case target(ReplayTargetMode)
    case duration(ReplayDuration)
    case sound(ReplaySound)
    case resolution(RecordingResolution)
    case frameRate(Int)
    case hevc(Bool)
    case cursor(Bool)
    case hideMenuBar(Bool)
    case hideDock(Bool)
    case pauseForLowPower(Bool)
    case microphone(String)

    public func current(in settings: SettingsStore) -> Self {
        switch self {
        case .target: .target(settings.replayTargetMode)
        case .duration: .duration(settings.replayDuration)
        case .sound: .sound(settings.replaySound)
        case .resolution: .resolution(settings.replayResolution)
        case .frameRate: .frameRate(settings.replayFrameRate)
        case .hevc: .hevc(settings.replayPrefersHEVC)
        case .cursor: .cursor(settings.recordingShowsCursor)
        case .hideMenuBar: .hideMenuBar(settings.recordingsHideMenuBar)
        case .hideDock: .hideDock(settings.recordingsHideDock)
        case .pauseForLowPower: .pauseForLowPower(settings.replayPauseInLowPowerMode)
        case .microphone: .microphone(settings.recordingMicrophoneID)
        }
    }

    /// Re-evaluate before applying a deferred change. A different display with the
    /// same number is rejected separately by the coordinator's topology revision.
    public func apply(to settings: SettingsStore) {
        switch self {
        case .target(let mode): settings.replayTargetMode = mode
        case .duration(let duration): settings.replayDuration = duration
        case .sound(let sound): settings.replaySound = sound
        case .resolution(let resolution): settings.replayResolution = resolution
        case .frameRate(let rate): settings.replayFrameRate = rate
        case .hevc(let enabled): settings.replayPrefersHEVC = enabled
        case .cursor(let enabled): settings.recordingShowsCursor = enabled
        case .hideMenuBar(let hidden): settings.recordingsHideMenuBar = hidden
        case .hideDock(let hidden): settings.recordingsHideDock = hidden
        case .pauseForLowPower(let enabled): settings.replayPauseInLowPowerMode = enabled
        case .microphone(let id): settings.recordingMicrophoneID = id
        }
    }

    /// The dictionary contains only buffers with a video frame, including the
    /// first frame with a zero time span. An export already owns its own snapshot.
    public func affectedDisplays(
        in settings: SettingsStore, footage: [UInt32: TimeInterval],
        keeping targets: Set<UInt32> = [], lowPower: Bool
    ) -> Set<UInt32> {
        guard !footage.isEmpty else { return [] }
        if case .target = self { return Set(footage.keys).subtracting(targets) }
        guard self != current(in: settings) else { return [] }
        switch self {
        case .duration(let limit):
            guard limit.seconds < settings.replayDuration.seconds else { return [] }
            return Set(footage.compactMap { $0.value > limit.seconds ? $0.key : nil })
        case .microphone where !settings.replaySound.keepsMicrophone:
            return []
        case .pauseForLowPower(let pause) where !pause || !lowPower:
            return []
        case .frameRate(let rate) where lowPower && min(rate, 30) == min(settings.replayFrameRate, 30):
            return []
        default:
            return Set(footage.keys)
        }
    }
}
