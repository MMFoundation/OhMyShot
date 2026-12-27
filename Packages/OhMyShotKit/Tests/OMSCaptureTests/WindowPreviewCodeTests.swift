import AppKit
import OMSCore
import OMSDesign
import Testing
@testable import OMSCapture

@MainActor
struct WindowPreviewCodeTests {
    private let display = OverlayPanelTestFixtures.retinaDisplay
    private let initial = CGRect(x: 100, y: 200, width: 300, height: 150)

    /// A native preview has black shadow padding around its colored content.
    private func snapshot(in area: CGRect, scale: CGFloat, color: CGColor) throws -> WindowSnapshot {
        let target = WindowTarget(id: 42, frame: initial, ownerName: "Test", title: nil)
        let picture = area.insetBy(dx: -12, dy: -12)
        let context = try OverlayPanelTestFixtures.filledContext(
            width: Int(picture.width * scale), height: Int(picture.height * scale), color: CGColor(gray: 0, alpha: 1)
        )
        context.setFillColor(color)
        context.fill(CGRect(x: 12 * scale, y: 12 * scale, width: area.width * scale, height: area.height * scale))
        let frame = CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: area)
        return WindowSnapshot(
            sessionID: UUID(), target: target, frame: frame, pictureFrame: picture, pixelsPerPoint: scale, capturedAt: Date()
        )
    }

    private func waitForCode(_ payload: String, in view: AllInOneSetupView) async throws {
        let scan = try #require(view.codeScan)
        await scan.value
        try #require(view.codeChips.shownPayloads == [payload])
    }

    @Test func confirmedPreviewReplacesCoveredDesktopAndMovesChipsAtNativeScale() async throws {
        let overlay = OverlayView(display: display)
        defer { overlay.clear() }
        overlay.displayLayout = DisplayLayout(displays: [display])
        overlay.show(try OverlayPanelTestFixtures.solidFrame(on: display), frozen: true)
        overlay.enterAnnotation()
        let view = AllInOneSetupView(display: display, area: initial, offersUpload: false, windowFrames: [initial])
        overlay.addSubview(view)
        // The first visible pixel distinguishes the front window on the black desktop from the selected window.
        view.codeFinder = CodeFinder(isOn: { true }, find: { image in
            let payload = await MainActor.run {
                let frame = CapturedFrame(image: image, hdrImage: nil, displayID: 1, frame: .zero)
                return frame.color(atPixel: 0, 0)?.hex ?? "missing"
            }
            return [FoundCode(payload: payload, isMatrix: true, box: CGRect(x: 40, y: 20, width: 100, height: 100))]
        })
        view.refreshCodes()
        #expect(view.codeSource(in: overlay) == nil)
        let red = try snapshot(in: initial, scale: 2, color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        #expect(view.updateConfirmedWindowGeometry([initial], snapshots: [red]))
        try await waitForCode("#FF0000", in: view)
        let first = try #require(view.codeChips.subviews.first { $0 is NSButton })
        #expect(first.frame.midX == 170 && first.frame.midY == 260)

        // The confirmed pixels change even though the bounds did not.
        let white = try snapshot(in: initial, scale: 2, color: CGColor(gray: 1, alpha: 1))
        #expect(view.updateConfirmedWindowGeometry([initial], snapshots: [white]))
        #expect(view.codeChips.shownPayloads.isEmpty)
        try await waitForCode("#FFFFFF", in: view)

        let moved = initial.offsetBy(dx: 190, dy: 40)
        let green = try snapshot(in: moved, scale: 1, color: CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        #expect(view.updateConfirmedWindowGeometry([moved], snapshots: [green]))
        #expect(view.codeChips.shownPayloads.isEmpty)
        try await waitForCode("#00FF00", in: view)
        let last = try #require(view.codeChips.subviews.first { $0 is NSButton })
        #expect(last.frame.midX == 430 && last.frame.midY == 230)

        // Editing converts the selection to an area of the original frozen desktop.
        #expect(view.setArea(view.frameRect.offsetBy(dx: 1, dy: 0)))
        view.refreshCodes()
        try await waitForCode("#000000", in: view)
    }
}
