import AppKit
import CoreGraphics
import Foundation
import OMSCore
import QuickLookUI
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct QuickAccessFocusTests {
    private struct ItemFactory {
        let history: HistoryStore
        let thumbnail: CGImage

        func callAsFunction(pixelValue: UInt8 = 0, pixelWidth: Int = 1, pixelHeight: Int = 1) throws -> QuickAccessItem {
            let entry = try history.add(data: Data([pixelValue]), name: UUID().uuidString, fileExtension: "png", kind: .screenshot,
                                        pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: nil)
            return QuickAccessItem(entry, fileURL: history.fileURL(for: entry), thumbnail: thumbnail, displayID: 0)
        }
    }

    private func keyEvent(
        _ characters: String,
        code: UInt16,
        modifiers: NSEvent.ModifierFlags = .command,
        windowNumber: Int = 0
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code
        ))
    }

    private func sendKey(
        _ characters: String,
        code: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        to window: NSWindow
    ) throws {
        NSApp.sendEvent(try keyEvent(characters, code: code, modifiers: modifiers, windowNumber: window.windowNumber))
    }

    private func pngData(from image: CGImage) throws -> Data {
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func selectedCardIDs(in stack: CardStackView) -> [UUID] {
        stack.subviews.compactMap { $0 as? CaptureCardView }.filter(\.isSelected).map(\.item.id)
    }

    private func focusCard(_ id: UUID, in stack: CardStackView) async throws {
        for _ in 0..<100 where cardViews(for: id, in: stack).count > 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let matches = cardViews(for: id, in: stack)
        #expect(matches.count == 1)
        let card = try #require(matches.first)
        card.onFocus?()
    }

    private func cardViews(for id: UUID, in stack: CardStackView) -> [CaptureCardView] {
        stack.subviews.compactMap { $0 as? CaptureCardView }.filter { $0.item.id == id }
    }

    private func fixture(
        configure: (inout QuickAccessController.Actions) -> Void = { _ in },
        _ run: (QuickAccessController, ItemFactory) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let thumbnail = try #require(context.makeImage())
        let history = HistoryStore(directory: folder)
        var actions = QuickAccessController.Actions(
            copy: { _ in false }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in false }, moveToTrash: { _ in }, closed: { item in
                #expect(throws: Never.self) { try FileManager.default.removeItem(at: item.fileURL) }
            }
        )
        configure(&actions)
        try await run(QuickAccessController(actions: actions, history: history), ItemFactory(history: history, thumbnail: thumbnail))
    }

    @Test func keyedTrashRestoresVisibleNeighborForImmediateCopyInBothDirections() async throws {
        var copiedIDs: [UUID] = []
        var copiedPixels: [Data] = []
        try await fixture(configure: { actions in
            actions.copy = { item in
                copiedIDs.append(item.id)
                copiedPixels.append((try? Data(contentsOf: item.fileURL)) ?? Data())
                return true
            }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 5
            let captures = try (1...7).map {
                try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
            }
            captures.forEach(cards.add)
            let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[5].id, captures[6].id]
            let overflowIDs = [captures[2].id, captures[4].id]
            #expect(cards.selectOverflowItem(captures[0].id))
            #expect(cards.selectOverflowItem(captures[1].id))
            #expect(cards.selectOverflowItem(captures[3].id))
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)

            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let deletions = [(captures[3], captures[5]), (captures[6], captures[5])]
            for (focused, neighbor) in deletions {
                try await focusCard(focused.id, in: stack)
                #expect(cards.selectedID == focused.id)
                #expect(selectedCardIDs(in: stack) == [focused.id])
                #expect(panel.allowsKey)
                #expect(panel.firstResponder === stack)

                let copiedCount = copiedIDs.count
                #expect(try stack.performKeyEquivalent(with: keyEvent("\u{8}", code: 51)))
                try await Task.sleep(for: .milliseconds(250))
                #expect(cards.selectedID == neighbor.id)
                #expect(panel.allowsKey)
                #expect(panel.firstResponder === stack)
                #expect(selectedCardIDs(in: stack) == [neighbor.id])
                #expect(cards.visibleItems.map(\.id) == visibleIDs)
                #expect(cards.overflowItems.map(\.id) == overflowIDs)

                #expect(try stack.performKeyEquivalent(with: keyEvent("c", code: 8, modifiers: [.command, .option])))
                for _ in 0..<50 where copiedIDs.count == copiedCount { await Task.yield() }
                #expect(copiedIDs.count == copiedCount + 1)
                #expect(copiedIDs.last == neighbor.id)
                #expect(copiedPixels.last == Data([6]))
                #expect(cards.selectedID == neighbor.id)
                #expect(panel.firstResponder === stack)
            }

            #expect(cards.trashing.map(\.id) == [captures[3].id, captures[6].id])
            #expect(try Data(contentsOf: captures[3].fileURL) == Data([4]))
            #expect(try Data(contentsOf: captures[6].fileURL) == Data([7]))
            #expect(cards.undoTrash(captures[3].id))
            #expect(cards.undoTrash(captures[6].id))
            #expect(try Data(contentsOf: captures[3].fileURL) == Data([4]))
            #expect(try Data(contentsOf: captures[6].fileURL) == Data([7]))
        }
    }

    @Test func escapeFromQuickLookReturnsKeyCommandsToVisibleCardStack() async throws {
        var copiedID: UUID?
        var copiedPixels: Data?
        try await fixture(configure: { actions in
            actions.copy = { item in
                copiedID = item.id
                copiedPixels = try? Data(contentsOf: item.fileURL)
                return true
            }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 5
            let captures = try (1...7).map {
                try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
            }
            captures.forEach(cards.add)
            let promotions = [captures[0], captures[1], captures[3], captures[4]]
            for item in promotions { #expect(cards.selectOverflowItem(item.id)) }
            let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[4].id, captures[6].id]
            let overflowIDs = [captures[2].id, captures[5].id]
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)

            let focused = captures[4]
            let neighbor = captures[6]
            let previewPNG = try pngData(from: make.thumbnail)
            let previewBitmap = try #require(NSBitmapImageRep(data: previewPNG))
            #expect(previewBitmap.pixelsWide == 1)
            #expect(previewBitmap.pixelsHigh == 1)
            try previewPNG.write(to: focused.fileURL, options: .atomic)

            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let previewPanel: QLPreviewPanel = QLPreviewPanel.shared()
            try await focusCard(focused.id, in: stack)
            #expect(cards.selectedID == focused.id)
            #expect(selectedCardIDs(in: stack) == [focused.id])
            #expect(NSApp.keyWindow === panel)
            #expect(panel.firstResponder === stack)

            try sendKey(" ", code: 49, to: panel)
            for _ in 0..<100 where !stack.quickLook.isShowing || NSApp.keyWindow !== previewPanel {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(stack.quickLook.isShowing)
            #expect(NSApp.keyWindow === previewPanel)
            #expect(!panel.isKeyWindow)
            #expect(cards.selectedID == focused.id)

            try sendKey("\u{1B}", code: 53, to: previewPanel)
            for _ in 0..<100 where stack.quickLook.isShowing || NSApp.keyWindow !== panel || panel.firstResponder !== stack {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!stack.quickLook.isShowing)
            #expect(NSApp.keyWindow === panel)
            #expect(panel.isKeyWindow)
            #expect(panel.firstResponder === stack)
            #expect(cards.selectedID == focused.id)
            #expect(selectedCardIDs(in: stack) == [focused.id])

            try sendKey("\u{8}", code: 51, modifiers: .command, to: panel)
            try await Task.sleep(for: .milliseconds(250))
            #expect(cards.trashing.map(\.id) == [focused.id])
            #expect(cards.selectedID == neighbor.id)
            #expect(selectedCardIDs(in: stack) == [neighbor.id])
            #expect(NSApp.keyWindow === panel)
            #expect(panel.firstResponder === stack)
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)
            #expect(try Data(contentsOf: focused.fileURL) == previewPNG)

            try sendKey("c", code: 8, modifiers: [.command, .option], to: panel)
            for _ in 0..<100 where copiedID == nil { await Task.yield() }
            #expect(copiedID == neighbor.id)
            #expect(copiedPixels == Data([7]))
            #expect(cards.selectedID == neighbor.id)
            #expect(panel.firstResponder === stack)

            #expect(cards.undoTrash(focused.id))
            #expect(cards.item(focused.id) != nil)
            #expect(try Data(contentsOf: focused.fileURL) == previewPNG)
        }
    }
}
