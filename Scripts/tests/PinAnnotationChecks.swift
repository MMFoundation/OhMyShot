import AppKit
import Foundation
import OMSAnnotate
import OMSCore
import OMSProcessSupport
import OMSUI
import UniformTypeIdentifiers

/// Run each case in a fresh home. Never use the person's history, pins, Share Inbox or clipboard.
@main @MainActor
enum PinAnnotationChecks {
    static func main() async throws {
        let source = CommandLine.arguments[1]
        let home = URL(filePath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!).resolvingSymlinksInPath()
        precondition(AppFolders.support.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"))
        _ = NSApplication.shared
        let root = CompositionRoot()
        root.settings.pinsComeBack = false
        root.settings.pinsAppearInCaptures = true
        root.settings.historyRetention = .never
        let board = NSPasteboard(name: .init("PinAnnotationChecks-\(UUID())"))
        root.files.pasteboard = board
        defer { board.releaseGlobally() }
        let context = CGContext(data: nil, width: 240, height: 144, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bounds = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(bounds)
        let image = context.makeImage()!
        let data = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
        let output: ScreenshotOutput? = source == "file" ? ScreenshotOutput(format: .jpeg, addsBorder: true) : nil
        var originalID: UUID?
        var pinID: UUID?
        let direct = source == "clipboard-data" || source == "clipboard-file"
        if direct {
            root.settings.fileNamePattern = "Clipboard-{counter}"
            if source == "clipboard-data" {
                precondition(board.setData(data, forType: .png))
            } else {
                let file = home.appending(path: "From Finder.png")
                try data.write(to: file)
                precondition(board.writeObjects([file as NSURL]))
            }
            root.handle(.openFromClipboard, from: .hotkey)
        } else if source == "share" {
            let batch = try ShareInbox.standard().newBatch()
            try batch.store(data, named: "Shared.png", type: .png)
            root.receiveShared(ShareHandoff(batch: batch.id, action: .annotate))
        } else {
            let origin: PinController.Origin
            switch source {
            case "capture":
                let entry = try root.history.add(data: data, fileExtension: "png", kind: .screenshot,
                                                 pixelWidth: image.width, pixelHeight: image.height, appName: nil, pixelsPerPoint: 2)
                originalID = entry.id
                origin = .capture(entry.id)
            case "file":
                let file = home.appending(path: "Picture.png")
                try data.write(to: file)
                origin = .file(file)
            case "clipboard":
                origin = .clipboard
            default:
                preconditionFailure("Unknown annotation source: \(source)")
            }
            pinID = root.pins.pin(image, scale: 2, origin: origin, output: output, clipboardFormat: .fileAndPicture)
            let ids = root.pins.capturedWindowIDs
            let window = NSApp.windows.first { ids.contains(CGWindowID($0.windowNumber)) }!
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 40, y: 40), modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            let menu = window.contentView!.menu(for: event)!
            menu.performActionForItem(at: menu.items.firstIndex { $0.keyEquivalent == "e" }!)
        }

        func openedEditor(excluding previous: AnnotationEditorWindowController? = nil) async throws -> AnnotationEditorWindowController {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if root.openingShareBatches.isEmpty, let editor = root.annotations.openEditors.first(where: { $0 !== previous }) {
                    // #165 crashed on async cleanup 0.99–1.12 s after the shortcut. Let the main actor keep running.
                    if direct { try await Task.sleep(for: .milliseconds(1500)) }
                    precondition(editor.window?.isVisible == true)
                    return editor
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            preconditionFailure("Editor did not open for \(source)")
        }
        func checkPicture(_ editor: AnnotationEditorWindowController, red: CGFloat, blue: CGFloat) {
            let picture = editor.session.base
            precondition(picture.width == image.width && picture.height == image.height)
            let rep = NSBitmapImageRep(cgImage: picture)
            let pixel = rep.colorAt(x: picture.width / 2, y: picture.height / 2)!.usingColorSpace(.sRGB)!
            precondition(abs(pixel.redComponent - red) < 0.05 && abs(pixel.blueComponent - blue) < 0.05)
        }
        let editor = try await openedEditor()
        defer { editor.window?.close(); root.pins.closeAll() }
        precondition(editor.session.document.scale == 2)
        checkPicture(editor, red: 1, blue: 0)
        let items = root.history.items()
        precondition(items.count == 1 && items[0].pixelsPerPoint == 2 && items[0].output == output)
        if direct { precondition(root.pins.isEmpty && root.annotations.openCaptureIDs == [items[0].id]) }
        if source == "clipboard-data" {
            precondition(items[0].fileName.hasPrefix("Clipboard-") && items[0].isTemplateNamed == true)
            // Repeat with a different picture while the original editor is still open.
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(bounds)
            let tiff = NSBitmapImageRep(cgImage: context.makeImage()!).tiffRepresentation!
            board.clearContents()
            precondition(board.setData(tiff, forType: .tiff))
            root.handle(.openFromClipboard, from: .hotkey)
            let second = try await openedEditor(excluding: editor)
            defer { second.window?.close() }
            precondition(second.session.document.scale == 1 && editor.window?.isVisible == true)
            checkPicture(second, red: 0, blue: 1)
            checkPicture(editor, red: 1, blue: 0)
            let ids = root.history.items().map(\.id)
            precondition(ids.count == 2 && root.annotations.openCaptureIDs == Set(ids) && root.pins.isEmpty)
            print("Repeated Annotate from Clipboard opened the TIFF in its own editor and left the PNG intact.")
        } else if source == "clipboard-file" {
            precondition(items[0].fileName == "From Finder.png" && items[0].isTemplateNamed != true)
        }
        if let originalID { precondition(items[0].id == originalID) }
        precondition(root.originatingPins[items[0].id] == (originalID == nil ? pinID : nil))
        print("Annotate opened the \(source) picture and preserved its history and scale.")
    }
}
