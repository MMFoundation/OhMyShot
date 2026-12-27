import AppKit
import Testing
@testable import OMSDesign

private extension CodeChipsView {
    var chipButtons: [HoverTagButton] { subviews.compactMap { $0 as? HoverTagButton } }
    var displayedCard: NSView? { subviews.first { !($0 is NSButton) } }
}

/// The chips over a selection's codes: where they stand, how the same code twice and too many codes show, and which
/// presses they take. Nothing is shown.
@MainActor
struct CodeChipsViewTests {
    private let wording = CodeChipsView.Wording(
        qrCode: "QR Code", barcode: "Barcode", codes: { "\($0) Codes" }, copy: "Copy", openLink: "Open Link", copied: "Copied"
    )
    private let area = CGRect(x: 100, y: 100, width: 600, height: 400)

    private func chipsView() -> CodeChipsView {
        let chips = CodeChipsView(wording: wording)
        chips.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        return chips
    }

    private func view() -> (CodeChipsView, NSWindow) {
        let view = chipsView()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(view)
        return (view, window)
    }

    /// What a press at `point` (the chips' own flipped points) reaches, asked as the window asks: in the superview's
    /// points.
    private func hit(_ chips: CodeChipsView, at point: CGPoint) -> NSView? {
        chips.hitTest(chips.convert(point, to: chips.superview))
    }

    private func qr(_ payload: String, at origin: CGPoint) -> CodeChipsView.Code {
        CodeChipsView.Code(box: CGRect(origin: origin, size: CGSize(width: 80, height: 80)), isMatrix: true, payload: payload, link: URL(string: payload))
    }

    private func cardButtons(_ view: NSView) -> [NSButton] {
        if let button = view as? NSButton { return [button] }
        return view.subviews.flatMap(cardButtons)
    }

    @Test func aQRCodesChipStandsOnItsTopRightCornerAndABarcodesBesideIt() throws {
        let (chips, window) = view()
        defer { window.close() }
        let bars = CodeChipsView.Code(box: CGRect(x: 300, y: 400, width: 160, height: 50), isMatrix: false, payload: "4006381333931", link: nil)
        chips.show([qr("https://example.com", at: CGPoint(x: 200, y: 200)), bars], in: area)
        let frames = chips.chipButtons.map(\.frame)
        try #require(frames.count == 2)
        // Half over the QR code's top-right corner, reaching outside it.
        #expect(frames[0].midX == 280 && frames[0].midY == 200)
        // Clear of the barcode's bars, on its middle.
        #expect(frames[1].minX >= 460 && frames[1].midY == 425)
    }

    @Test func theSameCodeTwiceIsOneChipAndTooManyCodesAreOne() throws {
        let (chips, window) = view()
        defer { window.close() }
        chips.show([qr("A", at: CGPoint(x: 200, y: 200)), qr("A", at: CGPoint(x: 400, y: 200))], in: area)
        #expect(chips.chipCount == 1 && chips.shownPayloads == ["A"])
        let counted = try #require(chips.chipButtons.first)
        #expect(counted.title == "×2" && counted.showsHoverTag)
        #expect(counted.toolTip == "A" && counted.accessibilityHelp() == "A")
        #expect(counted.hoverTagEdge == .minY && counted.hoverTagGap == 6)

        let many = (0..<6).map { qr("code \($0)", at: CGPoint(x: 120 + CGFloat($0) * 90, y: 300)) }
        for selection in [area, chips.bounds] {
            chips.show(many, in: selection)
            #expect(chips.chipCount == 1 && chips.shownPayloads.count == 6)
            let list = try #require(chips.chipButtons.first)
            #expect(!list.showsHoverTag && list.toolTip == nil)
            let drawn = SelectionChromeView.drawnFrame(for: selection, in: chips.bounds)
            let frame = list.frame
            #expect(drawn.maxX - frame.maxX >= 14 && frame.minY == drawn.minY + 8)
            #expect(hypot(drawn.maxX - frame.maxX, frame.minY - drawn.minY) > 12)
        }
        #expect(hit(chips, at: CGPoint(x: 989, y: 13)) == nil)
    }

    @Test func overlappingChipsStepOutOfEachOthersWay() {
        let (chips, window) = view()
        defer { window.close() }
        chips.show([qr("A", at: CGPoint(x: 200, y: 200)), qr("B", at: CGPoint(x: 202, y: 202))], in: area)
        let frames = chips.chipButtons.map(\.frame)
        #expect(frames.count == 2 && !frames[0].intersects(frames[1]))
    }

    @Test func chipsAvoidBarsAndOneAnotherAfterClampingToScreenEdges() throws {
        let chips = chipsView()
        let bars = [
            CGRect(x: 825, y: 375, width: 160, height: 50),
            CGRect(x: 605, y: 752, width: 160, height: 18),
            CGRect(x: 605, y: 778, width: 160, height: 18),
        ]
        chips.show(bars.enumerated().map {
            CodeChipsView.Code(box: $0.element, isMatrix: false, payload: "\($0.offset)", link: nil)
        }, in: chips.bounds)
        let frames = chips.chipButtons.map(\.frame)
        try #require(frames.count == bars.count)
        #expect(frames[0].maxX <= bars[0].minX - 8 && frames[0].midY == bars[0].midY)
        for (index, frame) in frames.enumerated() {
            #expect(chips.bounds.insetBy(dx: 6, dy: 6).contains(frame))
            #expect(!bars.contains { $0.intersects(frame) })
            #expect(!frames.prefix(index).contains { $0.intersects(frame) })
        }
    }

    @Test func chipsCanMoveUpAndCodesWithoutSpaceKeepKeyboardAccess() throws {
        let chips = chipsView()
        let bottom = ["first", "next"].map {
            CodeChipsView.Code(box: CGRect(x: 200, y: 780, width: 20, height: 20), isMatrix: true, payload: $0, link: nil)
        }
        chips.show(bottom, in: chips.bounds)
        let frames = chips.chipButtons.map(\.frame)
        try #require(frames.count == 2)
        #expect(frames[1].maxY < frames[0].minY)

        let strip = CodeChipsView.Code(box: CGRect(x: 290, y: 0, width: 40, height: 800), isMatrix: false, payload: "strip", link: nil)
        chips.show([qr("beside", at: CGPoint(x: 200, y: 300)), strip], in: chips.bounds)
        #expect(chips.chipCount == 2)
        #expect(chips.chipButtons.allSatisfy { !$0.frame.intersects(strip.box) })

        let full = CodeChipsView.Code(box: chips.bounds, isMatrix: false, payload: "full", link: nil)
        chips.show([full, qr("next", at: CGPoint(x: 400, y: 300))], in: chips.bounds)
        #expect(chips.chipCount == 0)
        for title in ["full", "next", "full"] {
            #expect(chips.openNextCard())
            #expect(chips.displayedCard?.accessibilityLabel() == title)
        }
    }

    /// Only the chips take presses; once a card is open, a press anywhere only closes it.
    @Test func pressesFallThroughExceptOnChipsOrWhileACardIsOpen() throws {
        let (chips, window) = view()
        defer { window.close() }
        chips.show([qr("https://example.com", at: CGPoint(x: 200, y: 200))], in: area)
        #expect(hit(chips, at: CGPoint(x: 600, y: 600)) == nil)
        let button = try #require(chips.chipButtons.first)
        let chip = button.frame
        #expect(hit(chips, at: CGPoint(x: chip.midX, y: chip.midY)) != nil)

        try #require(button.sendAction(button.action, to: button.target))
        #expect(chips.isShowingCard && chips.displayedCard?.frame.isEmpty == false)
        #expect(hit(chips, at: CGPoint(x: 600, y: 600)) === chips)
        chips.dismissCard()
        #expect(!chips.isShowingCard)
        #expect(hit(chips, at: CGPoint(x: 600, y: 600)) == nil)

        chips.clear()
        #expect(chips.chipCount == 0)
    }

    /// A code drawn tight into the selection's corner keeps its chip off the corner handle, inside the code's corner.
    @Test func aChipLeavesTheSelectionsCornerHandleFree() throws {
        let (chips, window) = view()
        defer { window.close() }
        chips.show([qr("A", at: CGPoint(x: area.maxX - 80, y: area.minY))], in: area)
        let frame = try #require(chips.chipButtons.first).frame
        let corner = CGRect(x: area.maxX - 14, y: area.minY - 14, width: 28, height: 28)
        #expect(!frame.intersects(corner))
        #expect(CGRect(x: area.maxX - 80, y: area.minY, width: 80, height: 80).contains(frame))
    }

    /// The keyboard opens the codes' cards one after another, and a card that closes says so.
    @Test func theKeyboardGoesThroughTheCardsAndClosingSaysSo() {
        let (chips, window) = view()
        defer { window.close() }
        var closed = 0
        chips.onCardClosed = { closed += 1 }
        chips.show([qr("A", at: CGPoint(x: 200, y: 200)), qr("B", at: CGPoint(x: 400, y: 200))], in: area)
        #expect(chips.openNextCard() && chips.isShowingCard)
        #expect(chips.openNextCard() && chips.isShowingCard)
        #expect(closed == 0, "Going on to the next card keeps the keyboard with the cards")
        chips.dismissCard()
        #expect(closed == 1)
        chips.clear()
        #expect(!chips.openNextCard())
    }

    @Test func openChecksTheCurrentCardAndPermissionAtClickTime() throws {
        let chips = chipsView()
        let code = qr("https://example.com", at: CGPoint(x: 200, y: 200))
        var allowed = true
        var opened = [URL]()
        chips.canOpenLinks = { allowed }
        chips.onOpen = { opened.append($0) }
        chips.show([code], in: area)
        try #require(chips.openNextCard())
        let original = try #require(chips.displayedCard)
        let buttons = cardButtons(original)
        #expect(buttons.map(\.title) == [wording.copy, wording.openLink])
        #expect(buttons.first?.keyEquivalent == "\r")
        let open = try #require(buttons.first { $0.title == wording.openLink })
        allowed = false
        try #require(open.sendAction(open.action, to: original))
        #expect(opened.isEmpty && !chips.isShowingCard)
        try #require(chips.openNextCard())
        let copyOnly = try #require(chips.displayedCard)
        #expect(cardButtons(copyOnly).map(\.title) == [wording.copy])
        #expect(cardButtons(copyOnly).first?.keyEquivalent == "\r")

        allowed = true
        try #require(chips.openNextCard())
        try #require(open.sendAction(open.action, to: original))
        #expect(opened.isEmpty && chips.isShowingCard)
        let current = try #require(chips.displayedCard)
        let currentOpen = try #require(cardButtons(current).first { $0.title == wording.openLink })
        try #require(currentOpen.sendAction(currentOpen.action, to: currentOpen.target))
        #expect(opened.count == 1 && opened.first == code.link)
    }

    @Test func chipAndCardStayClearOfTheToolbar() throws {
        let chips = chipsView()
        chips.avoiding = CGRect(x: 200, y: 190, width: 400, height: 44)
        chips.show([qr("https://example.com", at: CGPoint(x: 200, y: 200))], in: area)
        let chip = try #require(chips.chipButtons.first)
        #expect(!chip.frame.intersects(chips.avoiding))
        try #require(chips.openNextCard())
        let card = try #require(chips.displayedCard)
        #expect(!card.frame.intersects(chips.avoiding))
        #expect(chips.bounds.contains(card.frame))
    }

    @Test func longPayloadsAreShortenedInTheMiddle() {
        let text = String(repeating: "a", count: 50) + String(repeating: "z", count: 50)
        let short = CodeChipsView.shortened(text, to: 30)
        #expect(short.count == 30 && short.hasPrefix("aaaa") && short.hasSuffix("zzzz") && short.contains("…"))
        #expect(CodeChipsView.shortened("line\nbreak", to: 30) == "line break")
        #expect(CodeChipsView.shortened("👍🏽abc\ndef🇨🇿", to: 6) == "👍🏽abc…🇨🇿")
    }

    @Test func openCardAndChipsRefreshInPlaceOnDisplayChanges() throws {
        let (view, window) = view()
        defer { window.close() }
        view.appearance = NSAppearance(named: .aqua)
        view.show([qr("A", at: CGPoint(x: 200, y: 200)), qr("A", at: CGPoint(x: 400, y: 200))], in: area)
        #expect(view.openNextCard())
        let chip = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
        let card = try #require(view.subviews.last)
        #expect(chip.layer?.backgroundColor == Theme.Material.capsuleFill(dark: false))
        #expect(card.layer?.backgroundColor == Theme.Material.cardFill(dark: false))
        let titleColor = chip.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        view.appearance = NSAppearance(named: .darkAqua)
        view.viewDidChangeEffectiveAppearance()
        #expect(view.isShowingCard && view.subviews.last === card)
        #expect(card.effectiveAppearance.isDark)
        #expect(chip.layer?.backgroundColor == Theme.Material.capsuleFill(dark: true))
        #expect(card.layer?.backgroundColor == Theme.Material.cardFill(dark: true))
        #expect(chip.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != titleColor)
        chip.layer?.borderWidth = 0
        card.layer?.borderColor = nil
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        #expect(chip.layer?.borderWidth == Theme.Material.edgeWidth(contrast: contrast))
        #expect(card.layer?.borderColor == Theme.Material.edge(dark: true, contrast: contrast))
    }
}
