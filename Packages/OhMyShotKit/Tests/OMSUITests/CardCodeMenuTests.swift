import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// A screenshot card's menu offers the codes found in its picture: looked for the first time the pointer rests on the
/// card, or it takes the keyboard, never before; each code once, a web address to open, anything else to copy.
@MainActor
struct CardCodeMenuTests {
    private func item(id: UUID = UUID()) throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: id, fileURL: URL(filePath: "/tmp/none.png"), thumbnail: try #require(context.makeImage()),
            pixelWidth: 1200, pixelHeight: 800, displayID: 0
        )
    }

    private func card() throws -> CaptureCardView {
        let card = CaptureCardView(item: try item(), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 147)
        return card
    }

    /// The codes the menu offers, by what they say, and which of them open a page.
    private func offered(by card: CaptureCardView) throws -> [(payload: String, opens: Bool)] {
        let menu = try #require(card.menu(for: try rightClick()))
        return menu.items.compactMap { item in
            guard let payload = item.representedObject as? String, item.action.map(NSStringFromSelector) == "codeClicked:" else { return nil }
            return (payload, payload.hasPrefix("https://"))
        }
    }

    @Test func theMenuOffersEachCodeOnceAfterThePointerRestsOnTheCard() async throws {
        let card = try card()
        let looks = Looks()
        card.findCodes = { _ in
            await looks.count()
            return [
                FoundCode(payload: "https://example.com/a", isMatrix: true, box: .zero),
                FoundCode(payload: "4006381333931", isMatrix: false, box: .zero),
                FoundCode(payload: "https://example.com/a", isMatrix: true, box: CGRect(x: 10, y: 10, width: 5, height: 5)),
            ]
        }
        // Not looked for yet: a card nobody touches never decodes its picture.
        try await Task.sleep(for: .milliseconds(30))
        #expect(await looks.times == 0)
        #expect(try offered(by: card).isEmpty)

        card.setHovering(true)
        try await requireEventually { !card.foundCodes.isEmpty }
        let codes = try offered(by: card)
        #expect(codes.map(\.payload) == ["https://example.com/a", "4006381333931"])
        // Hovered again, or taking the keyboard, it does not look twice.
        card.setHovering(false)
        card.setHovering(true)
        card.isSelected = true
        try await Task.sleep(for: .milliseconds(30))
        #expect(await looks.times == 1)
    }

    @Test func aCardDrivenFromTheKeyboardLooksAsItTakesTheKeys() async throws {
        let card = try card()
        card.findCodes = { _ in [FoundCode(payload: "ticket 4821", isMatrix: true, box: .zero)] }
        card.isSelected = true
        try await requireEventually { !card.foundCodes.isEmpty }
        #expect(try offered(by: card).map(\.payload) == ["ticket 4821"])
    }

    @Test func structuredPayloadsShowTailoredMenuTitlesAndActions() async throws {
        let card = try card()
        let wifi = "WIFI:T:WPA;S:StudioNet;P:s3cr3t;;"
        let mail = "mailto:hello@example.com?subject=Hi"
        let tel = "tel:+1-555-0100"
        let vcard = "BEGIN:VCARD\nVERSION:3.0\nFN:Ada Lovelace\nEMAIL:ada@example.com\nEND:VCARD"
        card.findCodes = { _ in
            [
                FoundCode(payload: wifi, isMatrix: true, box: .zero),
                FoundCode(payload: mail, isMatrix: true, box: .zero),
                FoundCode(payload: tel, isMatrix: true, box: .zero),
                FoundCode(payload: vcard, isMatrix: true, box: .zero),
            ]
        }
        card.setHovering(true)
        try await requireEventually { !card.foundCodes.isEmpty }
        let menu = try #require(card.menu(for: try rightClick()))
        let codeItems = menu.items.filter { $0.action.map(NSStringFromSelector) == "codeClicked:" }
        #expect(codeItems.map(\.title) == [
            String(localized: "Copy Password for “\("StudioNet")”", bundle: .module),
            String(localized: "Open Mail “\("hello@example.com")”", bundle: .module),
            String(localized: "Call “\("+1-555-0100")”", bundle: .module),
            String(localized: "Copy Contact “\("Ada Lovelace")”", bundle: .module),
        ])
        #expect(codeItems.compactMap { $0.representedObject as? String } == [wifi, mail, tel, vcard])
    }

    @Test(arguments: [false, true])
    func anEditReplacesCodesInTheMenuAndVoiceOver(selected: Bool) async throws {
        let original = try item(), edited = try item(id: original.id)
        let stack = CardStackView()
        stack.pointerLocation = { .zero }
        stack.animatesLayout = false
        var scans: [CGImage] = []
        stack.findCodes = { item in
            scans.append(item.thumbnail)
            let payload = item.thumbnail === original.thumbnail ? "old-code" : "new-code"
            return [FoundCode(payload: payload, isMatrix: true, box: .zero)]
        }
        // Even with animations off the stack reconciles hover asynchronously after layout.
        var laidOut = false
        stack.show([original], entering: nil) { laidOut = true }
        try await requireEventually { laidOut }
        let card = try #require(stack.subviews.compactMap { $0 as? CaptureCardView }.first)
        if selected { stack.select(original.id) } else { card.setHovering(true) }
        try await requireEventually { !card.foundCodes.isEmpty }
        let oldMenu = try #require(card.menu(for: try rightClick()))
        let oldEntry = try #require(oldMenu.items.first { $0.representedObject as? String == "old-code" })
        #expect(card.accessibilityCustomActions()?.contains { $0.name == oldEntry.title } == true)

        var saved = original
        saved.savedURL = URL.temporaryDirectory.appending(path: UUID().uuidString)
        stack.replace(saved)
        #expect(try offered(by: card).map(\.payload) == ["old-code"])
        stack.replace(QuickAccessItem(
            id: original.id, fileURL: original.fileURL, thumbnail: QuickAccessController.hiddenThumbnail,
            pixelWidth: original.pixelWidth, pixelHeight: original.pixelHeight, displayID: 0
        ))
        #expect(try offered(by: card).isEmpty)
        #expect(card.accessibilityCustomActions()?.contains { $0.name == oldEntry.title } == false)
        await Task.yield()
        #expect(scans.count == 1)
        // Closing a menu reconciles the pointer with the window. This stack is detached,
        // so establish the simulated hover on the blank before delivering the new pixels.
        if !selected {
            stack.previewHover(original.id)
            try #require(!card.actions.isHidden && !card.isSelected)
        }
        stack.replace(edited)
        try await requireEventually { !card.foundCodes.isEmpty }
        #expect(try offered(by: card).map(\.payload) == ["new-code"])
        #expect(card.accessibilityCustomActions()?.contains { $0.name.contains("new-code") } == true)
        #expect(scans.count == 2 && scans.last === edited.thumbnail)
        let stale = card.performCodeAction(oldEntry, open: { _ in Issue.record("Opened a stale code") }, copy: { _ in
            Issue.record("Copied a stale code")
            return false
        })
        #expect(stale == nil)
    }

    @Test func anOldLookupReturningAfterTheNewOneCannotPublish() async throws {
        let card = try card()
        let original = card.item, edited = try item(id: original.id)
        var pending: CheckedContinuation<Void, Never>?
        defer { pending?.resume() }
        var finished = false
        card.findCodes = { item in
            if item.thumbnail === original.thumbnail {
                await withCheckedContinuation { pending = $0 }
                finished = true
                return [FoundCode(payload: "old", isMatrix: true, box: .zero)]
            }
            return [FoundCode(payload: "new", isMatrix: true, box: .zero)]
        }
        card.setHovering(true)
        try await requireEventually { pending != nil }
        card.setHovering(false)
        card.item = edited
        #expect(card.foundCodes.isEmpty)
        card.isSelected = true
        try await requireEventually { !card.foundCodes.isEmpty }
        pending?.resume()
        pending = nil
        try await requireEventually { finished }
        #expect(try offered(by: card).map(\.payload) == ["new"])
    }

    @Test(arguments: [false, true])
    func codeActionsReportTheWriteResultAndOpenLinksSeparately(succeeds: Bool) async throws {
        let card = try card()
        let payloads = ["plain", "WIFI:T:WPA;S:StudioNet;P:s3cr3t;;", "https://example.com/"]
        card.findCodes = { _ in payloads.map { FoundCode(payload: $0, isMatrix: true, box: .zero) } }
        card.isSelected = true
        try await requireEventually { !card.foundCodes.isEmpty }
        let menu = try #require(card.menu(for: try rightClick()))
        let entries = menu.items.filter { $0.action.map(NSStringFromSelector) == "codeClicked:" }
        var copied: [String] = [], opened: [URL] = []
        let messages = entries.compactMap { entry in
            card.performCodeAction(entry, open: { opened.append($0) }, copy: { copied.append($0); return succeeds })
        }
        let expected = succeeds ? String(localized: "Copied", bundle: .module) : String(localized: "Couldn’t copy", bundle: .module)
        #expect(messages == [expected, expected])
        #expect(copied == ["plain", "s3cr3t"])
        #expect(opened.map(\.absoluteString) == ["https://example.com/"])
    }
}

/// How many times a card looked for codes.
private actor Looks {
    var times = 0
    func count() { times += 1 }
}
