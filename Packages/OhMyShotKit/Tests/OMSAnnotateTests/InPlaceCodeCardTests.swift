import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSAnnotate

@MainActor
struct InPlaceCodeCardTests {
    private let scratch = ScratchDefaults()

    @Test(arguments: [false, true])
    func redoRevokesAnAlreadyOpenLink(redaction: Bool) async throws {
        var cancelled = false
        let view = InPlaceAnnotationView(
            frame: try whiteCapture(width: 1000, height: 800), scale: 1, size: CGSize(width: 1000, height: 800),
            selection: CGRect(x: 100, y: 100, width: 600, height: 400),
            actions: .init(copy: { _ in }, save: { _ in }, openInEditor: { _ in }, cancel: { cancelled = true }),
            toolPreferences: EditorToolPreferences(defaults: scratch.make())
        )
        let code = FoundCode(payload: "https://example.com", isMatrix: true, box: CGRect(x: 100, y: 100, width: 80, height: 80))
        view.codeFinder = CodeFinder(isOn: { true }, find: { _ in [code] })
        var opened = [URL]()
        view.codeChips.onOpen = { [weak view] url in
            view?.toolbar.onAction?(.cancel)
            opened.append(url)
        }
        view.begin()
        let box = CGRect(x: 200, y: 200, width: 80, height: 80)
        var document = view.session.document
        document.items = [Annotation(
            shape: redaction ? .redaction(Redaction(rect: box, method: .solid)) : .rectangle(Box(rect: box)), style: Style()
        )]
        view.session.commit(document, actionName: "Add")
        view.toolbar.onAction?(.undo)
        for _ in 0..<100 where view.codeChips.shownPayloads.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(view.session.tool == .select && !view.hasMarks && view.codeChips.canOpenLinks())
        let q = try key("q", keyCode: 12)
        view.keyDown(with: q)
        let card = try #require(view.codeChips.subviews.first { !($0 is NSButton) })
        let open = try #require(buttons(in: card).first { $0.title == CodeChipWording.openLink })
        let chrome = try #require(view.subviews.compactMap { $0 as? SelectionChromeView }.first)
        let reading = chrome.reading
        view.toolbar.onAction?(.redo)
        #expect(view.hasMarks && !view.codeChips.canOpenLinks())
        #expect(!view.codeChips.isShowingCard)
        try #require(open.sendAction(open.action, to: card))
        #expect(opened.isEmpty && !cancelled && chrome.reading == reading)
        view.keyDown(with: q)
        #expect(view.codeChips.isShowingCard)
        let restored = try #require(view.codeChips.subviews.first { !($0 is NSButton) })
        #expect(buttons(in: restored).map(\.title) == [CodeChipWording.copy])
    }
}
