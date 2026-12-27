import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import OMSCapture
import OMSCore
import OMSLive
import SwiftUI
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
        precondition(model.recording)
        profile.destination = .youtube
        model.saveProfile(profile)
        var resized = profile
        resized.format.width = 960
        model.saveProfile(resized)
        precondition(model.desk.profile == profile && model.recording && !model.streaming)
        try await wait { model.monitor.movieDuration > 0.35 }
        model.take(duration: 0.25)
        try await wait { !model.transitioning && model.monitor.movieDuration > 0.85 }
        precondition(model.desk.program.current == model.desk.preview)
        model.endRecording()
        await model.work[.recording]?.value
        precondition(!model.recording && model.savedFile == file)
        let duration = try await AVURLAsset(url: file).load(.duration)
        precondition(duration.seconds > 0.7)
        let document = String(decoding: defaults.data(forKey: LiveStudioModel.defaultsKey)!, as: UTF8.self)
        precondition(!document.contains(key) && !document.contains(first.lastPathComponent) && !document.contains(folder.path))
        window.performClose(nil)
        try await wait { closed }
        precondition(model.hub.frames().isEmpty)
        let reopened = LiveStudioModel(defaults: defaults, secrets: secrets)
        precondition(reopened.desk.library == model.desk.library)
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
        print("Live Production loaded two private pictures, took and dissolved scenes, saved the movie, and reopened offline.")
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
