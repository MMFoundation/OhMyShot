import AppKit
import CoreGraphics
import Foundation
import OMSCore
@testable import OMSOCR
import Testing
import Translation
@testable import OMSUI

func ocrPanelImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
    return context.makeImage()!
}

private final class UnexpectedOCRClipboard: OCRPasteboard {
    func writeOCRItem(_ item: NSPasteboardItem) -> Bool {
        Issue.record("Unexpected copy from OCR panel")
        return false
    }

    func writeOCRImage(_ image: CGImage, png: Data) -> Bool {
        Issue.record("Unexpected image copy from OCR panel")
        return false
    }
}

/// Script conversion still runs locally, but these panels cannot start a system translation session.
func ocrPanelModel(
    settings: SettingsStore, cloud: TextRecognitionWindowController.Cloud? = nil, pasteboard: (any OCRPasteboard)? = nil
) -> TextRecognitionModel {
    let translator = Translator(host: nil, ownsSessions: false) { _, _ in .unsupported }
    let model = TextRecognitionModel(settings: settings, translator: translator, cloud: cloud, pasteboard: pasteboard ?? UnexpectedOCRClipboard())
    model.confirmDiscardEdits = { Issue.record("Unexpected discard prompt"); return false }
    return model
}

/// Keep a late result behind the exact event the test needs to observe, even on a busy runner.
@MainActor
final class OCRPanelGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
