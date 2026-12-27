import AppKit
import Foundation
import ImageIO
import OMSCore
@testable import OhMyShot

/// Synthetic pack files, bitmap pages and in-memory link destinations only.
@main @MainActor
struct DebugToolsChecks {
    static func main() async throws {
        try await checkPackCommands()
        try await checkPictures()
        await checkUploadOwnership()
        print("Debug checks passed for model targeting, overlapping pictures and per-upload link copying.")
    }

    static func checkPackCommands() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "DebugTools-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelPackStore(root: root)
        let downloader = ModelPackDownloader(store: store, sessionConfiguration: { preconditionFailure("Unexpected network request") })
        let mirror = URL(string: "https://example.invalid/")!
        let packs = ["fixture-a", "fixture-b"].map { id in
            ModelPack(id: id, version: "1", name: id, summary: "", license: .init(name: "Demo", file: "LICENSE", url: mirror),
                      original: mirror, host: "fixture", mirrors: [mirror],
                      files: [.init(path: "LICENSE", size: 1, sha256: String(repeating: "0", count: 64))])
        }
        let center = ModelPackCenter(packs: packs, store: store, downloader: downloader)
        let hooks = DebugModelPackHooks(center: { center }, makeSettings: { preconditionFailure("Unexpected window") },
                                        capture: { _, _ in preconditionFailure("Unexpected capture") })
        func command(_ path: String) -> URL { URL(string: "ohmyshot-dev://debug/modelpack-\(path)")! }
        func file(_ pack: ModelPack) -> URL { store.folder(of: pack).appending(path: "marker") }
        for pack in packs {
            try FileManager.default.createDirectory(at: store.folder(of: pack), withIntermediateDirectories: true)
            try Data(pack.id.utf8).write(to: file(pack))
        }
        for invalid in ["id", "id=", "id=withdrawn", "id=fixture-a&id=withdrawn"] {
            for action in ["remove", "download", "pause", "cancel"] {
                precondition(hooks.handle(command("act?action=\(action)&\(invalid)")))
            }
            precondition(hooks.handle(command("withdraw?\(invalid)")))
            precondition(DebugModelPackHooks.target(for: "modelpack-l2-read", in: command("l2-read?\(invalid)"), packs: packs) == nil)
        }
        await Task.yield()
        precondition(center.packs == packs && center.states.isEmpty)
        for pack in packs {
            let marker = try Data(contentsOf: file(pack))
            precondition(marker == Data(pack.id.utf8))
        }
        let l2 = ModelPackCatalog.ppocrV6Small, formula = ModelPackCatalog.ppFormulaNetPlusL
        for catalog in [[l2, formula], [l2, formula, ModelPackCatalog.paddleOCRVL], [formula, l2] + packs] {
            precondition(DebugModelPackHooks.target(for: "modelpack-l2-read", in: command("l2-read"), packs: catalog) == l2)
            precondition(DebugModelPackHooks.target(for: "modelpack-act", in: command("act?action=remove"), packs: catalog) == catalog.last)
        }
        precondition(DebugModelPackHooks.target(for: "modelpack-l2-read", in: command("l2-read?id=fixture-a"), packs: packs) == packs[0])
        precondition(hooks.handle(command("withdraw?id=fixture-a")) && center.packs == [packs[1]])
    }

    static func checkPictures() async throws {
        let blank = DebugPanelDemo.image(blank: true)!, prose = DebugPanelDemo.image(prose: true)!
        let pages = [blank, prose].map { image in
            let png = DebugPanelDemo.png(image)!
            let source = CGImageSourceCreateWithData(png as CFData, nil)!
            let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [String: Any]
            precondition((properties[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 144)
            precondition(DebugHooks.pixelDifference(image, decoded) == 0)
            return png
        }
        precondition(pages[0] != pages[1])
        var outer: URL?, inner: URL?
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        try await DebugModelPackHooks.withL2Pictures(pages[0]) { png, tiff in
            outer = png.deletingLastPathComponent()
            try await DebugModelPackHooks.withL2Pictures(pages[1]) { other, otherTIFF in
                inner = other.deletingLastPathComponent()
                await Task.yield()
                let copy = try Data(contentsOf: other)
                precondition(outer != inner && copy == pages[1] && exists(otherTIFF) && exists(tiff))
            }
            let copy = try Data(contentsOf: png)
            precondition(!exists(inner!) && copy == pages[0] && exists(tiff))
        }
        precondition(!exists(outer!))
        do {
            try await DebugModelPackHooks.withL2Pictures(Data()) { _, _ in preconditionFailure("Invalid image reached the reader") }
            preconditionFailure("Expected a failed image conversion")
        } catch is CocoaError {}
    }

    static func checkUploadOwnership() async {
        let checks = DebugUploadChecks()
        let link = URL(string: "https://example.invalid/file")!
        var privateWrites = [URL](), changes = 0
        var reports = [UploadStatus?]()
        let operation = DebugUploadChecks.Operation(changeCount: { changes }, write: { privateWrites.append($0); return true },
                                                    report: { reports.append($0) })
        let command = DebugUploadChecks.$current.withValue(operation) { CaptureFollowUp(action: .upload) }
        await Task.yield()
        precondition(DebugUploadChecks.current == nil && CaptureFollowUp().debugUpload == nil)
        let first = UUID(), retry = UUID(), ordinary = UUID()
        precondition(DebugUploadChecks.$current.withValue(command.debugUpload) { checks.begin(first) })
        checks.changed(first, .uploading(fraction: 0))
        precondition(!checks.begin(ordinary))
        precondition(checks.copyIfUnchanged(link, for: ordinary) == nil)
        checks.changed(ordinary, .finished(link: link))
        precondition(DebugUploadChecks.$current.withValue(operation) { checks.begin(retry) })
        precondition(checks.copyIfUnchanged(link, for: first) == false)
        checks.changed(first, .failed(message: "fixture"))
        precondition(checks.copyIfUnchanged(link, for: retry) == true)
        checks.changed(retry, .finished(link: link))
        checks.changed(retry, nil)
        precondition(reports == [.uploading(fraction: 0), .failed(message: "fixture"), .finished(link: link)])
        precondition(checks.copyIfUnchanged(link, for: retry) == nil)
        precondition(DebugUploadChecks.$current.withValue(operation) { checks.begin(first) })
        changes += 1
        precondition(checks.copyIfUnchanged(link, for: first) == false)
        checks.changed(first, nil)
        precondition(checks.copyIfUnchanged(link, for: first) == nil && privateWrites == [link])
    }
}
