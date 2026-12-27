import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

struct AutomationURLParserTests {
    private func parse(_ string: String) -> Result<AutomationCommand, AutomationURLError> {
        AutomationURLParser.parse(URL(string: string)!, scheme: "ohmyshot")
    }

    @Test func captureAreaWithRegionDisplayAndAction() {
        let result = parse("ohmyshot://capture-area?x=10&y=20&width=300&height=200&display=2&action=copy")
        let region = AutomationRegion(rect: CGRect(x: 10, y: 20, width: 300, height: 200), display: 2)
        #expect(result == .success(.captureArea(region, action: .copy)))
    }

    @Test func captureAreaWithoutParametersAsksTheUserToSelect() {
        #expect(parse("ohmyshot://capture-area") == .success(.captureArea(AutomationRegion(), action: nil)))
    }

    @Test func commandNamesAreCaseInsensitive() {
        #expect(parse("OHMYSHOT://Capture-Fullscreen?action=save") == .success(.captureFullscreen(action: .save)))
    }

    @Test func fullscreenBindsTheRequestedDisplayAndCursorWithoutChangingLegacyActions() throws {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: -3440, y: 50))
        let command = try parse("ohmyshot://capture-fullscreen?display=2&cursor=TRUE&action=pin").get()
        #expect(command == .captureFullscreen(action: .pin, display: 2, cursor: true))
        let region = try #require(command.screenRegion)
        let target = try region.resolved(in: layout, pointer: CGPoint(x: 10, y: 10))
        #expect(target.display == layout.displays[1])
        #expect(target.area == nil)
        #expect(!target.isAvailable(in: DisplayLayout(displays: [DisplayLayoutTests.builtIn])))
        #expect(parse("ohmyshot://capture-fullscreen?cursor=0&future=yes") == .success(.captureFullscreen(action: nil, cursor: false)))
        let legacy = try parse("ohmyshot://capture-fullscreen").get()
        #expect(legacy == .captureFullscreen(action: nil))
        #expect(try legacy.screenRegion?.resolved(in: layout, pointer: CGPoint(x: -10, y: 100)).display.id == 2)
    }

    @Test func timerAcceptsWholeSecondsAndOneShotPointerOverrides() throws {
        let region = AutomationRegion(rect: CGRect(x: 4, y: 8, width: 100, height: 90), display: 2)
        for seconds in [1, 7, 99] {
            let url = "ohmyshot://self-timer?x=4&y=8&width=100&height=90&display=2&seconds=\(seconds)&cursor=no&action=copy"
            let command = try parse(url).get()
            #expect(command == .selfTimer(action: .copy, region: region, seconds: seconds, cursor: false))
            let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: -3440, y: -200))
            let target = try #require(command.screenRegion).resolved(in: layout, pointer: CGPoint(x: 10, y: 10))
            #expect(target.area == CGRect(x: -3436, y: -192, width: 100, height: 90))
            #expect(target.display.id == 2)
            #expect(!target.isAvailable(in: DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))))
        }
    }

    @Test func timerWithoutCoordinatesStillAsksForASelection() throws {
        #expect(parse("ohmyshot://self-timer") == .success(.selfTimer(action: nil)))
        #expect(parse("ohmyshot://self-timer?action=annotate") == .success(.selfTimer(action: .annotate)))
        let command = try parse("ohmyshot://self-timer?seconds=8&display=2&cursor=1").get()
        #expect(command == .selfTimer(action: nil, region: .init(display: 2), seconds: 8, cursor: true))
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        let target = try #require(command.screenRegion).resolved(in: layout, pointer: .zero)
        #expect(target.display.id == 2 && target.area == nil)
    }

    @Test func invalidTargetsCannotBecomeInteractiveOrFallBackToThePointer() throws {
        for command in ["capture-fullscreen", "self-timer"] {
            for value in ["", "0", "-1", "1.5", "two", "99999999999999999999999"] {
                #expect(parse("ohmyshot://\(command)?display=\(value)") == .failure(.invalidParameter(name: "display", value: value)))
            }
            #expect(parse("ohmyshot://\(command)?cursor=maybe") == .failure(.invalidParameter(name: "cursor", value: "maybe")))
            #expect(parse("ohmyshot://\(command)?display=2&DISPLAY=1") == .failure(.invalidParameter(name: "display", value: "1")))
            #expect(parse("ohmyshot://\(command)?x=3&y=4&height=40") == .failure(.missingParameter("width")))
            let request = try parse("ohmyshot://\(command)?display=2&action=save").get()
            let region = try #require(request.screenRegion)
            #expect(throws: AutomationURLError.noSuchDisplay(2)) {
                try region.area(in: DisplayLayout(displays: [DisplayLayoutTests.builtIn]), pointer: .zero)
            }
        }
        for value in ["", "0", "100", "2.5", "-1", "3s"] {
            #expect(parse("ohmyshot://self-timer?seconds=\(value)") == .failure(.invalidParameter(name: "seconds", value: value)))
        }
        #expect(parse("ohmyshot://self-timer?x=NaN&y=1&width=2&height=2") == .failure(.invalidParameter(name: "x", value: "NaN")))
        #expect(parse("ohmyshot://self-timer?x=0&y=1&width=0&height=2") == .failure(.invalidParameter(name: "width", value: "0")))
        #expect(parse("ohmyshot://self-timer?seconds=3&seconds=8") == .failure(.invalidParameter(name: "seconds", value: "8")))
    }

    @Test func partialRegionIsRejected() {
        #expect(parse("ohmyshot://capture-area?x=10&y=20") == .failure(.missingParameter("width")))
    }

    @Test func emptyRegionIsRejected() {
        #expect(parse("ohmyshot://capture-area?x=0&y=0&width=0&height=10") == .failure(.invalidParameter(name: "width", value: "0")))
    }

    @Test func displayNumbersStartAtOne() {
        #expect(parse("ohmyshot://all-in-one?display=0") == .failure(.invalidParameter(name: "display", value: "0")))
        #expect(parse("ohmyshot://all-in-one?display=2") == .success(.allInOne(AutomationRegion(display: 2))))
    }

    @Test func unknownActionIsRejected() {
        #expect(parse("ohmyshot://capture-window?action=print") == .failure(.invalidParameter(name: "action", value: "print")))
    }

    @Test func captureTextReadsFileAndLineBreaks() {
        let result = parse("ohmyshot://capture-text?filepath=/tmp/shot.png&linebreaks=false")
        #expect(result == .success(.captureText(file: URL(filePath: "/tmp/shot.png"), region: AutomationRegion(), lineBreaks: false)))
    }

    @Test func captureFormulaReadsAFileOrAnArea() {
        let file = parse("ohmyshot://capture-formula?filepath=/tmp/formula.png")
        #expect(file == .success(.captureFormula(file: URL(filePath: "/tmp/formula.png"), region: AutomationRegion())))
        #expect((try? file.get())?.readsScreen == false)
        #expect((try? file.get())?.fileURLs == [URL(filePath: "/tmp/formula.png")])
        let area = parse("ohmyshot://capture-formula?x=10&y=20&width=300&height=60")
        #expect(area == .success(.captureFormula(file: nil, region: AutomationRegion(rect: CGRect(x: 10, y: 20, width: 300, height: 60)))))
        #expect((try? area.get())?.readsScreen == true)
    }

    @Test func pinFromClipboardAndTogglePinsAreOhMyShotsOwn() {
        #expect(parse("ohmyshot://pin-from-clipboard") == .success(.pinFromClipboard))
        #expect(parse("ohmyshot://Toggle-Pins?unknown=1") == .success(.togglePins))
        for command in [AutomationCommand.pinFromClipboard, .togglePins] {
            #expect(!command.readsScreen)
            #expect(command.fileURLs.isEmpty)
        }
    }

    /// As the Raycast extension writes them: every reserved character percent-encoded, a plus as %2B.
    @Test func encodedPathsKeepTheirSpacesAndPlusSigns() {
        let result = parse("ohmyshot://pin?filepath=%2FUsers%2Fme%2FDesktop%2Fa%2Bb%20shot.png")
        #expect(result == .success(.pin(file: URL(filePath: "/Users/me/Desktop/a+b shot.png"))))
    }

    @Test func relativeFilePathsAreRejected() {
        #expect(parse("ohmyshot://pin?filepath=shot.png") == .failure(.invalidParameter(name: "filepath", value: "shot.png")))
    }

    @Test func quickAccessOverlayNeedsAFile() {
        #expect(parse("ohmyshot://add-quick-access-overlay") == .failure(.missingParameter("filepath")))
    }

    @Test func scrollingCaptureFlags() {
        #expect(parse("ohmyshot://scrolling-capture?start=true&autoscroll=1") == .success(.scrollingCapture(AutomationRegion(), start: true, autoscroll: true)))
    }

    @Test func openSettingsKeepsTheTab() {
        #expect(parse("ohmyshot://open-settings?tab=shortcuts") == .success(.openSettings(tab: .shortcuts)))
        #expect(parse("ohmyshot://open-settings?tab=quickAccess") == .success(.openSettings(tab: .quickAccess)))
        #expect(parse("ohmyshot://open-settings?tab=QuickAccess") == .success(.openSettings(tab: .quickAccess)))
    }

    @Test func openSettingsTakesCleanShotsTabNames() {
        #expect(parse("ohmyshot://open-settings?tab=wallpaper") == .success(.openSettings(tab: .screenshots)))
        #expect(parse("ohmyshot://open-settings?tab=annotate") == .success(.openSettings(tab: .tools)))
        #expect(parse("ohmyshot://open-settings?tab=cloud") == .success(.openSettings(tab: .sharing)))
        #expect(parse("ohmyshot://open-settings?tab=advanced") == .success(.openSettings(tab: .automation)))
    }

    @Test func openSettingsFallsBackToGeneral() {
        #expect(parse("ohmyshot://open-settings") == .success(.openSettings(tab: .general)))
        #expect(parse("ohmyshot://open-settings?tab=nonsense") == .success(.openSettings(tab: .general)))
    }

    @Test func unknownParametersAreIgnored() {
        #expect(parse("ohmyshot://capture-previous-area?future=1") == .success(.capturePreviousArea(action: nil)))
    }

    @Test func wrongSchemeAndUnknownCommandsAreRejected() {
        #expect(parse("cleanshot://capture-area") == .failure(.wrongScheme("cleanshot")))
        #expect(parse("ohmyshot://make-coffee") == .failure(.unknownCommand("make-coffee")))
    }

    @Test func screenCommandsSayTheyReadTheScreen() {
        #expect(AutomationCommand.captureWindow(action: .pin).readsScreen)
        #expect(AutomationCommand.captureText(file: nil, region: AutomationRegion(), lineBreaks: nil).readsScreen)
        #expect(!AutomationCommand.captureText(file: URL(filePath: "/tmp/a.png"), region: AutomationRegion(), lineBreaks: nil).readsScreen)
        #expect(!AutomationCommand.hideDesktopIcons.readsScreen)
    }

    @Test func replayPermissionDependsOnWhetherTheToggleDisarmsIt() throws {
        let toggle = try parse("ohmyshot://toggle-replay").get()
        #expect(toggle.requiresScreenRecording(replayArmed: false))
        #expect(!toggle.requiresScreenRecording(replayArmed: true))
        #expect(AutomationCommand.saveReplay.requiresScreenRecording(replayArmed: true))
        #expect(AutomationCommand.captureWindow(action: nil).requiresScreenRecording(replayArmed: true))
        #expect(!AutomationCommand.toggleReplayOverlay.requiresScreenRecording(replayArmed: false))
    }

    @Test func fileCommandsReportTheFilesTheyRead() {
        let file = URL(filePath: "/tmp/a.png")
        #expect(AutomationCommand.pin(file: file).fileURLs == [file])
        #expect(AutomationCommand.captureFullscreen(action: nil).fileURLs.isEmpty)
    }

    @Test func extendedCommandsParseWithExpectedRegionsAndScreenAccess() {
        let rect = CGRect(x: 10, y: 20, width: 300, height: 200)
        let region = AutomationRegion(rect: rect, display: 2)

        #expect(parse("ohmyshot://annotate-area") == .success(.annotateArea(AutomationRegion())))
        #expect(parse("ohmyshot://annotate-area?x=10&y=20&width=300&height=200&display=2") == .success(.annotateArea(region)))
        #expect(parse("ohmyshot://annotate-area?x=10") == .failure(.missingParameter("y")))

        #expect(parse("ohmyshot://translate-area") == .success(.translateArea(AutomationRegion())))
        #expect(parse("ohmyshot://translate-area?x=10&y=20&width=300&height=200&display=2") == .success(.translateArea(region)))

        #expect(parse("ohmyshot://pick-color") == .success(.pickColor))
        #expect(parse("ohmyshot://measure") == .success(.measure))
        #expect(parse("ohmyshot://draw-on-screen") == .success(.drawOnScreen))
        #expect(parse("ohmyshot://screen-guides") == .success(.screenGuides))
        #expect(parse("ohmyshot://guides") == .success(.screenGuides))
        #expect(parse("ohmyshot://save-replay") == .success(.saveReplay))
        #expect(parse("ohmyshot://toggle-replay") == .success(.toggleReplay))
        #expect(parse("ohmyshot://replay-overlay") == .success(.toggleReplayOverlay))
        #expect(parse("ohmyshot://toggle-replay-overlay") == .success(.toggleReplayOverlay))

        #expect(AutomationCommand.annotateArea(AutomationRegion()).readsScreen)
        #expect(AutomationCommand.translateArea(AutomationRegion()).readsScreen)
        #expect(AutomationCommand.pickColor.readsScreen)
        #expect(AutomationCommand.measure.readsScreen)
        #expect(AutomationCommand.saveReplay.readsScreen)
        #expect(AutomationCommand.toggleReplay.readsScreen)
        #expect(!AutomationCommand.toggleReplayOverlay.readsScreen)
        #expect(!AutomationCommand.drawOnScreen.readsScreen)
        #expect(!AutomationCommand.screenGuides.readsScreen)

        for cmd: AutomationCommand in [
            .annotateArea(region), .translateArea(region), .pickColor, .measure, .drawOnScreen, .screenGuides, .saveReplay, .toggleReplay, .toggleReplayOverlay,
        ] {
            #expect(cmd.fileURLs.isEmpty)
        }
    }
}

/// URL areas are in their display's own points, from its bottom-left corner.
struct AutomationRegionTests {
    private let pointerOnBuiltIn = CGPoint(x: 100, y: 100)

    @Test func noAreaLeavesTheChoiceToTheUser() throws {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        #expect(try AutomationRegion(display: 2).area(in: layout, pointer: pointerOnBuiltIn) == nil)
    }

    @Test func areaOnTheNumberedDisplay() throws {
        // The 6K display to the left of the built-in one, with its bottom 200 pt below it.
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: -3440, y: -200))
        let region = AutomationRegion(rect: CGRect(x: 10, y: 20, width: 300, height: 200), display: 2)
        #expect(try region.area(in: layout, pointer: pointerOnBuiltIn) == CGRect(x: -3430, y: -180, width: 300, height: 200))
    }

    @Test func areaAboveThePrimaryDisplay() throws {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: -500, y: 1117))
        let region = AutomationRegion(rect: CGRect(x: 0, y: 0, width: 100, height: 50), display: 2)
        #expect(try region.area(in: layout, pointer: pointerOnBuiltIn) == CGRect(x: -500, y: 1117, width: 100, height: 50))
    }

    @Test func withoutADisplayTheOneUnderThePointer() throws {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        let region = AutomationRegion(rect: CGRect(x: 10, y: 10, width: 40, height: 40))
        #expect(try region.area(in: layout, pointer: CGPoint(x: 2000, y: 500)) == CGRect(x: 1738, y: 10, width: 40, height: 40))
        #expect(try region.area(in: layout, pointer: pointerOnBuiltIn) == CGRect(x: 10, y: 10, width: 40, height: 40))
        // A pointer off every display (as it is between screens of different heights) falls back on the primary.
        #expect(try region.area(in: layout, pointer: CGPoint(x: 100, y: 1300)) == CGRect(x: 10, y: 10, width: 40, height: 40))
    }

    @Test func areaPastItsDisplayIsCutToIt() throws {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        let region = AutomationRegion(rect: CGRect(x: 1600, y: 1000, width: 400, height: 400), display: 1)
        #expect(try region.area(in: layout, pointer: pointerOnBuiltIn) == CGRect(x: 1600, y: 1000, width: 128, height: 117))
    }

    @Test func areaOffItsDisplayOrAMissingDisplayIsRefused() {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        let off = CGRect(x: 2000, y: 10, width: 50, height: 50)
        #expect(throws: AutomationURLError.areaOffDisplay(off)) {
            try AutomationRegion(rect: off, display: 1).area(in: layout, pointer: pointerOnBuiltIn)
        }
        #expect(throws: AutomationURLError.noSuchDisplay(3)) {
            try AutomationRegion(rect: CGRect(x: 0, y: 0, width: 10, height: 10), display: 3).area(in: layout, pointer: pointerOnBuiltIn)
        }
    }
}

struct AutomationGateTests {
    let raycast = AutomationCaller(identifier: "com.raycast.macos", displayName: "Raycast")

    @Test func disabledAutomationDeniesEveryone() {
        let decision = AutomationGate.evaluate(caller: raycast, isEnabled: false, approvedCallers: [raycast.identifier])
        #expect(decision == .deny(reason: "automation is turned off in Settings"))
    }

    @Test func unidentifiedSendersAreDenied() {
        #expect(AutomationGate.evaluate(caller: nil, isEnabled: true, approvedCallers: []) == .deny(reason: "the sender could not be identified"))
    }

    @Test func approvedCallersAreAllowed() {
        #expect(AutomationGate.evaluate(caller: raycast, isEnabled: true, approvedCallers: [raycast.identifier]) == .allow)
    }

    @Test func newCallersNeedTheUsersApproval() {
        #expect(AutomationGate.evaluate(caller: raycast, isEnabled: true, approvedCallers: []) == .askUser)
    }

    @Test func refusedCallersAreNotAskedAgain() {
        let decision = AutomationGate.evaluate(caller: raycast, isEnabled: true, approvedCallers: [], deniedCallers: [raycast.identifier])
        #expect(decision == .deny(reason: "Raycast was already refused"))
    }
}

struct SharingP1FixesTests {
    @Test func customDraftValidatesShareXTemplateSyntax() {
        var draft = UploadDestinationDraft(kind: .customHTTP)
        draft.name = "Uploader"
        draft.requestURL = "https://example.com/upload"
        draft.urlTemplate = "{json:data.link}"
        #expect(draft.firstIssue() == nil)

        // Response-only function in requestURL is rejected.
        draft.requestURL = "https://example.com/{response}"
        #expect(draft.firstIssue() != nil)

        // Unterminated brace in urlTemplate is rejected.
        draft.requestURL = "https://example.com/upload"
        draft.urlTemplate = "{json:data.link"
        #expect(draft.firstIssue() != nil)

        // Unsupported function in header value is rejected.
        draft.urlTemplate = "{json:data.link}"
        draft.headers = [.init(name: "Authorization", value: "{unknown:abc}")]
        #expect(draft.firstIssue() != nil)

        // Valid request-scope function in header value passes.
        draft.headers = [.init(name: "X-Name", value: "{filename}")]
        #expect(draft.firstIssue() == nil)
    }

    @Test func secretMissingErrorUsesLocalizedFieldLabels() {
        let s3Secret = UploadError.secretMissing(field: SecretField.s3SecretAccessKey).errorDescription ?? ""
        #expect(!s3Secret.contains("s3.secretAccessKey"))
        #expect(s3Secret.contains("Secret key"))

        let s3Access = UploadError.secretMissing(field: SecretField.s3AccessKeyID).errorDescription ?? ""
        #expect(!s3Access.contains("s3.accessKeyID"))
        #expect(s3Access.contains("Access key ID"))

        let dav = UploadError.secretMissing(field: SecretField.webDAVPassword).errorDescription ?? ""
        #expect(!dav.contains("webdav.password"))
        #expect(dav.contains("Password"))

        let header = UploadError.secretMissing(field: SecretField.header("X-API-Key")).errorDescription ?? ""
        #expect(!header.contains("header:"))
        #expect(header.contains("X-API-Key"))
    }

    @Test func testUploadDeletesTemporaryObjectOnS3AndWebDAV() async throws {
        let secrets = InMemorySecretStore()
        let uploader = Uploader(secrets: secrets, resources: ActiveResources(), sessionConfiguration: StubURLProtocol.configuration)

        let s3Host = "s3-test-cleanup.test"
        let s3Dest = UploadDestination(name: "S3", configuration: .s3(S3Settings(endpoint: URL(string: "https://\(s3Host)")!, bucket: "bk")))
        try secrets.setSecret("ak", field: SecretField.s3AccessKeyID, of: s3Dest.id)
        try secrets.setSecret("sk", field: SecretField.s3SecretAccessKey, of: s3Dest.id)
        StubURLProtocol.install(host: s3Host) { _ in (200, [:], "") }
        _ = try await uploader.testUpload(to: s3Dest)
        #expect(StubURLProtocol.requests(host: s3Host).map(\.method) == ["PUT", "DELETE"])

        let davHost = "dav-test-cleanup.test"
        let davDest = UploadDestination(name: "DAV", configuration: .webDAV(WebDAVSettings(baseURL: URL(string: "https://\(davHost)/dav")!, username: "u")))
        try secrets.setSecret("pw", field: SecretField.webDAVPassword, of: davDest.id)
        StubURLProtocol.install(host: davHost) { _ in (201, [:], "") }
        _ = try await uploader.testUpload(to: davDest)
        #expect(StubURLProtocol.requests(host: davHost).map(\.method) == ["PUT", "DELETE"])
    }
}
