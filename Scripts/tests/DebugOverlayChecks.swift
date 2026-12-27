import CoreGraphics
import Foundation
import OMSAnnotate
import OMSCore
@testable import OhMyShot

/// Synthetic pixels and readings only. No windows, screen access, events, clipboard or OCR providers.
@main @MainActor
struct DebugOverlayChecks {
    static func main() async throws {
        try await checkFiles()
        try await checkScans()
        checkColors()
        print("Debug editor file ownership, reading probes and color card inputs passed.")
    }

    private static func checkFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "EditorDemo-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let document = AnnotationDocument(pixelSize: CGSize(width: 12, height: 8), scale: 2)
        let canvas = CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func fixture(_ gray: CGFloat) throws -> (CGImage, Data) {
            canvas.setFillColor(CGColor(gray: gray, alpha: 1))
            canvas.fill(document.canvas)
            let image = canvas.makeImage()!
            return (image, try ImageExporter.encoded(image, as: .png))
        }
        let (light, lightPNG) = try fixture(1), (dark, darkPNG) = try fixture(0)
        precondition(lightPNG != darkPNG)
        let stale = root.appending(path: "editor-demo.png")
        try darkPNG.write(to: stale)
        let first = DebugEditorDemo.fileActions(in: root)
        let second = DebugEditorDemo.fileActions(in: root)
        precondition(first.fileToHandOver(stale) == nil)
        let a = first.keep(document, lightPNG, light)!
        let b = second.keep(document, darkPNG, dark)!
        precondition(a != stale && b != stale && a != b)
        precondition(first.fileToHandOver(a) == a && first.fileToHandOver(b) == nil)
        let saved = await second.save(b)
        precondition(saved == b)
        let contents = try [a, b, stale].map { try Data(contentsOf: $0) }
        precondition(contents == [lightPNG, darkPNG, darkPNG])
        try darkPNG.write(to: a, options: .atomic)
        let displaced = await first.save(a)
        precondition(displaced == nil && first.fileToHandOver(a) == nil)
        let replacement = first.keep(document, lightPNG, light)!
        let preserved = try Data(contentsOf: a)
        precondition(replacement != a && preserved == darkPNG)
        try FileManager.default.removeItem(at: b)
        precondition(second.fileToHandOver(b) == nil)
        let blocked = DebugEditorDemo.fileActions(in: stale)
        precondition(blocked.keep(document, lightPNG, light) == nil)
    }

    private actor FailOnce {
        var pending = true
        func read() throws {
            if pending {
                pending = false
                throw CocoaError(.fileReadUnknown)
            }
        }
    }

    private static func checkScans() async throws {
        let suggestions = FailOnce(), lines = FailOnce()
        let reading = CaptureReading(
            redactionSuggestions: { try await suggestions.read(); return [] },
            textLines: { try await lines.read(); return [] }
        )
        for redactions in [true, false] {
            do {
                _ = try await DebugHooks.scanSummary(reading, redactions: redactions)
                preconditionFailure("A failed reading was reported as successful")
            } catch CocoaError.fileReadUnknown {}
            let result = try await DebugHooks.scanSummary(reading, redactions: redactions)
            precondition(result == (redactions ? "" : "0: "))
        }
        let matches = CaptureReading(
            redactionSuggestions: { [RedactionSuggestion(rect: .zero, label: "Email")] },
            textLines: { [TextLine(rect: .zero, words: [0...8, 12...20])] }
        )
        let labels = try await DebugHooks.scanSummary(matches, redactions: true)
        let words = try await DebugHooks.scanSummary(matches, redactions: false)
        precondition(labels.hasPrefix("Email@") && words.hasPrefix("1: ") && words.hasSuffix("/2"))
    }

    private static func checkColors() {
        func command(_ query: String) -> URL { URL(string: "ohmyshot-dev://debug/color-card?\(query)")! }
        for input in ["hex", "hex=oops", "against=bad-color", "p3=nan,0,0", "p3=1,0,,0", "p3=1.1,0,0"] {
            precondition(DebugHooks.colorCard(in: command("mode=dark&\(input)")) == nil)
        }
        let dark = DebugHooks.colorCard(in: command("mode=dark&p3=1,0,0&against=FFFFFF"))!
        precondition(dark.dark && dark.name == "color-card-dark" && !dark.color.isInSRGB && dark.against?.hex == "#FFFFFF")
        let light = DebugHooks.colorCard(in: command("name=fixture"))!
        precondition(!light.dark && light.name == "fixture" && light.color.hex == "#3366FF" && light.against == nil)
    }
}
