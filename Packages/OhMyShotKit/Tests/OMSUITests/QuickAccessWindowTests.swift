import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@Suite(.serialized)
enum QuickAccessWindowTests {
    @MainActor static func fixLayout(of cards: QuickAccessController) {
        cards.availableStackHeight = { _ in 1_000 }
        cards.stackPointerLocation = { CGPoint(x: CGFloat.infinity, y: CGFloat.infinity) }
    }

    static func inMemoryItem(
        fileURL: URL, width: Int = 1, height: Int = 1, space: CGColorSpace = CGColorSpaceCreateDeviceRGB()
    ) throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: UUID(), fileURL: fileURL, thumbnail: try #require(context.makeImage()),
            pixelWidth: width, pixelHeight: height, displayID: 0
        )
    }

    static func inertActions(
        succeeds: Bool, closed: @escaping (QuickAccessItem) -> Void = { _ in }
    ) -> QuickAccessController.Actions {
        QuickAccessController.Actions(
            copy: { _ in succeeds }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in succeeds }, moveToTrash: { _ in }, closed: closed
        )
    }
}

func card(in controller: QuickAccessController) throws -> CaptureCardView {
    try #require(controller.stack?.subviews.compactMap { $0 as? CaptureCardView }.first)
}

func rightClick() throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1
    ))
}
