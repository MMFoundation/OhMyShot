import AppKit
import Foundation
import OMSCore
import OMSCapture
@testable import OhMyShot

/// End-to-end check of the application coordinator, built outside the Swift package.
/// The fixture uses generated pixels, isolated preferences and a private pasteboard.
@main @MainActor
struct DeliveryChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let id = "DeliveryChecks-\(UUID())"
        let root = FileManager.default.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: id)!
        let board = NSPasteboard(name: .init(id))
        defer {
            try? FileManager.default.removeItem(at: root)
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: id)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.clipboardFormat = .fileAndPicture
        settings.playSounds = false
        settings.historyRetention = .oneWeek
        settings.showQuickAccess = true
        settings.saveAfterCapture = true
        settings.copyAfterCapture = false
        settings.uploadAfterCapture = true
        settings.asksForFileName = false
        settings.exportDirectory = root.appending(path: "Output")
        let history = HistoryStore(directory: root.appending(path: "History"))
        let first = try history.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let existing = try history.setFavorite(true, of: first)
        let initial = history.items()
        let files = ScreenshotFiles(settings: settings, history: history)
        files.pasteboard = board
        let screens = DisplayTopology()
        let capturer = ScreenCapturer(content: ShareableContentCache())
        let coordinator = CaptureCoordinator(settings: settings, displays: screens, capturer: capturer,
                                             overlay: OverlayController(topology: screens, capturer: capturer),
                                             history: history, files: files)
        var kept = 0, cards = 0, uploads = 0, successful = 0, finished = 0
        coordinator.onKept = { _ in kept += 1 }
        coordinator.onCaptured = { _,_ in cards += 1 }
        coordinator.uploadKept = { _,_ in uploads += 1 }
        coordinator.onCopyWithoutHistory = { if $0 { successful += 1 } }
        let c = CGContext(data: nil, width: 20, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let area = CGRect(x: -10, y: 2, width: 20, height: 12)
        c.setFillColor(CGColor(gray: 0.3, alpha: 1))
        c.fill(CGRect(origin: .zero, size: area.size))
        let frame = CapturedFrame(image: c.makeImage()!, hdrImage: nil, displayID: 0, frame: area)
        let request = CaptureFollowUp(action: .upload, done: { value in
            precondition(value == nil)
            finished += 1
        }).doing(.copyWithoutHistory)
        let result = await coordinator.deliver(frame, appName: "fixture", savesCopy: true, background: .none, area: area, followUp: request)
        precondition(result == nil && successful == 1 && finished == 1)
        precondition(board.data(forType: .png) != nil && board.string(forType: .fileURL) == nil)
        precondition(!FileManager.default.fileExists(atPath: settings.exportDirectory.path))
        precondition(history.items() == initial && history.item(id: existing.id)?.isFavorite == true)
        let names = try FileManager.default.contentsOfDirectory(atPath: history.directory.path)
        precondition(names.count == 2 && kept == 0 && cards == 0 && uploads == 0)
        precondition(settings.clipboardFormat == .fileAndPicture && settings.saveAfterCapture && settings.uploadAfterCapture)
        let before = board.changeCount
        _ = await coordinator.deliver(frame, appName: nil, copiesToClipboard: false, background: .none, followUp: CaptureFollowUp().doing(.copyWithoutHistory))
        precondition(board.changeCount == before && history.items() == initial)
        settings.clipboardFormat = .pictureOnly
        let normal = await coordinator.deliver(frame, appName: "fixture", background: .none, followUp: CaptureFollowUp().doing(.copyAndClose))
        precondition(normal != nil && history.items().count == 2 && kept == 1 && uploads == 0 && cards == 0)
        print("Copy Without History delivered an image only. Copy & Close kept its history item.")
    }
}
