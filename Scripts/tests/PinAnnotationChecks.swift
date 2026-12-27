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
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let data = try ImageExporter.encoded(image, as: .png, pixelsPerPoint: 2)
        let output: ScreenshotOutput? = source == "file" ? ScreenshotOutput(format: .jpeg, addsBorder: true) : nil
        var originalID: UUID?
        var pinID: UUID?
        if source == "clipboard-data" || source == "clipboard-file" {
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
            default:
                origin = .clipboard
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

        let deadline = ContinuousClock.now + .seconds(5)
        while root.annotations.openEditors.isEmpty || !root.openingShareBatches.isEmpty {
            precondition(ContinuousClock.now < deadline, "Editor did not open for \(source)")
            try await Task.sleep(for: .milliseconds(20))
        }
        let editor = root.annotations.openEditors.first!
        defer { editor.window?.close(); root.pins.closeAll() }
        precondition(editor.window?.isVisible == true && editor.session.document.scale == 2)
        precondition(editor.session.base.width == image.width && editor.session.base.height == image.height)
        let items = root.history.items()
        precondition(items.count == 1 && items[0].pixelsPerPoint == 2 && items[0].output == output)
        if source == "clipboard-data" {
            precondition(items[0].fileName.hasPrefix("Clipboard-") && items[0].isTemplateNamed == true)
        } else if source == "clipboard-file" {
            precondition(items[0].fileName == "From Finder.png" && items[0].isTemplateNamed != true)
        }
        if let originalID { precondition(items[0].id == originalID) }
        precondition(root.originatingPins[items[0].id] == (originalID == nil ? pinID : nil))
        print("Annotate opened the \(source) picture and preserved its history and scale.")
    }
}
