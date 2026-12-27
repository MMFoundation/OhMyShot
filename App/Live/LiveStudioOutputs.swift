import AppKit
import Foundation
import OMSCore
import OMSLive
import UniformTypeIdentifiers

extension LiveStudioModel {
    var audioBusy: Bool { work[.computer] != nil || work[.microphone] != nil }

    func beginRecording(to url: URL) {
        guard canStart, !recording, !audioBusy else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            notice = String(localized: "Choose a new file name. The existing recording is unchanged.")
            return
        }
        perform(.recording, { [self] in
            try await engine.record(to: url, audio: !enabledAudio.isEmpty || !reconnectable.isEmpty)
            lastRecordingFailed = false
            failedMovieFolder = nil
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
        perform(.recording, { [self] in
            guard await finishMovie() else { throw CocoaError(.fileWriteUnknown) }
        }, failure: String(localized: "Couldn’t finish the recording. Check the file before closing this window."))
    }

    /// The caller shows the exact server and asks for Go Live. Check it again after any Keychain dialog.
    func goLive(profile: LiveProfile, key: String, remember: Bool) {
        guard canStart, !streaming, !audioBusy, (!remember || libraryReadable),
              profile == desk.profile, let destination = profile.destination,
              let approved = desk.program.current, work[.key] == nil else { return }
        perform(.streaming, { [self] in
            let field = Self.credentialField
            let secrets = secrets
            let value = try await Task.detached {
                let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let streamKey: String
                if entered.isEmpty {
                    guard let stored = LiveStreamCredential.read(secrets.secret(field, of: profile.id), for: destination)
                    else { throw LiveEngineError.missingDestination }
                    streamKey = stored
                } else {
                    streamKey = entered
                }
                try LivePublisher.validate(server: destination.server, key: streamKey)
                if remember && !entered.isEmpty {
                    let bound = try LiveStreamCredential.storedValue(key: streamKey, for: destination)
                    try secrets.setSecret(bound, field: field, of: profile.id)
                }
                return streamKey
            }.value
            guard !closing, canStart, approved == desk.program.current, profile == desk.profile,
                  !Task.isCancelled else { throw CancellationError() }
            try await engine.publish(to: destination, key: value, audio: !enabledAudio.isEmpty || !reconnectable.isEmpty)
            streaming = true
            updateEngine()
        }, failure: String(localized: "Couldn’t start the stream. Check the stream key, Keychain access, program and encoder."))
    }

    func forgetKey(for profile: LiveProfile, removingProfile: Bool = false) {
        guard !locked, !removingProfile || desk.library.profiles.count > 1 else { return }
        perform(.key, { [self] in
            let field = Self.credentialField
            let secrets = secrets
            let removed = await Task.detached { secrets.removeSecretIfPresent(field, of: profile.id) }.value
            guard removed else { throw LiveEngineError.missingDestination }
            if removingProfile { removeProfileAfterKeyDeletion(profile.id) }
        }, failure: String(localized: "Keychain couldn’t remove the key. The profile is unchanged."))
    }

    func endStream() {
        guard streaming else { return }
        perform(.streaming, { [self] in
            defer { streaming = false; updateEngine() }
            try await engine.stopStreaming()
        }, failure: String(localized: "The stream stopped with an encoder error."))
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
        engine.stopForPrivacy()
        clearSensitivePreview()
        hub.stopAll()
        camera.stop()
    }

    func shutdown() async -> Bool {
        if let shutdownTask { return await shutdownTask.value }
        closing = true
        stopForPrivacy()
        let task = Task { [self] in
            let pending = work
            for (action, job) in pending where action != .recording && action != .streaming && action != .key { job.cancel() }
            // An output can be starting or finishing. Its own job is the authoritative result.
            // An existing stream is already cut and no pending start can pass the engine's terminal gate.
            let movieJob = pending[.recording]
            let streamJob = pending[.streaming]
            if recording && movieJob == nil { _ = await finishMovie() }
            if streaming && streamJob == nil { try? await engine.stopStreaming(); streaming = false }
            await movieJob?.value
            await streamJob?.value
            await pending[.key]?.value
            if recording { _ = await finishMovie() }
            if streaming { try? await engine.stopStreaming() }
            engine.clearPreview()
            sendingCamera = false
            streaming = false
            return !lastRecordingFailed
        }
        shutdownTask = task
        return await task.value
    }
}
