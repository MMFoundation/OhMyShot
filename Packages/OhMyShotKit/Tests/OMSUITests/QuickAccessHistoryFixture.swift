import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

@MainActor
struct QuickAccessItemFactory {
    let history: HistoryStore
    let thumbnail: CGImage

    func callAsFunction(pixelValue: UInt8 = 0, pixelWidth: Int = 1, pixelHeight: Int = 1) throws -> QuickAccessItem {
        let entry = try history.add(data: Data([pixelValue]), name: UUID().uuidString, fileExtension: "png", kind: .screenshot,
                                    pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: nil)
        return QuickAccessItem(entry, fileURL: history.fileURL(for: entry), thumbnail: thumbnail, displayID: 0)
    }

    func promotedStack(in cards: QuickAccessController) throws -> (captures: [QuickAccessItem], visibleIDs: [UUID], overflowIDs: [UUID]) {
        cards.maximumCards = 5
        let captures = try (1...7).map {
            try self(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
        }
        captures.forEach(cards.add)
        let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[5].id, captures[6].id]
        let overflowIDs = [captures[2].id, captures[4].id]
        #expect(cards.selectOverflowItem(captures[0].id))
        #expect(cards.selectOverflowItem(captures[1].id))
        #expect(cards.selectOverflowItem(captures[3].id))
        #expect(cards.visibleItems.map(\.id) == visibleIDs)
        #expect(cards.overflowItems.map(\.id) == overflowIDs)
        return (captures, visibleIDs, overflowIDs)
    }
}

@MainActor
struct QuickAccessHistoryFixture {
    func callAsFunction(
        configure: (inout QuickAccessController.Actions) -> Void = { _ in },
        _ run: (QuickAccessController, QuickAccessItemFactory) async throws -> Void
    ) async throws {
        try await withHistory(configure: configure) { cards, _, make in
            try await run(cards, make)
        }
    }

    func withHistory(
        configure: (inout QuickAccessController.Actions) -> Void = { _ in },
        _ run: (QuickAccessController, HistoryStore, QuickAccessItemFactory) async throws -> Void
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
        // Confirm destructive test actions without ever opening a system alert.
        actions.confirmLoss = { _, _, _ in true }
        actions.recordingDecision = { _ in .discard }
        configure(&actions)
        let cards = QuickAccessController(actions: actions, history: history)
        QuickAccessWindowTests.fixLayout(of: cards)
        try await run(cards, history, QuickAccessItemFactory(history: history, thumbnail: thumbnail))
    }
}
