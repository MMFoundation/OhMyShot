import Foundation
import OMSCore
import Testing
@testable import OMSUI

/// What the Settings sidebar's search finds, and where it lands.
@MainActor
struct SettingsSearchTests {
    /// Every row a pane draws is in its pane's search rows, so a search can't miss a row added later: the panes' source
    /// is read for the titles their rows are given.
    @Test func everyRowAPaneDrawsCanBeFound() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/OMSUI/Settings")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let pattern = /SettingsRow\(String\(localized: "((?:[^"\\]|\\.)*)", bundle: \.module\)/
        let drawn = try files.flatMap { file in try String(contentsOf: file, encoding: .utf8).matches(of: pattern).map { String($0.1) } }
        #expect(drawn.count > 40)
        let searched = Set(SettingsTab.allCases.flatMap { $0.searchRows.map(\.title) })
        for title in drawn {
            #expect(searched.contains(title), "\(title) can't be found")
        }
    }

    @Test func aSearchLandsOnTheRowThatHasWhatItFound() {
        #expect(SettingsTab.tools.row(matching: "shadow") == "Pins")
        #expect(SettingsTab.recording.row(matching: "subtitles") == "Live Captions")
        #expect(SettingsTab.recording.row(matching: "spoken language") == "Live Captions")
        #expect(SettingsTab.text.row(matching: "wrap") == "Recognized Text")
        #expect(SettingsTab.text.row(matching: "API key") == "Cloud reading")
        #expect(SettingsTab.capture.row(matching: "shadow") == "Windows")
        #expect(SettingsTab.capture.row(matching: "Capture › Magnifier Style › Size") == "Magnifier Style")
        #expect(SettingsTab.capture.row(matching: "Capture › Magnifier › Size") == "Magnifier")
        #expect(SettingsTab.capture.row(matching: "Snap to windows and panels") == "Selecting")
        #expect(SettingsTab.screenshots.row(matching: "JPEG") == "Format")
        #expect(SettingsTab.screenshots.row(matching: "ask for a name") == "File name")
        #expect(SettingsTab.quickAccess.row(matching: "bottom left") == "Position")
        #expect(SettingsTab.general.row(matching: "nothing like this") == nil)
    }

    /// A pane whose title a search finds comes before one that only has the words in a row, so Return opens it.
    @Test func aPaneNamedByTheSearchComesFirst() {
        let found = SettingsTab.found("text").map(\.tab)
        #expect(found.first == .text)
        #expect(found.contains(.capture))
        // Tools has how pins look; Shortcuts has Hide or Show Pins.
        #expect(SettingsTab.found("pins").map(\.tab) == [.tools, .shortcuts])
        #expect(SettingsTab.found("nothing like this").isEmpty)
    }

    /// What people type, which the panes don't show, finds the row they mean: the first pane found, and the row it
    /// opens on.
    @Test(arguments: [
        ("OCR", SettingsTab.text, "Capture Text"),
        ("hotkey", .shortcuts, nil),
        ("retention", .general, "Keep captures"),
        ("retention ", .general, "Keep captures"),
        ("forever", .general, "Keep captures"),
        ("Keep Forever", .general, "Keep captures"),
        ("delay", .capture, "Self-Timer"),
        ("JPG", .screenshots, "Format"),
        ("HEIC", .screenshots, "Format"),
        ("clipboard", .screenshots, "Clipboard"),
        ("auto save", .screenshots, "After screenshot"),
        ("webcam", .permissions, "Camera"),
        ("S3", .sharing, "Destinations"),
        ("GIF", .recording, "GIF"),
        ("fps", .recording, "Frame rate"),
        ("login item", .general, "Startup"),
        ("eyedropper", .tools, "Copy colors as"),
        ("LaTeX", .text, "Model packs"),
        ("QR code", .capture, "Selecting"),
        ("watermark", .screenshots, "Pictures"),
        ("record keys", .recording, "Studio"),
        ("barcode", .capture, "Selecting"),
        ("no background", .capture, "Windows"),
    ] as [(String, SettingsTab, String?)])
    func whatPeopleTypeReachesTheRowTheyMean(query: String, tab: SettingsTab, row: String?) {
        #expect(SettingsTab.found(query).first?.tab == tab, "\(query) opens \(String(describing: SettingsTab.found(query).first?.tab))")
        #expect(tab.row(matching: query) == row)
    }

    /// Recording's Cursor camera row is found by zoom and follow-mouse queries; unrelated queries find nothing.
    @Test func cursorCameraRowFindsZoomAndFollowMouse() {
        #expect(SettingsTab.recording.row(matching: "zoom") == "Cursor camera")
        #expect(SettingsTab.recording.row(matching: "follow mouse") == "Cursor camera")
        #expect(SettingsTab.found("nonexistent-setting-xyz").isEmpty)
    }

    /// A row the pane doesn't draw now, as Recent uploads before any upload has finished, is neither found nor
    /// landed on.
    @Test func aRowThePaneHidesIsNotFound() {
        #expect(SettingsTab.found("upload history").first?.tab == .sharing)
        #expect(SettingsTab.sharing.anchor(matching: "upload history") == .section("Upload History"))
        #expect(SettingsTab.sharing.row(matching: "uploaded files") == "Recent uploads")
        let hidden: Set = ["Recent uploads"]
        #expect(SettingsTab.sharing.matches("upload history", hiding: hidden) == nil)
        #expect(SettingsTab.sharing.matches("Forget All", hiding: hidden) == nil)
        #expect(SettingsTab.sharing.row(matching: "upload history", hiding: hidden) == nil)
        #expect(SettingsTab.sharing.matches("S3", hiding: hidden) == ["S3"])
    }

    /// The two controls that were missing are found by their own names.
    @Test func theQRCodeAndWatermarkControlsAreFound() {
        #expect(SettingsTab.capture.matches("Find QR codes") == ["Find QR codes and barcodes"])
        #expect(SettingsTab.screenshots.matches("Add a watermark") == ["Add a watermark"])
    }

    /// What a pane shows comes before what it is only known by: a row that shows the word typed is where the search
    /// lands, and a pane with one comes before a pane found only by a hidden word.
    @Test func whatAPaneShowsComesFirst() {
        #expect(SettingsTab.screenshots.matches("clipboard")?.first == "Clipboard")
        // The visible timer preference outranks the Countdown row, which only lists it as a keyword.
        let timer = SettingsTab.found("timer").map(\.tab)
        #expect(timer.first == .capture)
        #expect(timer.contains(.shortcuts) && timer.contains(.recording))
        #expect(SettingsTab.recording.row(matching: "timer") == "While recording")
        #expect(SettingsTab.recording.matches("timer")?.first == "Click the timer to open the OhMyShot menu")
        let accessibility = SettingsTab.found("Accessibility").map(\.tab)
        #expect(accessibility.contains(.text) && accessibility.contains(.permissions))
    }

    /// A word the pane doesn't show is never listed under it: the row it found is, by its title.
    @Test func aRowFoundByAHiddenWordIsListedByItsTitle() {
        #expect(SettingsTab.text.matches("OCR")?.contains("OCR") == false)
        #expect(SettingsTab.text.matches("OCR")?.first == "Capture Text")
        #expect(SettingsTab.permissions.matches("webcam") == ["Camera"])
        // A row that shows what was typed is listed by that, not twice.
        #expect(SettingsTab.screenshots.matches("HEIC") == ["HEIC"])
        // Found by a word the whole pane is known by, a pane lists no rows, as one found by its title.
        #expect(SettingsTab.shortcuts.matches("hotkey") == [])
    }

    /// A catalog's list of words is read apart at commas, or at the 、 and ， of Chinese and Japanese.
    @Test func aListOfWordsIsReadApartAtItsCommas() {
        #expect(SettingsSearchRow.words(in: "OCR, text recognition,  scan ") == ["OCR", "text recognition", "scan"])
        #expect(SettingsSearchRow.words(in: "文字识别、OCR，提取文字") == ["文字识别", "OCR", "提取文字"])
        #expect(SettingsSearchRow.words(in: "") == [])
    }

    @Test func eachPanesRowsHaveTitlesOfTheirOwn() {
        for tab in SettingsTab.allCases {
            let titles = tab.searchRows.map(\.title)
            #expect(Set(titles).count == titles.count, "\(tab) has two rows of one title")
        }
    }

    @Test func searchFindsControlLabelsAndRelatedTerms() {
        #expect(SettingsTab.screenshots.row(matching: "Reset Counter") == "File name")
        #expect(SettingsTab.capture.row(matching: "QR") == "Selecting")
        #expect(SettingsTab.capture.row(matching: "Hide desktop icons while capturing") == "On Screen")
        #expect(SettingsTab.capture.row(matching: "desktop icons") == "On Screen")
        #expect(SettingsTab.quickAccess.row(matching: "Top Left") == "Position")
        #expect(SettingsTab.quickAccess.row(matching: "Close card after action") == "Close cards")
        #expect(SettingsTab.text.row(matching: "Recognition languages") == "Recognition languages")
        #expect(SettingsTab.text.row(matching: "Korean") == "Recognition languages")
        #expect(SettingsTab.text.row(matching: "Claude") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "Ollama") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "Cloud translation") == "Cloud translation")
        #expect(SettingsTab.text.row(matching: "DeepL") == "Cloud translation")
        #expect(SettingsTab.text.row(matching: "machine translation") == "Cloud translation")
        #expect(SettingsTab.text.row(matching: "AppText") == "Text from apps")
        #expect(SettingsTab.text.row(matching: "Formula format") == "Formula format")
        #expect(SettingsTab.text.row(matching: "Plain LaTeX") == "Formula format")
        #expect(SettingsTab.text.row(matching: "Download mirror") == "Download mirror")
        #expect(SettingsTab.text.row(matching: "hf-mirror") == "Download mirror")
        #expect(SettingsTab.sharing.row(matching: "R2") == "Destinations")
        #expect(SettingsTab.sharing.row(matching: "Cloudflare") == "Destinations")
        #expect(SettingsTab.recording.row(matching: "MP4") == "Video format")
        #expect(SettingsTab.automation.row(matching: "Blocked apps") == "Blocked apps")
        #expect(SettingsTab.tools.row(matching: "redlines") == "Guides & Layout")
        #expect(SettingsTab.tools.row(matching: "columns") == "Guides & Layout")
    }

    /// Customize Toolbar… is found by its name, and by what people type for the toolbar under All-In-One's area.
    @Test func allInOnesToolbarIsFound() {
        #expect(SettingsTab.found("Customize Toolbar").first?.tab == .capture)
        #expect(SettingsTab.capture.row(matching: "Customize Toolbar") == "All-In-One")
        #expect(SettingsTab.found("toolbar").first?.tab == .capture)
        #expect(SettingsTab.capture.row(matching: "copy & close") == "All-In-One")
        #expect(SettingsTab.capture.row(matching: "reorder") == "All-In-One")
    }

    /// Go straight to Mark Up is found in All-In-One's row.
    @Test func goingStraightToMarkUpIsFound() {
        #expect(SettingsTab.capture.row(matching: "Go straight to Mark Up") == "All-In-One")
        #expect(SettingsTab.found("straight to Mark Up").first?.tab == .capture)
    }

    /// Shortcut Hints is found by its name and by what people call a list of keys.
    @Test func shortcutHintsAreFound() {
        #expect(SettingsTab.found("Shortcut Hints").first?.tab == .capture)
        for query in ["Shortcut Hints", "cheat sheet", "key list", "question mark"] {
            #expect(SettingsTab.capture.row(matching: query) == "Shortcut Hints", "\(query)")
        }
        // The Shortcuts pane, named by the search, still comes first.
        #expect(SettingsTab.found("shortcut").first?.tab == .shortcuts)
    }

    /// The tool Mark Up starts with and keeping tools in hand are found by their names and by what people call them.
    @Test func recordingActionsFollowTheirVisibleSwitches() {
        for action in ["Copy", "Quick Access", "Save", "Upload"] {
            let path = "Settings › Recording & Replay › After recording › \(action)"
            #expect(SettingsTab.recording.row(matching: path) == "After recording")
            #expect(SettingsTab.recording.row(matching: path, hiding: ["Upload"]) == (action == "Upload" ? nil : "After recording"))
        }
        #expect(SettingsTab.recording.row(matching: "Voice Isolation") == "Audio")
        #expect(SettingsTab.recording.matches("Upload", hiding: ["Upload"]) == nil)
        #expect(SettingsTab.found("Upload", hiding: ["Upload"]).first?.rows == ["Add Destination"])
        #expect(SettingsTab.recording.row(matching: "Recording fps") == "Frame rate")
    }

    @Test func markUpsToolsAreFound() {
        #expect(SettingsTab.capture.row(matching: "Keep tools in hand") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Close after Copy or Save") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Copy and Save replace the saved copy") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Last tool used") == "Mark Up")
        #expect(SettingsTab.capture.row(matching: "Start with") == "Mark Up")
        for query in ["default tool", "continuous", "sticky tool", "keep tool selected"] {
            #expect(SettingsTab.found(query).first?.tab == .capture, "\(query)")
            #expect(SettingsTab.capture.row(matching: query) == "Mark Up", "\(query)")
        }
    }

    /// The Settings window's Liquid Glass background is found by its name and by what people call it, in General's
    /// Appearance row.
    @Test func theWindowsGlassIsFound() {
        #expect(SettingsTab.general.row(matching: "Liquid Glass") == "Appearance")
        for query in ["glass", "translucent", "see-through", "blur"] {
            #expect(SettingsTab.found(query).first?.tab == .general, "\(query)")
            #expect(SettingsTab.general.row(matching: query) == "Appearance", "\(query)")
        }
        // Capture shows a Transparent background; General only knows the word.
        #expect(SettingsTab.found("transparent").first?.tab == .capture)
    }

    /// Animate the selection is found in Text's Capture Text row, by its name and by what people call the way the
    /// selection moves.
    @Test func theSelectionsAnimationIsFound() {
        for query in ["Animate the selection", "animate", "animation", "fade", "breathing", "highlight"] {
            #expect(SettingsTab.text.row(matching: query) == "Capture Text", "\(query)")
        }
        for query in ["Animate the selection", "animate", "fade", "breathing"] {
            #expect(SettingsTab.found(query).first?.tab == .text, "\(query)")
        }
    }

    @Test func hiddenRowsOmitUnrenderedConditionalRows() throws {
        let suite = "SettingsSearchTests-hidden-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = settingsDependencies(defaults: defaults, urlScheme: "ohmyshot")
        let hidden = SettingsWindowController.hiddenRowTitles(for: dependencies)
        #expect(hidden.contains("Updates"))
        #expect(hidden.contains("Recent uploads"))
        #expect(hidden.contains("Model packs"))
        #expect(hidden.contains("Download mirror"))
        #expect(hidden.contains("Formula format"))
        #expect(hidden.contains("Cloud reading"))
        #expect(hidden.contains("Cloud translation"))
        #expect(hidden.contains("Acknowledgments"))
        #expect(SettingsTab.text.row(matching: "Download mirror", hiding: hidden) == nil)
        #expect(SettingsTab.text.row(matching: "Formula format", hiding: hidden) == nil)
        #expect(SettingsTab.text.row(matching: "Cloud reading", hiding: hidden) == nil)
        #expect(SettingsTab.text.row(matching: "Cloud translation", hiding: hidden) == nil)
        #expect(SettingsTab.general.row(matching: "Updates", hiding: hidden) == nil)
    }
}

/// Where the rows added for the save folder, deleting, and hiding the menu bar and Dock land.
@MainActor
struct SettingsSearchNewRowsTests {
    @Test func theSaveFolderIsInGeneral() {
        #expect(SettingsTab.general.row(matching: "save to") == "Save to")
        #expect(SettingsTab.screenshots.row(matching: "save to") == nil)
    }

    @Test func deletingAndHidingAreFound() {
        #expect(SettingsTab.general.row(matching: "permanently") == "Deleting")
        #expect(SettingsTab.screenshots.row(matching: "dock") == "Hide")
        #expect(SettingsTab.recording.row(matching: "dock") == "Hide")
        #expect(SettingsTab.capture.row(matching: "remembers area or window") == "Previous Selection")
    }

    @Test func theTranslationServicesAndTheServersOnThisMacAreFound() {
        #expect(SettingsTab.text.row(matching: "Lara") == "Cloud translation")
        #expect(SettingsTab.text.row(matching: "Translation Services") == "Cloud translation")
        #expect(SettingsTab.text.row(matching: "Gemini") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "LM Studio") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "Jan") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "Osaurus") == "Cloud reading")
        #expect(SettingsTab.text.row(matching: "Local AI") == "Cloud reading")
    }
}
