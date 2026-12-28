import AppKit
import Foundation
import OMSCore
import OMSLive
import UniformTypeIdentifiers

extension LiveStudioModel {
    var audioBusy: Bool { work[.computer] != nil || work[.microphone] != nil }
    static var incompleteRecordingMessage: String {
        String(localized: "The local recording may be incomplete. Check the file in its recording folder.")
    }

    // Never select the file by name after a writer failure. A different file
    // may now occupy that path. This action must leave all live outputs alone.
    var canOpenRecordingFolder: Bool {
        failedMovieFolder != nil && notices[.incompleteMovie] != nil
    }

    func openRecordingFolder(using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        guard canOpenRecordingFolder, let folder = failedMovieFolder else { return }
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              open(folder) else {
            notices[.incompleteMovie] = String(localized: "The recording may be incomplete. Its folder could not be opened.")
            return
        }
    }

    func beginRecording(to url: URL) {
        guard canStart, !recording, !audioBusy else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            notices[.recording] = String(localized: "Choose a new file name. The existing recording is unchanged.")
            return
        }
        perform(.recording, { [self] in
            try await engine.record(to: url, audio: !enabledAudio.isEmpty || !reconnectable.isEmpty)
            lastRecordingFailed = false
            failedMovieFolder = nil
            notices[.incompleteMovie] = nil
            movieURL = url
            savedFile = nil
            recording = true
            updateEngine()
        }, failure: String(localized: "Couldn’t start recording. Check the folder, free space and encoder."))
    }

    private func finishMovie() async -> Bool {
        if let recordingFinish { return await recordingFinish.value }
        guard recording else { return !lastRecordingFailed }
        let task = Task { [self] in
            defer {
                recording = false
                movieURL = nil
                recordingFinish = nil
                updateEngine()
            }
            do {
                try await engine.stopRecording()
                savedFile = movieURL
                return true
            } catch {
                lastRecordingFailed = true
                failedMovieFolder = movieURL?.deletingLastPathComponent()
                return false
            }
        }
        recordingFinish = task
        return await task.value
    }

    func endRecording() {
        guard recording else { return }
        engine.requestStopRecording()
        perform(.recording, { [self] in
            if !(await finishMovie()), !closing { notices[.incompleteMovie] = Self.incompleteRecordingMessage }
        }, failure: Self.incompleteRecordingMessage)
    }

    func manageCamera(install: Bool) {
        guard !sendingCamera else { return }
        perform(.camera, { [self] in
            defer { installedCamera = camera.isInstalled }
            if install { try await camera.install() }
            else { try await camera.uninstall() }
        }, failure: String(localized: "Check the camera extension in System Settings and try again."))
    }

    func startCamera() {
        guard canStart, !sendingCamera, camera.isAvailable else { return }
        perform(.camera, { [self] in
            try camera.start()
            sendingCamera = true
            engine.setCameraEnabled(true)
            updateEngine()
        }, failure: String(localized: "Couldn’t start the virtual camera. Check that its extension is enabled."))
    }

    func stopCamera() {
        engine.setCameraEnabled(false)
        camera.stop()
        sendingCamera = false
        updateEngine()
    }

    func stopOutputs() {
        endStream()
        endRecording()
        if sendingCamera { stopCamera() }
    }

    /// Revoke the outputs synchronously. A pending Keychain or permission dialog cannot delay privacy stops.
    func stopForPrivacy() {
        guard !closing else { return }
        closing = true
        engine.stopForPrivacy()
        endStream()
        for (action, job) in work where action != .recording && action != .streaming && action != .key { job.cancel() }
        clearSensitivePreview()
        hub.stopAll()
        camera.stop()
        finishLayerAdjustments()
    }

    func shutdown() async -> Bool {
        if let shutdownTask { return await shutdownTask.value }
        stopForPrivacy()
        let task = Task { [self] in
            let pending = work
            // An output can be starting or finishing. Its own job is the authoritative result.
            // An existing stream is already cut and no pending start can pass the engine's terminal gate.
            let movieJob = pending[.recording]
            let streamJob = pending[.streaming]
            if recording && movieJob == nil { _ = await finishMovie() }
            await movieJob?.value
            await streamJob?.value
            await pending[.key]?.value
            if recording { _ = await finishMovie() }
            for job in Array(keyWrites.values) { await job.task.value }
            engine.clearPreview()
            sendingCamera = false
            return !lastRecordingFailed
        }
        shutdownTask = task
        return await task.value
    }
}
