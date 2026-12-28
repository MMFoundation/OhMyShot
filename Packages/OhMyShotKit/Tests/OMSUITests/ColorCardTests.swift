import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OMSCore
@testable import OMSUI

@MainActor
final class ColorCardTestClipboard: ColorCardPasteboard {
    var accepts = false
    var text: String?
    func clearContents() -> Int {
        text = nil
        return 1
    }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        guard accepts, type == .string else { return false }
        text = string
        return true
    }
}

@MainActor
struct ColorCardTests {
    private func makeLaidOutCard() throws -> (ColorCard, ScreenColor) {
        let color = try #require(ScreenColor(srgbRed: 0.2, green: 0.4, blue: 1))
        let card = ColorCard()
        card.show(color, format: .hex)
        let size = card.fittingSize()
        card.frame = CGRect(origin: .zero, size: size)
        card.layoutSubtreeIfNeeded()
        return (card, color)
    }

    @Test func comparingAnotherColorLeavesTheOriginalSampleAndClipboardAlone() throws {
        let (card, original) = try makeLaidOutCard()
        let board = ColorCardTestClipboard()
        board.accepts = true
        board.text = "Newer"
        card.pasteboard = board
        #expect(card.contrastSummary == nil)
        card.showContrast(with: try #require(ScreenColor(srgbRed: 0, green: 0, blue: 0)))
        let first = try #require(card.contrastSummary)
        card.showContrast(with: try #require(ScreenColor(srgbRed: 1, green: 1, blue: 1)))
        #expect(card.contrastSummary != first)
        #expect(board.text == "Newer")
        card.copyLead()
        #expect(board.text == original.string(in: .hex))
    }

    @Test func panelIsMovableAndHandlesEscapeAndClickEvents() throws {
        let panel = ColorCardPanel()
        #expect(panel.isMovable)

        var cancelled = 0
        var clicked = 0
        panel.onCancel = { cancelled += 1 }
        panel.onClick = { clicked += 1 }

        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ))
        panel.sendEvent(escape)
        #expect(cancelled == 1)

        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        panel.sendEvent(click)
        #expect(clicked == 1)
    }

    @Test func headerIsDraggableOutsideCloseButtonAndRows() throws {
        let (card, _) = try makeLaidOutCard()
        let headerMid = CGPoint(x: card.headerDragRect.midX, y: card.headerDragRect.midY)
        #expect(card.isInHeaderDragArea(headerMid))

        // Close button corner is excluded from header dragging.
        let closeArea = CGPoint(x: card.headerDragRect.maxX - 20, y: card.headerDragRect.minY + 20)
        #expect(!card.isInHeaderDragArea(closeArea))

        // A notation row is not part of the header drag region.
        let firstRow = try #require(card.rows.first)
        let rowMid = CGPoint(x: firstRow.highlight.frame.midX, y: firstRow.highlight.frame.midY)
        #expect(!card.isInHeaderDragArea(rowMid))
    }

    @Test func clickingAnywhereOnANotationRowMapsToThatRowAndCopiesItsValue() throws {
        _ = NSApplication.shared
        let (card, color) = try makeLaidOutCard()
        let host = NSView(frame: card.frame)
        host.addSubview(card)
        let pasteboard = ColorCardTestClipboard()
        pasteboard.accepts = true
        card.pasteboard = pasteboard
        try #require(card.rows.map(\.format) == ColorFormat.allCases)

        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: card.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
        }

        for (index, row) in card.rows.enumerated() {
            let trailingPoint = CGPoint(x: row.copy.frame.midX, y: row.copy.frame.midY)
            #expect(card.rowIndex(at: trailingPoint) == index)
            for field in [row.label, row.value] {
                let point = CGPoint(x: field.frame.midX, y: field.frame.midY)
                #expect(card.rowIndex(at: point) == index)
                #expect(field.hitTest(point) == nil)
                try #require(card.hitTest(card.convert(point, to: host)) === card)
                pasteboard.text = nil
                card.mouseDown(with: try mouse(.leftMouseDown, at: point))
                #expect(pasteboard.text == nil)
                card.mouseUp(with: try mouse(.leftMouseUp, at: point))
                #expect(pasteboard.text == color.string(in: row.format))
            }
        }
    }
}
