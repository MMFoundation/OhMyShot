import AppKit
import Foundation
import OMSCapture
import OMSCore
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

extension RecordingCoordinator {
    /// The writer supplies the same samples it keeps. Never open a second microphone or silently
    /// change a requested microphone to computer audio when permission is refused.
    func startCaptions(
        on recorder: ScreenRecorder, plan: Plan, source: ScreenCapturer.RecordingSource
    ) async -> RecordingCaptionSession? {
        guard let options = plan.captionSettings, plan.choices.output.hasAudio else { return nil }
        guard let track = options.input.track(microphone: plan.choices.recordsMicrophone, system: plan.choices.recordsSystemAudio) else {
            notice.show(String(localized: "Select an audio source on the recording bar to use live captions."),
                        near: NSEvent.mouseLocation, duration: .seconds(4))
            return nil
        }
        let region = plan.choices.output == .audio ? plan.display.frame : source.frame
        var style = options.sized(for: region)
        if plan.choices.output == .audio { style.includesInVideo = false }
        let panel = RecordingCaptionsPanel(style: style, region: region)
        let captions = RecordingCaptionSession(options: style, panel: panel) { [weak self] message in
            self?.notice.show(message, near: NSEvent.mouseLocation, duration: .seconds(5))
        }
        let audio = await recorder.captionAudio(for: track)
        captions.start(audio: audio, microphone: track == .microphone, recorder: recorder)
        return captions
    }

    /// The uncaptioned staging movie belongs to this draft. Keep it available until the entire
    /// captioned copy passes the same duration and sound checks as a continued recording.
    func renderCaptions(
        _ transcript: RecordingCaptionSession.Transcript?, onto movie: KeptFile, pixelsPerPoint: Double?
    ) async -> (file: KeptFile, failed: Bool) {
        guard let transcript, transcript.options.includesInVideo, movie.pixelWidth > 0 else { return (movie, false) }
        guard !transcript.cues.isEmpty else { return (movie, transcript.incomplete) }
        let destination = movie.url.deletingLastPathComponent().appending(path: "\(UUID().uuidString).mp4")
        do {
            let rendered = try await RecordingFinisher.caption(
                movie.url, cues: transcript.cues, style: transcript.options,
                pixelsPerPoint: pixelsPerPoint ?? 1, to: destination
            )
            try? FileManager.default.removeItem(at: movie.url)
            return (KeptFile(url: rendered.url, pixelWidth: rendered.pixelWidth, pixelHeight: rendered.pixelHeight,
                             duration: rendered.duration, byteCount: rendered.byteCount), transcript.incomplete)
        } catch {
            Log.recording.error("Caption rendering failed: \(Log.kind(of: error), privacy: .public)")
            return (movie, true)
        }
    }

    /// SRT is a separate and explicit export, including for audio-only recordings.
    func offerSubtitles(_ transcript: RecordingCaptionSession.Transcript?, offset: TimeInterval) {
        guard let transcript, transcript.options.offersSubtitles, !transcript.cues.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Save Subtitles")
        panel.nameFieldStringValue = "OhMyShot.srt"
        if let type = UTType(filenameExtension: "srt") { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try RecordingCaption.subtitles(transcript.cues, offset: offset).write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self?.notice.show(String(localized: "Couldn’t save the subtitles."), near: NSEvent.mouseLocation)
            }
        }
    }
}
