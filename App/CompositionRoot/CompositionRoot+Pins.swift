import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// What a picture pin's menu does, and pinning files and what the clipboard holds.
extension CompositionRoot {
    /// What a picture pin's menu does; text and color pins copy their own values.
    func makePinActions() -> PinController.Actions {
        let copy: (PinController.Pin) async -> Bool = { [weak self] pin in
            guard let self, case .image(let image, let scale) = pin.content else { return false }
            let profile = profile(of: pin)
            return await files.copy(.init(image), png: nil, name: String(localized: "Pin"), scale: Double(scale),
                                    withFile: profile != nil, profile: profile)
        }
        return PinController.Actions(
            copy: { pin in Task { _ = await copy(pin) } },
            save: { [weak self] pin in
                guard let self, case .image(_, let scale) = pin.content else { return }
                let input = unchangedCapture(of: pin).map { HistorySaveBatch.Input($0, in: history) }
                let done = beginCaptureWrite(input?.entry.id)
                let output = profile(of: pin)?.output ?? files.output
                Task {
                    defer { done() }
                    if let input, input.isCurrent(in: history) {
                        let entry = input.entry
                        let result = await files.saveScreenshot(fileAt: history.fileURL(for: entry), entry: entry, asks: true, output: output)
                        finishPinSave(result, source: input)
                    } else {
                        guard let picture = await self.ownPicture(of: pin) else { return }
                        let result = await files.saveScreenshot(.init(picture), scale: Double(scale), asks: true, output: output)
                        finishPinSave(result, source: nil)
                    }
                }
            },
            saveAs: { [weak self] pin in self?.savePinAs(pin) },
            annotate: { [weak self] pin in
                guard let self, case .image(let image, let scale) = pin.content else { return }
                if let entry = unchangedCapture(of: pin) {
                    annotations.annotate(entry, scale: scale)
                } else {
                    Task {
                        _ = await self.addToEditor(image: image, scale: scale, pixelsPerPoint: Double(scale), name: String(localized: "Pin"),
                                                   originatingPinID: pin.id, profile: self.profile(of: pin))
                    }
                }
            },
            recognizeText: { [weak self] pin in
                guard case .image(let image, let scale) = pin.content else { return }
                self?.textCapture.openPanel(image: image, scale: scale, source: String(localized: "Pin"))
            },
            translate: { [weak self] pin in
                guard case .image(let image, let scale) = pin.content else { return }
                self?.textCapture.openPanel(image: image, scale: scale, source: String(localized: "Pin"), translating: true)
            },
            fileForDrag: { [weak self] pin in
                guard let self, case .image(let image, let scale) = pin.content else { return nil }
                if case .file = pin.origin, pin.pinnedAt != .distantPast {
                    return pin.ownFile()
                }
                // A capture's, clipboard, or transformed pin hands over what it shows as Settings write it; an untouched file pin goes as it came.
                return handedOverOrSaidWhy(files.fileToHandOver(pin: pin.id, revision: pin.imageRevision, scale: Double(scale), output: profile(of: pin)?.output) {
                    try PinController.Pin.pictureForHandOver(
                        image, onBackground: pin.onBackground, requiresBackground: pin.requiresBackground
                    )
                })
            },
            copyAsync: copy
        )
    }

    private func profile(of pin: PinController.Pin) -> ScreenshotFiles.OutputProfile? {
        if let output = pin.output { return .init(output: output, clipboardFormat: pin.clipboardFormat ?? settings.clipboardFormat) }
        if case .capture(let id) = pin.origin { return outputProfile(forID: id) }
        return nil
    }

    /// Whether the clipboard may hold something to pin, judged by its types alone: reading the types
    /// never asks for clipboard access, reading the contents may.
    static func clipboardMayHoldPin() -> Bool {
        let pasteboard = NSPasteboard.general
        guard let types = pasteboard.types else { return false }
        return PasteboardImage.mayHoldImage(pasteboard) || types.contains(.string) || types.contains(.color)
    }

    /// Pins what the clipboard holds: a picture first, then a color (a color, or text that is exactly a
    /// color's value), then text. Says so by the pointer when there is nothing to pin.
    func pinClipboard() {
        let pasteboard = NSPasteboard.general
        let scale = displays.layout.displayUnderPointer?.pixelsPerPoint ?? 2
        switch PasteboardImage.read(pasteboard) {
        case .file(let url):
            return pin(fileAt: url, fallbackScale: scale)
        case .data(let data):
            Task {
                guard let loaded = await Self.loadImage(data, fallbackScale: scale) else {
                    return failureNotice.show(String(localized: "Couldn’t read the picture on the clipboard."), near: NSEvent.mouseLocation)
                }
                pins.pin(loaded.image, scale: loaded.scale, origin: .clipboard)
            }
            return
        case nil:
            break
        }
        // A copied file that is not a picture brings its name along as text: that is not what was meant.
        if pasteboard.types?.contains(.fileURL) == true {
            return failureNotice.show(String(localized: "The copied file isn’t a picture, so it can’t be pinned."), near: NSEvent.mouseLocation)
        }
        if let color = NSColor(from: pasteboard).flatMap({ PinColor($0.cgColor) }) {
            pins.pin(color: color)
        } else if let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let color = PinColor.parse(text) { pins.pin(color: color) } else { pins.pin(text: text) }
        } else {
            failureNotice.show(String(localized: "Nothing on the clipboard to pin."), near: NSEvent.mouseLocation)
        }
    }

    /// Pins a picture file; `origin` says when it is a capture's. A file with no resolution of its own is
    /// taken at `fallbackScale`, its display's for a capture.
    func pin(fileAt url: URL, origin: PinController.Origin? = nil, fallbackScale: CGFloat = 2) {
        let profile = history.item(forFileAt: url).flatMap { outputProfile(for: $0) }
        Task {
            guard let origin else {
                guard let loaded = await PinController.Pin.loadFile(at: url, fallbackScale: fallbackScale) else {
                    return failureNotice.show(String(localized: "Couldn’t read the picture to pin it."), near: NSEvent.mouseLocation)
                }
                pins.pin(loaded.picture.image, scale: loaded.picture.scale, origin: .file(url), sourceDigest: loaded.digest,
                         output: profile?.output, clipboardFormat: profile?.clipboardFormat)
                return
            }
            guard let loaded = await Self.loadImage(url, fallbackScale: fallbackScale) else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to pin it")
                return failureNotice.show(String(localized: "Couldn’t read the picture to pin it."), near: NSEvent.mouseLocation)
            }
            pins.pin(loaded.image, scale: loaded.scale, origin: origin,
                     output: profile?.output, clipboardFormat: profile?.clipboardFormat)
        }
    }

    /// Prints a picture file, the print panel as a sheet on `window` when there is one. A file with no resolution
    /// of its own is taken at `fallbackScale`, so it prints at the size it was on screen.
    func printPicture(fileAt url: URL, fallbackScale: CGFloat, from window: NSWindow? = nil) {
        Task {
            guard let loaded = await Self.loadImage(url, fallbackScale: fallbackScale) else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to print it")
                return failureNotice.show(String(localized: "Couldn’t read the picture to print it."), near: NSEvent.mouseLocation)
            }
            ImagePrinter.print(loaded.image, pixelsPerPoint: loaded.scale, title: url.deletingPathExtension().lastPathComponent, from: window)
        }
    }

    func choosePicturesToPin() {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.image]
        chooser.allowsMultipleSelection = true
        chooser.message = String(localized: "Choose pictures to keep on screen.")
        chooser.prompt = String(localized: "Pin")
        NSApp.activate(ignoringOtherApps: true)
        chooser.begin { [weak self] response in
            guard response == .OK else { return }
            for url in chooser.urls { self?.pin(fileAt: url) }
        }
        chooser.orderFrontRegardless()
    }

    /// Save and Annotate can reuse the capture only while its file still has the modification date the pin shows.
    private func unchangedCapture(of pin: PinController.Pin) -> HistoryItem? {
        guard case .capture(let id) = pin.origin, let entry = history.item(id: id) else { return nil }
        let file = history.fileURL(for: entry).path(percentEncoded: false)
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date else { return nil }
        return pin.shows(fileChangedAt: changed) ? entry : nil
    }

    /// A picture pin's own picture as it leaves the app, read off the main actor: for one laid over where it was taken,
    /// which leaves out the background its capture was put on, the capture as the history kept it, on that background
    /// (`PinController.Pin.onBackground`). Nil when that can't be read, which the pointer says: the picture without it
    /// does not leave in its place.
    private func ownPicture(of pin: PinController.Pin) async -> CGImage? {
        guard case .image(let image, _) = pin.content else { return nil }
        let onBackground = pin.onBackground
        let requiresBackground = pin.requiresBackground
        let read = await Task.detached(priority: .userInitiated) {
            Result {
                try PinController.Pin.pictureForHandOver(image, onBackground: onBackground, requiresBackground: requiresBackground)
            }.mapError { ExportFailure.converting($0) }
        }.value
        return handedOverOrSaidWhy(read)
    }

    private func savePinAs(_ pin: PinController.Pin) {
        guard case .image(_, let scale) = pin.content else { return }
        let input = unchangedCapture(of: pin).map { HistorySaveBatch.Input($0, in: history) }
        let done = beginCaptureWrite(input?.entry.id)
        let output = profile(of: pin)?.output ?? files.output
        let original: URL? = if case .capture(let id) = pin.origin, let source = history.item(id: id) {
            history.fileURL(for: source)
        } else { nil }
        Task {
            defer { done() }
            guard let picture = await ownPicture(of: pin) else { return }
            let result = await files.saveScreenshotAs(.init(picture), scale: Double(scale), output: output, protecting: original)
            finishPinSave(result, source: input)
        }
    }

    private func finishPinSave(_ outcome: SaveOutcome, source: HistorySaveBatch.Input?) {
        guard let url = savedOrSaidWhy(outcome) else { return }
        if let source, source.isCurrent(in: history) {
            // An export from a pin belongs to the user. Trashing a card must not delete it.
            quickAccess.markSaved(source.entry.id, at: url, byCard: false)
        }
        files.recovery.showSaved(url)
    }
}
