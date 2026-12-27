import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

/// Takes the keys the overlay passes on, so none reaches the end of the chain and beeps.
@MainActor
final class PassedOn: NSResponder {
    var keys: [UInt16] = []

    override func keyDown(with event: NSEvent) {
        keys.append(event.keyCode)
    }
}

@MainActor
func overlayMouseEvent(_ type: NSEvent.EventType, at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1
    ))
}

extension OverlayView {
    func dragMeasurementBox(_ rect: CGRect) throws {
        let ruler = try #require(measure)
        let box = local(rect)
        ruler.beginBox(at: CGPoint(x: box.minX, y: box.maxY))
        ruler.dragBox(to: CGPoint(x: box.maxX, y: box.minY))
        ruler.endBox()
    }
}

@MainActor
enum OverlayPanelTestFixtures {
    static let retinaDisplay = DisplayInfo(
        id: 1, name: "Test", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
        pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
    )

    static func key(
        _ keyCode: UInt16, _ characters: String = "", modifiers: NSEvent.ModifierFlags = [], windowNumber: Int = 0
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    final class ManualRefreshSleeper {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var startedCount = 0
        private var resumedCount = 0

        func sleep(for _: Duration) async throws {
            try Task.checkCancellation()
            startedCount += 1
            await withCheckedContinuation { waiters.append($0) }
            resumedCount += 1
        }

        func waitForSleeps(_ count: Int) async throws {
            try await waitUntil { startedCount >= count }
        }

        func waitForResumptions(_ count: Int) async throws {
            try await waitUntil { resumedCount >= count }
        }

        func advance() {
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    final class WeakPanelReference {
        weak var value: OverlayPanel?

        init(_ panel: OverlayPanel) {
            value = panel
        }
    }

    static func displays() -> [DisplayInfo] {
        [CGPoint.zero, CGPoint(x: 800, y: 0), CGPoint(x: 0, y: 600)].enumerated().map { index, origin in
            DisplayInfo(
                id: CGDirectDisplayID(index + 1), name: "Display \(index + 1)",
                frame: CGRect(origin: origin, size: CGSize(width: 800, height: 600)),
                pixelSize: CGSize(width: 800, height: 600), backingScale: 1, maximumPotentialEDR: 1
            )
        }
    }

    /// A fresh sRGB bitmap for each drawing, white unless the caller specifies a fill.
    static func filledContext(width: Int, height: Int, color: CGColor = CGColor(gray: 1, alpha: 1)) throws -> CGContext {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    static func solidFrame(
        on display: DisplayInfo, color: CGColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    ) throws -> CapturedFrame {
        let context = try filledContext(width: Int(display.pixelSize.width), height: Int(display.pixelSize.height), color: color)
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    static func panels(on displays: [DisplayInfo], in controller: OverlayController) throws -> [OverlayPanel] {
        try displays.map { display in
            try #require(controller.entries[display.id]?.panel)
        }
    }

    static func frameDictionary(for displays: [DisplayInfo]) throws -> [CGDirectDisplayID: CapturedFrame] {
        try Dictionary(uniqueKeysWithValues: displays.map { display in
            (display.id, try solidFrame(on: display))
        })
    }

    static func haveSameInstances(_ expected: [OverlayPanel], _ actual: [OverlayPanel]) -> Bool {
        expected.count == actual.count && zip(expected, actual).allSatisfy { $0.0 === $0.1 }
    }

    static func haveDifferentInstances(_ expected: [OverlayPanel], _ actual: [OverlayPanel]) -> Bool {
        expected.count == actual.count && zip(expected, actual).allSatisfy { $0.0 !== $0.1 }
    }

    private static func waitUntil(_ ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while try !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(try ready())
    }

    static func refreshedPanels(
        on displays: [DisplayInfo], in controller: OverlayController, replacing previous: [OverlayPanel]
    ) async throws -> [OverlayPanel] {
        try await waitUntil { try haveDifferentInstances(previous, panels(on: displays, in: controller)) }
        #if DEBUG
        #expect(!controller.debugHasScheduledPanelRefresh)
        #endif
        return try panels(on: displays, in: controller)
    }

    #if DEBUG
    static func waitForRefreshTaskCompletion(_ controller: OverlayController, count: Int) async throws {
        try await waitUntil { controller.debugCompletedPanelRefreshTasks >= count }
    }
    #endif

    static func waitForRelease(_ panels: [WeakPanelReference]) async throws {
        try await waitUntil { panels.allSatisfy { $0.value == nil } }
    }
}
