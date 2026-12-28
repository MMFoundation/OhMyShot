import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSLive
import SwiftUI
import Synchronization
@testable import OhMyShot

/// Drive the real desk with temporary pictures, defaults and a private secret store. No device or account access.
@main @MainActor
enum LiveProductionChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let id = "LiveDesk-\(UUID())"
        let folder = FileManager.default.temporaryDirectory.appending(path: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let defaults = UserDefaults(suiteName: id)!
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        let secrets = InMemorySecretStore()
        let model = LiveStudioModel(defaults: defaults, secrets: secrets)
        var closed = false
        let studio = LiveStudioWindow(model: model) { closed = true }
        guard let window = studio.window, let view = window.contentView else { preconditionFailure("Missing desk") }
        precondition(window.identifier == WindowCatalog.privateMonitorID)
        precondition(!model.active && !model.canStart && model.hub.frames().isEmpty)
        precondition(!model.camera.isAvailable && model.camera.availability == .missingExtension)
        try await checkManualScreenshots(window: window, model: model)
        var profile = LiveProfile(name: "Test", format: LiveFormat(width: 640, height: 360))
        model.saveProfile(profile)
        let key = UUID().uuidString
        let stored = try LiveStreamCredential.storedValue(key: key, for: .youtube)
        try secrets.setSecret(stored, field: LiveStudioModel.credentialField, of: profile.id)
        model.forgetKey(for: profile)
        await model.work[.key]?.value
        precondition(secrets.count == 0)

        let first = folder.appending(path: "Private first input.png")
        let second = folder.appending(path: "Private second input.png")
        try picture(.systemRed, at: first)
        try picture(.systemBlue, at: second)
        try await connect(first, to: model)
        try await wait { model.canTake }
        model.take(duration: 0)
        try await wait { model.canStart }
        let original = model.desk.preview
        model.edit { $0.duplicateScene(name: "Second") }
        precondition(!model.canTake && model.previewFrame == nil)
        try await connect(second, to: model, replacing: model.desk.preview.layers[0].id)
        precondition(model.desk.program.current == original && model.desk.preview != original)
        precondition(model.hub.frames().count == 2)
        try await wait { model.previewFrame != nil && model.programFrame != nil && model.canTake }
        try await checkLayerAdjustments(model)
        window.setContentSize(NSSize(width: 1040, height: 720))
        view.layoutSubtreeIfNeeded()
        precondition(view.bounds.width > 900 && view.bounds.height > 600)
        if let directory = ProcessInfo.processInfo.environment["OMS_LIVE_CHECK_IMAGES"] {
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.alphaValue = 0
            window.orderBack(nil)
            for width in [970, 1120] {
                window.setContentSize(NSSize(width: width, height: width == 970 ? 660 : 760))
                view.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                let bounds = view.bounds
                guard let layer = view.layer,
                      let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { preconditionFailure("Missing live desk backing layer") }
                context.setFillColor(window.backgroundColor.cgColor)
                context.fill(bounds)
                context.saveGState()
                if layer.isGeometryFlipped {
                    context.translateBy(x: 0, y: bounds.height)
                    context.scaleBy(x: 1, y: -1)
                }
                layer.render(in: context)
                context.restoreGState()
                // A video layer is composited separately by macOS. Read its own last presented buffer.
                let screens = surfaces(view)
                precondition(screens.count == 2 && !WindowCatalog.standardWindowIDs().contains(CGWindowID(window.windowNumber)))
                let ci = CIContext()
                for screen in screens {
                    let renderer = screen.video.sampleBufferRenderer
                    guard let displayed = renderer.displayedPixelBuffer() else {
                        preconditionFailure("The output monitor did not present its picture")
                    }
                    let input = CIImage(cvPixelBuffer: displayed)
                    var frame = screen.convert(screen.bounds, to: view)
                    if view.isFlipped { frame.origin.y = bounds.height - frame.maxY }
                    precondition(input.extent.size == CGSize(width: 640, height: 360))
                    if let image = ci.createCGImage(input, from: input.extent) { context.draw(image, in: frame) }
                }
                let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
                let output = URL(filePath: directory).appending(path: "desk-\(width).png")
                try bitmap.representation(using: .png, properties: [:])?.write(to: output)
            }
        }

        let file = folder.appending(path: "Movie.mov")
        model.beginRecording(to: file)
        await model.work[.recording]?.value
        precondition(model.recording && model.hasActivePictureOutput && !model.isSendingStreamVideo)
        profile.destination = .youtube
        model.saveProfile(profile)
        var resized = profile
        resized.format.width = 960
        model.saveProfile(resized)
        precondition(model.desk.profile == profile && model.recording && !model.streaming)
        try await wait { model.monitor.movieDuration > 0.35 }
        try await checkMinimizedRecording(studio, window: window)
        model.take(duration: 0.25)
        try await wait { !model.transitioning && model.monitor.movieDuration > 0.85 }
        precondition(model.desk.program.current == model.desk.preview)
        precondition(model.videoStatus.programPreviousScene == nil && model.canStart)
        model.endRecording()
        await model.work[.recording]?.value
        precondition(!model.recording && model.savedFile == file)
        let duration = try await AVURLAsset(url: file).load(.duration)
        precondition(duration.seconds > 0.7)
        try await checkFailedMovieFolder(model, folder: folder)
        let resumed = folder.appending(path: "Retry.mov")
        model.beginRecording(to: resumed)
        await model.work[.recording]?.value
        try await wait { model.monitor.movieDuration > 0.3 }
        model.endRecording()
        await model.work[.recording]?.value
        precondition(!model.canOpenRecordingFolder && model.savedFile == resumed)
        try await checkInterruptedDissolve(model, target: original)
        let document = String(decoding: defaults.data(forKey: LiveStudioModel.defaultsKey)!, as: UTF8.self)
        precondition(!document.contains(key) && !document.contains(first.lastPathComponent) && !document.contains(folder.path))
        model.layer(model.desk.preview.layers[0].id, adjusting: true) { $0.opacity = 0.7 }
        window.performClose(nil)
        try await wait { closed }
        precondition(model.hub.frames().isEmpty)
        let reopened = LiveStudioModel(defaults: defaults, secrets: secrets)
        precondition(reopened.desk.library == model.desk.library)
        precondition(reopened.desk.preview.layers[0].opacity == 0.7)
        precondition(reopened.desk.program.current == nil && !reopened.active && reopened.hub.frames().isEmpty)
        precondition(reopened.titles.isEmpty && reopened.enabledAudio.isEmpty && !reopened.canStart)
        precondition(reopened.polling == nil)
        try secrets.setSecret(stored, field: LiveStudioModel.credentialField, of: profile.id)
        reopened.forgetKey(for: profile, removingProfile: true)
        let stopped = await reopened.shutdown()
        precondition(stopped && secrets.count == 0)
        let afterDeletion = LiveStudioModel(defaults: defaults, secrets: secrets)
        precondition(!afterDeletion.desk.library.profiles.contains { $0.id == profile.id })
        try await closeDuringFailedSave(model: afterDeletion, image: first, directory: folder)
        try await checkStreamApproval(first, second, folder: folder)
        print("Live Production loaded two private pictures, took and dissolved scenes, saved the movie, and reopened offline.")
    }

    private static func checkLayerAdjustments(_ model: LiveStudioModel) async throws {
        let key = LiveStudioModel.defaultsKey
        let original = model.desk.preview.layers[0]
        let program = model.desk.program.current
        let before = model.defaults.data(forKey: key)
        for step in 1...60 {
            model.layer(original.id, adjusting: true) { $0.opacity = Double(step) / 100 }
        }
        precondition(model.desk.preview.layers[0].opacity == 0.6 && model.desk.program.current == program)
        precondition(model.defaults.data(forKey: key) == before)
        model.finishLayerAdjustments()
        let saved = try JSONDecoder().decode(LiveLibrary.self, from: model.defaults.data(forKey: key)!)
        precondition(saved == model.desk.library)
        // Cancel puts the original geometry back, including across a later sheet dismissal.
        model.layer(original.id, adjusting: true) { $0.opacity = 0.4 }
        model.layer(original.id) { $0.opacity = original.opacity }
        model.finishLayerAdjustments()
        let restored = try JSONDecoder().decode(LiveLibrary.self, from: model.defaults.data(forKey: key)!)
        precondition(restored == model.desk.library && model.desk.preview.layers[0] == original)
        try await wait { model.previewFrame != nil && model.canTake }
    }

    private static func checkMinimizedRecording(_ studio: LiveStudioWindow, window: NSWindow) async throws {
        let model = studio.model
        let changed = Mutex(false)
        withObservationTracking {
            _ = model.canStart
            _ = model.canTake
        } onChange: { changed.withLock { $0 = true } }
        let previous = model.programFrame?.revision
        try await wait { model.programFrame != nil && model.programFrame?.revision != previous }
        precondition(!changed.withLock { $0 }, "New pixels alone must not invalidate the output controls")
        studio.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification, object: window))
        precondition(changed.withLock { $0 } && model.previewFrame == nil && model.programFrame == nil)
        let hiddenAt = model.monitor.movieDuration
        try await wait { model.monitor.movieDuration > hiddenAt + 0.25 }
        precondition(model.recording && model.hasActivePictureOutput && !model.canStart && !model.canTake)
        precondition(model.renderedPreview == nil && model.monitor.program == nil)
        studio.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification, object: window))
        try await wait { model.canStart && model.canTake }
        precondition(model.programFrame?.revision != previous)
        print("Minimized desk released both pictures, continued recording and restored fresh monitors.")
    }

    private static func checkInterruptedDissolve(_ model: LiveStudioModel, target: LiveScene) async throws {
        let previous = model.desk.program.current
        model.edit { $0.select(target.id) }
        try await wait { model.canTake }
        model.take(duration: 2)
        try await wait { model.videoStatus.programPreviousScene == previous && model.programFrame != nil }
        precondition(model.transitioning && !model.canStart)
        let mixed = model.programFrame?.revision
        model.take(duration: 0)
        precondition(!model.transitioning && model.programFrame == nil && !model.canStart)
        try await wait { model.canStart && model.programFrame != nil }
        precondition(model.programFrame?.revision != mixed && model.videoStatus.programPreviousScene == nil)
        print("Interrupted dissolve rejected the mixed picture until a clean Program frame arrived.")
    }

    private static func checkManualScreenshots(window: NSWindow, model: LiveStudioModel) async throws {
        let oldFrame = window.frame
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.alphaValue = 0
        window.orderBack(nil)
        let camera = NSWindow(contentViewController: NSHostingController(rootView: LiveCameraSheet(model: model)))
        let credentials = NSWindow(contentRect: .init(x: 0, y: 0, width: 250, height: 100),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        for child in [camera, credentials] {
            child.alphaValue = 0
            child.setFrameOrigin(window.frame.origin)
            window.addChildWindow(child, ordered: .above)
            child.orderBack(nil)
            child.contentView?.layoutSubtreeIfNeeded()
        }
        defer {
            for child in [camera, credentials] { window.removeChildWindow(child); child.orderOut(nil) }
            window.orderOut(nil)
            window.alphaValue = 1
            window.setFrame(oldFrame, display: false)
        }
        try await wait { camera.identifier == WindowCatalog.cameraSetupID }
        let ids = Set([window, camera, credentials].map { CGWindowID($0.windowNumber) })
        let manual = CaptureFollowUp.none.manualScreenshotWindowIDs
        precondition(ids.count == 3 && manual.intersection(ids) == [CGWindowID(window.windowNumber), CGWindowID(camera.windowNumber)])
        precondition(CaptureFollowUp(isManualScreenshot: false).manualScreenshotWindowIDs.isEmpty)
        precondition(WindowCatalog.standardWindowIDs().isDisjoint(with: ids))
        camera.contentViewController = nil
        camera.contentView = NSView()
        try await wait { camera.identifier != WindowCatalog.cameraSetupID }
        precondition(!CaptureFollowUp.none.manualScreenshotWindowIDs.contains(CGWindowID(camera.windowNumber)))
    }

    private static func checkFailedMovieFolder(_ model: LiveStudioModel, folder: URL) async throws {
        let output = folder.appending(path: "Bad-\(UUID()).mov")
        let stream = model.streamSession
        model.beginRecording(to: output)
        await model.work[.recording]?.value
        try await wait { model.recording && model.monitor.movieDuration > 0.3 }
        try FileManager.default.moveItem(at: output, to: folder.appending(path: "Kept-\(UUID()).mov"))
        let replacement = Data("unrelated replacement".utf8)
        try replacement.write(to: output, options: .withoutOverwriting)
        model.endRecording()
        await model.work[.recording]?.value
        precondition(model.canOpenRecordingFolder && model.savedFile == nil && !model.recording)
        var opened: [URL] = []
        model.openRecordingFolder { opened.append($0); return true }
        let remaining = try Data(contentsOf: output)
        precondition(opened.map(\.path) == [folder.path] && remaining == replacement)
        precondition(model.streamSession === stream && !model.closing)
    }

    private static func closeDuringFailedSave(model: LiveStudioModel, image: URL, directory: URL) async throws {
        let output = directory.appending(path: "New.mov")
        try await connect(image, to: model)
        try await wait { model.canTake }
        model.take(duration: 0)
        try await wait { model.canStart }
        model.beginRecording(to: output)
        await model.work[.recording]?.value
        try await wait { model.monitor.movieDuration > 0.3 }
        try FileManager.default.moveItem(at: output, to: directory.appending(path: "Kept.mov"))
        let replacement = Data("another file".utf8)
        try replacement.write(to: output, options: .withoutOverwriting)
        model.endRecording()
        let result = await model.shutdown()
        let actual = try Data(contentsOf: output)
        precondition(!result && actual == replacement && model.failedMovieFolder != nil)
        precondition(model.monitor.preview == nil && model.monitor.program == nil)
    }

    private static func surfaces(_ view: NSView) -> [LiveVideoSurface.Surface] {
        if let surface = view as? LiveVideoSurface.Surface { return [surface] }
        return view.subviews.flatMap { surfaces($0) }
    }

    private static func connect(_ image: URL, to model: LiveStudioModel, replacing: UUID? = nil) async throws {
        model.connect(title: image.lastPathComponent, replacing: replacing) { id in
            try await model.hub.startImage(at: image, id: id)
        }
        await model.work[.video]?.value
        precondition(model.titles.values.contains(image.lastPathComponent))
    }

    private static func picture(_ color: NSColor, at file: URL) throws {
        let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try data.write(to: file, options: .withoutOverwriting)
    }

    private static func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Live Production timed out")
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Two independently blocked reads. The optional loopback test exercises three writes in order:
/// a refusal, a successful retry and a delayed replacement followed by Forget.
private final class DelayedStreamSecrets: SecretStore {
    let memory = InMemorySecretStore()
    let reads = Mutex(0)
    let writes = Mutex(0)
    let deletedValue = Mutex<String?>(nil)
    let allowReads = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    let allowWrite = DispatchSemaphore(value: 0)

    func secret(_ field: String, of id: UUID) -> String? {
        let index = reads.withLock { count in defer { count += 1 }; return count }
        if allowReads.indices.contains(index) {
            precondition(allowReads[index].wait(timeout: .now() + 20) == .success)
        }
        return memory.secret(field, of: id)
    }

    func setSecret(_ value: String, field: String, of id: UUID) throws {
        let index = writes.withLock { count in count += 1; return count }
        if index == 1 { throw CocoaError(.fileWriteNoPermission) }
        if index == 3 { precondition(allowWrite.wait(timeout: .now() + 20) == .success) }
        try memory.setSecret(value, field: field, of: id)
    }

    func removeSecret(_ field: String, of id: UUID) {
        deletedValue.withLock { $0 = memory.secret(field, of: id) }
        memory.removeSecret(field, of: id)
    }
}

extension LiveProductionChecks {
    private static func checkStreamApproval(_ background: URL, _ overlay: URL, folder: URL) async throws {
        let suite = "StreamApproval-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DelayedStreamSecrets()
        let model = LiveStudioModel(defaults: defaults, secrets: store)
        var profile = LiveProfile(name: "Private streaming profile", format: LiveFormat(width: 640, height: 360),
                                  destination: LiveDestination("rtmp://127.0.0.1/live"))
        let field = LiveStudioModel.credentialField
        let saved = try LiveStreamCredential.storedValue(key: UUID().uuidString, for: profile.destination!)
        try store.memory.setSecret(saved, field: field, of: profile.id)
        model.saveProfile(profile)
        try await connect(background, to: model)
        try await connect(overlay, to: model)
        let foreground = model.desk.preview.layers.last!
        model.layer(foreground.id) { $0.frame = CGRect(x: 0, y: 0, width: 1, height: 1) }
        try await wait { model.canTake }
        model.take(duration: 0)
        try await wait { model.canStart }
        let movie = folder.appending(path: "Continuous.mov")
        model.beginRecording(to: movie)
        await model.work[.recording]?.value
        try await wait { model.monitor.movieDuration > 0.1 }
        precondition(model.recording && model.canEditServer)
        var changed = profile
        changed.destination = LiveDestination("rtmp://127.0.0.1/changed")
        precondition(model.acceptsProfile(changed))
        changed.format.framesPerSecond = 60
        precondition(!model.acceptsProfile(changed))

        model.edit { $0.duplicateScene(name: "Private preview") }
        try await connect(overlay, to: model, replacing: model.desk.preview.layers.last!.id)
        let privateID = model.desk.preview.layers.last!.sourceID
        model.goLive(profile: profile, key: "", remember: false)
        try await wait { store.reads.withLock { $0 == 1 } }
        let first = model.work[.streaming]!
        precondition(model.canStopStream && model.isPreparingStream && !model.streaming && !model.canTake)
        model.endStream()
        precondition(first.isCancelled && !model.canStopStream && model.recording)
        model.goLive(profile: profile, key: "", remember: false)
        try await wait { store.reads.withLock { $0 == 2 } }
        let second = model.work[.streaming]!
        let currentID = model.streamSession!.attempt.id
        store.allowReads[0].signal()
        await first.value
        model.hub.stop(privateID)
        model.hub.onFailure?(privateID)
        precondition(model.streamSession?.attempt.id == currentID && model.work[.streaming] != nil)
        precondition(model.notices[.stream] == nil && model.isPreparingStream)

        // The full-screen foreground disappears. A healthy lower layer is still completely covered.
        model.hub.stop(foreground.sourceID)
        model.hub.onFailure?(foreground.sourceID)
        store.allowReads[1].signal()
        await second.value
        try await wait { model.canStart && model.missingProgramSources == [foreground.sourceID] }
        precondition(model.streamSession == nil && model.notices[.stream] != nil && model.recording)
        let candidate = UUID().uuidString
        model.goLive(profile: profile, key: candidate, remember: true)
        precondition(model.streamSession == nil)
        model.goLive(profile: profile, key: candidate, remember: true, acknowledgedMissing: [privateID])
        precondition(model.streamSession == nil)
        let missing = model.missingProgramSources
        model.goLive(profile: profile, key: candidate, remember: true, acknowledgedMissing: missing)
        precondition(model.isPreparingStream && model.notices[.stream] == nil)
        model.endStream()
        model.goLive(profile: profile, key: "invalid key", remember: true, acknowledgedMissing: missing)
        await model.work[.streaming]?.value
        precondition(model.notices[.stream] != nil && model.streamSession == nil)
        precondition(store.writes.withLock { $0 == 0 } && store.memory.secret(field, of: profile.id) == saved)

        let interop = ProcessInfo.processInfo.environment["OMSLIVE_TEST_INTEROP"] == "1"
        if interop {
            for index in 1...3 {
                profile.destination = LiveDestination("rtmp://127.0.0.1:\(try loopbackPort())/live")
                model.saveProfile(profile)
                precondition(model.desk.profile == profile && model.recording)
                try await checkStreamReceiver(model, profile: profile, store: store, candidate: candidate,
                                              folder: folder, index: index)
                let value = store.memory.secret(field, of: profile.id)
                if index == 1 { precondition(value == saved) }
                if index == 2 { precondition(LiveStreamCredential.read(value, for: profile.destination!) == candidate) }
            }
        }
        model.endRecording()
        await model.work[.recording]?.value
        let expectedMovie = interop ? folder.appending(path: "After Failure.mov") : movie
        precondition(model.savedFile == expectedMovie)
        if interop {
            // A delayed Save must never recreate the credential after Forget returns.
            model.forgetKey(for: profile)
            precondition(model.work[.key] != nil)
            store.allowWrite.signal()
            await model.work[.key]?.value
            let deleted = store.deletedValue.withLock { $0 }
            precondition(LiveStreamCredential.read(deleted, for: profile.destination!) == candidate)
            precondition(store.writes.withLock { $0 == 3 } && store.memory.count == 0)
            try store.memory.setSecret(saved, field: field, of: profile.id)
        }
        try await wait { model.canStart }
        model.goLive(profile: profile, key: candidate, remember: true, acknowledgedMissing: missing)
        precondition(model.isPreparingStream)
        let closed = await model.shutdown()
        precondition(closed && model.streamSession == nil && store.memory.secret(field, of: profile.id) == saved)
        print("Stream approval: canceled stale reads, rechecked Program inputs and preserved the saved key on abort.")
    }

    private static func loopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var size = socklen_t(address.sin_len)
        let assigned = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, size) == 0 && getsockname(descriptor, $0, &size) == 0
            }
        }
        guard assigned else { throw POSIXError(.EADDRNOTAVAIL) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func checkStreamReceiver(_ model: LiveStudioModel, profile: LiveProfile,
                                             store: DelayedStreamSecrets, candidate: String, folder: URL, index: Int) async throws {
        let file = folder.appending(path: "Generated-\(index).flv")
        let server = profile.destination!.server.absoluteString
        let receiver = Process()
        receiver.executableURL = URL(filePath: "/usr/bin/env")
        receiver.arguments = ["ffmpeg", "-nostdin", "-loglevel", "error", "-listen", "1", "-timeout", "8",
                              "-i", server, "-c", "copy", file.path]
        receiver.standardError = FileHandle.nullDevice
        receiver.standardOutput = FileHandle.nullDevice
        try receiver.run()
        defer { if receiver.isRunning { receiver.terminate() } }
        try await Task.sleep(for: .milliseconds(350))
        model.goLive(profile: profile, key: candidate, remember: true, acknowledgedMissing: model.missingProgramSources)
        try await wait {
            model.monitor.hasSentVideo && (model.streamReport?.sending ?? 0) > 0.6
                && store.writes.withLock { $0 == index }
                && (model.notices[.credential] != nil) == (index == 1)
        }
        precondition(model.streaming && model.recording && model.monitor.streamAccepted && model.canTake)
        precondition(model.isSendingStreamVideo)
        precondition(model.notices[.stream] == nil && model.notices[.desk] != nil)
        precondition(model.streamStatusTitle == String(localized: "Live"))
        let summary = model.streamReport!.summary
        precondition(!summary.contains(server) && !summary.contains(candidate) && !summary.contains(profile.name))
        precondition(!String(decoding: model.defaults.data(forKey: LiveStudioModel.defaultsKey)!, as: UTF8.self).contains(candidate))
        if index == 3 {
            model.endRecording()
            await model.work[.recording]?.value
            precondition(model.streaming && model.savedFile != nil)
            try await checkFailedMovieFolder(model, folder: folder)
            precondition(model.isSendingStreamVideo && model.canStopStream)
            model.beginRecording(to: folder.appending(path: "After Failure.mov"))
            await model.work[.recording]?.value
            try await wait { model.recording && model.monitor.movieDuration > 0.3 }
        }
        model.endStream()
        precondition(model.isStoppingStream && !model.canStopStream && model.streamStatusTitle == String(localized: "Stopping…"))
        precondition(!model.isSendingStreamVideo && model.hasActivePictureOutput)
        await model.work[.streaming]?.value
        precondition(!model.streaming && model.recording && model.streamReport?.firstVideoMS != nil)
        try await wait { !receiver.isRunning }
        precondition(receiver.terminationStatus == 0)
        let decoder = Process()
        decoder.executableURL = URL(filePath: "/usr/bin/env")
        decoder.arguments = ["ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-i", file.path,
                             "-map", "0:v:0", "-f", "null", "-"]
        try decoder.run()
        try await wait { !decoder.isRunning }
        precondition(decoder.terminationStatus == 0)
        if index == 3 {
            print("Stream loopback: verified video, independent movie, scoped warnings and a redacted summary.")
        }
    }
}
