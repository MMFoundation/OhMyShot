import Foundation
import Observation

@MainActor
package protocol HistoryRetentionProposal: AnyObject {
    var counting: HistoryRetention? { get }
    func cancel()
}

/// User preferences, persisted in the app's defaults domain. Debug and release builds have separate
/// domains because their bundle identifiers differ.
@MainActor
@Observable
public final class SettingsStore {
    public var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: Key.showMenuBarIcon) }
    }

    /// Which items the menu bar shows, and in what order: every item in its own order until chosen. None is
    /// hidden until chosen, so only the order and the items left out are kept.
    public var launcherTiles: LauncherTileLayout {
        didSet {
            defaults.set(launcherTiles.order, forKey: Key.launcherTileOrder)
            defaults.set(launcherTiles.hidden.sorted(), forKey: Key.launcherHiddenTiles)
        }
    }

    /// How the menu bar icon opens on a left click: the four-column cards popover, a compact list popover,
    /// or a native macOS pull-down menu.
    public var menuBarStyle: MenuBarStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: Key.menuBarStyle) }
    }

    /// Which categories the menu bar shows, and in what order (Capture, Tools, More, Images & Pins, App).
    public var menuBarSections: ItemLayout {
        didSet {
            defaults.set(menuBarSections.order, forKey: Key.menuBarSectionOrder)
            defaults.set(menuBarSections.hidden.sorted(), forKey: Key.menuBarHiddenSections)
        }
    }

    public var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: Key.playSounds) }
    }

    /// The Settings window shows what is behind it through Liquid Glass, as the capture menu in the menu bar does,
    /// rather than on its opaque background (Settings › General › Appearance). Off by default: Liquid Glass is kept for
    /// small controls, and rows of settings read best on an opaque ground. Only macOS 26 and later draw it, and Reduce
    /// Transparency and Increase Contrast keep the window opaque whatever this says.
    public var settingsWindowUsesGlass: Bool {
        didSet { defaults.set(settingsWindowUsesGlass, forKey: Key.settingsWindowUsesGlass) }
    }

    /// Whether this app may send daily usage counts.
    public var sendsUsageData: Bool {
        didSet {
            defaults.set(sendsUsageData, forKey: Key.sendsUsageData)
            if sendsUsageData != oldValue { onUsageDataChange?(sendsUsageData) }
        }
    }

    @ObservationIgnored public var onUsageDataChange: ((Bool) -> Void)?

    /// Whether a release build looks for a newer version by itself, about once a day.
    public var checksForUpdates: Bool {
        didSet { defaults.set(checksForUpdates, forKey: Key.checksForUpdates) }
    }

    /// Whether other apps may send `ohmyshot://` commands at all.
    public var automationEnabled: Bool {
        didSet { defaults.set(automationEnabled, forKey: Key.automationEnabled) }
    }

    /// Whether the built-in local MCP server bridge is enabled for AI-assisted video editing (Claude Code, Codex, Cursor).
    /// Off by default: zero background sockets or listeners until explicitly turned on.
    public var mcpEnabled: Bool {
        didSet {
            defaults.set(mcpEnabled, forKey: Key.mcpEnabled)
            if mcpEnabled != oldValue { onMCPEnabledChange?(mcpEnabled) }
        }
    }

    @ObservationIgnored public var onMCPEnabledChange: ((Bool) -> Void)?

    /// Bundle identifiers the user allowed to send commands, or `command-line` for scripts.
    public var approvedAutomationCallers: [String] {
        didSet { defaults.set(approvedAutomationCallers, forKey: Key.approvedAutomationCallers) }
    }

    /// After a capture: put it on the clipboard.
    public var copyAfterCapture: Bool {
        didSet { defaults.set(copyAfterCapture, forKey: Key.copyAfterCapture) }
    }

    /// After a capture: also upload it to the default destination. Off by default, and only offered once a
    /// destination exists; with none the setting does nothing.
    public var uploadAfterCapture: Bool {
        didSet { defaults.set(uploadAfterCapture, forKey: Key.uploadAfterCapture) }
    }

    /// After an upload: put the link on the clipboard. On by default; with it off the link waits on the card
    /// until it is copied from there.
    public var copyLinkAfterUpload: Bool {
        didSet { defaults.set(copyLinkAfterUpload, forKey: Key.copyLinkAfterUpload) }
    }

    /// After a capture: also save a copy to the export location without asking. Off by default;
    /// captures go to the history and are saved from their Quick Access card.
    public var saveAfterCapture: Bool {
        didSet { defaults.set(saveAfterCapture, forKey: Key.saveAfterCapture) }
    }

    /// After a capture: show its Quick Access card.
    public var showQuickAccess: Bool {
        didSet { defaults.set(showQuickAccess, forKey: Key.showQuickAccess) }
    }

    /// After a recording: put its file on the clipboard. The four choices for recordings began as the ones for
    /// screenshots were when recordings first had their own, so no recording is kept differently than before.
    public var copyAfterRecording: Bool {
        didSet { defaults.set(copyAfterRecording, forKey: Key.copyAfterRecording) }
    }

    /// After a recording: show its Quick Access card.
    public var showRecordingQuickAccess: Bool {
        didSet { defaults.set(showRecordingQuickAccess, forKey: Key.showRecordingQuickAccess) }
    }

    /// After a recording: also save a copy to the export location without asking.
    public var saveAfterRecording: Bool {
        didSet { defaults.set(saveAfterRecording, forKey: Key.saveAfterRecording) }
    }

    /// After a recording: also upload it to the default destination; only offered once a destination exists.
    public var uploadAfterRecording: Bool {
        didSet { defaults.set(uploadAfterRecording, forKey: Key.uploadAfterRecording) }
    }

    /// How long captures stay in the history.
    public var historyRetention: HistoryRetention {
        didSet {
            replaceRetentionProposal(with: nil)
            defaults.set(historyRetention.rawValue, forKey: Key.historyRetention)
        }
    }

    /// Settings and Capture History can both be open, but only one picker can have a live proposal.
    package private(set) weak var retentionProposal: (any HistoryRetentionProposal)?

    package func replaceRetentionProposal(with proposal: (any HistoryRetentionProposal)?) {
        retentionProposal?.cancel()
        retentionProposal = proposal
    }

    /// Where saved captures go. Defaults to the Desktop, like macOS's own screenshots.
    public var exportDirectory: URL {
        didSet { defaults.set(exportDirectory.path(percentEncoded: false), forKey: Key.exportDirectory) }
    }

    /// The file format screenshots are saved, dragged out, and uploaded in. The history keeps every capture as PNG.
    public var screenshotFormat: ImageExporter.Format {
        didSet { defaults.set(screenshotFormat.rawValue, forKey: Key.screenshotFormat) }
    }

    /// JPEG's and HEIC's quality, 0.5 to 1.
    public var screenshotQuality: Double {
        didSet { defaults.set(screenshotQuality, forKey: Key.screenshotQuality) }
    }

    /// A screenshot taken on a Retina display is scaled down to 1× where it leaves the app.
    public var savesRetinaAtOneX: Bool {
        didSet { defaults.set(savesRetinaAtOneX, forKey: Key.savesRetinaAtOneX) }
    }

    /// A screenshot is converted to sRGB where it leaves the app; a wide-gamut display captures in Display P3.
    public var convertsToSRGB: Bool {
        didSet { defaults.set(convertsToSRGB, forKey: Key.convertsToSRGB) }
    }

    /// A screenshot gets a 1 px border where it leaves the app.
    public var addsBorder: Bool {
        didSet { defaults.set(addsBorder, forKey: Key.addsBorder) }
    }

    /// Every copy that leaves the app (saved, dragged out, uploaded, copied) carries `watermarkText` tiled across it.
    /// The history keeps the capture as taken, and printing prints it so.
    public var addsWatermark: Bool {
        didSet { defaults.set(addsWatermark, forKey: Key.addsWatermark) }
    }

    /// The watermark's text, for every copy that leaves the app and the first one an editor adds to a picture.
    public var watermarkText: String {
        didSet { defaults.set(watermarkText, forKey: Key.watermarkText) }
    }

    /// Dark or light text for the exported watermark.
    public var watermarkTone: Watermark.Tone {
        didSet { defaults.set(watermarkTone.rawValue, forKey: Key.watermarkTone) }
    }

    /// Opacity for the exported watermark, clamped to `Watermark.opacityRange`.
    public var watermarkOpacity: Double {
        didSet { defaults.set(watermarkOpacity, forKey: Key.watermarkOpacity) }
    }

    /// Relative font size for the exported watermark, clamped to `Watermark.sizeRange`.
    public var watermarkSize: Double {
        didSet { defaults.set(watermarkSize, forKey: Key.watermarkSize) }
    }

    /// Only the latest reservation can return its number, even across a counter reset.
    @ObservationIgnored var fileCounterGeneration = UUID()

    /// Resets `{counter}` back to 1.
    public func resetFileCounter() {
        fileCounterGeneration = UUID()
        nextFileNumber = Default.nextFileNumber
    }

    /// The pattern saved files are named from: `{date}`, `{time}`, `{app}`, `{window}`, and `{counter}`.
    public var fileNamePattern: String {
        didSet { defaults.set(fileNamePattern, forKey: Key.fileNamePattern) }
    }

    /// The number the next saved file takes for `{counter}`. It counts files saved, and starts at 1.
    public internal(set) var nextFileNumber: Int {
        didSet { defaults.set(nextFileNumber, forKey: Key.nextFileNumber) }
    }

    /// Saving asks for the file's name first, in a small panel that offers the one the pattern gives.
    public var asksForFileName: Bool {
        didSet { defaults.set(asksForFileName, forKey: Key.asksForFileName) }
    }

    /// What a screenshot puts on the clipboard: the picture alone, or the file as well.
    public var clipboardFormat: ClipboardFormat {
        didSet { defaults.set(clipboardFormat.rawValue, forKey: Key.clipboardFormat) }
    }

    /// After Capture Text: open the Recognized Text window directly instead of only copying to the clipboard.
    /// Off by default; holding Option while selecting reverses whichever mode is active.
    public var captureTextOpensInWindow: Bool {
        didSet { defaults.set(captureTextOpensInWindow, forKey: Key.captureTextOpensInWindow) }
    }

    /// Capture Text's selection, highlighted while its text is read, breathes once the reading takes over a second and
    /// fades once the text is copied (quickly, with the beep, when there was none). Off, it keeps still and goes at once,
    /// for captures one after another; so do Capture Formula's, Translate Area's, and Translate Text's. On by default;
    /// Reduce Motion keeps it still whatever this says.
    public var animatesTextSelection: Bool {
        didSet { defaults.set(animatesTextSelection, forKey: Key.animatesTextSelection) }
    }

    /// After Capture Text: also show a card with what was copied. Off by default: the selection's
    /// highlight fading out says the text is on the clipboard.
    public var showTextResult: Bool {
        didSet { defaults.set(showTextResult, forKey: Key.showTextResult) }
    }

    /// The small copied-text/formula card stands by its selection, or in the bottom-left corner of that display.
    public var textResultPosition: TextResultPosition {
        didSet { defaults.set(textResultPosition.rawValue, forKey: Key.textResultPosition) }
    }

    /// Seconds a copied-text/formula card the user asked for (Show the copied text) stays before closing; 0 keeps
    /// it open until closed. Cards that say something went wrong keep at least their own time.
    public var textResultCloseAfter: Int {
        didSet { defaults.set(textResultCloseAfter, forKey: Key.textResultCloseAfter) }
    }

    /// The delays Settings offers for closing the text card, in seconds; 0 is never. Separate from Quick Access's.
    public static let textResultCloseDelays = [0, 1, 2, 3, 4, 5, 10, 20, 30, 60]

    /// What the card has always stayed: the default of `textResultCloseAfter`.
    public static let defaultTextResultCloseAfter = 4

    /// Capture Text and new Recognized Text windows keep the image's detected line breaks by default.
    /// A window's line-break choice changes only that window, without changing this saved default.
    public var textRecognitionKeepsLineBreaks: Bool {
        didSet { defaults.set(textRecognitionKeepsLineBreaks, forKey: Key.textRecognitionKeepsLineBreaks) }
    }

    /// Whether recognized text wraps to the window's width by default. Each Recognized Text window
    /// takes this value when it opens and can change its own wrapping without changing the default.
    public var textRecognitionWrapsText: Bool {
        didSet { defaults.set(textRecognitionWrapsText, forKey: Key.textRecognitionWrapsText) }
    }

    /// Capture Text and the Recognized Text window take the characters the app under the selection shows, through
    /// Accessibility, for the lines it shows alike (L0, Docs/ocr.md › Text from apps). Off by default: it needs
    /// Accessibility, asked for when it is turned on.
    public var readsAppText: Bool {
        didSet { defaults.set(readsAppText, forKey: Key.readsAppText) }
    }

    /// The language text is translated into, as "zh-Hans" or "ja"; empty for automatic: the first
    /// preferred language the text is not already in.
    public var translationTarget: String {
        didSet { defaults.set(translationTarget, forKey: Key.translationTarget) }
    }

    /// The cloud model text is translated with in place of this Mac (Settings › Text › Cloud translation, Docs/ocr.md ›
    /// Translation with a cloud model), one `CloudModelStore` keeps, as chosen; nil, as a new install has it, for this
    /// Mac's translation. A choice whose model can't be found as it was chosen translates on this Mac
    /// (`CloudModelStore.model(chosen:)`).
    public var translationModel: CloudModel.Choice? {
        didSet { defaults.set(translationModel.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.translationModel) }
    }

    /// How Live Translate places translations over the live screen: replacing source text in place or beside it.
    public var liveTranslationPlacement: LiveTranslationPlacement {
        didSet { defaults.set(liveTranslationPlacement.rawValue, forKey: Key.liveTranslationPlacement) }
    }

    /// Whether Live Translate's overlay appears in screen recordings (and streams). On by default.
    public var liveTranslationAppearsInRecordings: Bool {
        didSet { defaults.set(liveTranslationAppearsInRecordings, forKey: Key.liveTranslationAppearsInRecordings) }
    }

    /// Explicit BCP-47 languages for Vision text recognition; empty uses the automatic preferred set.
    public var ocrLanguages: [String] {
        didSet { defaults.set(ocrLanguages, forKey: Key.ocrLanguages) }
    }

    /// Installed model pack IDs that are temporarily disabled without deleting their files on disk.
    public var disabledModelPacks: [String] {
        didSet { defaults.set(disabledModelPacks, forKey: Key.disabledModelPacks) }
    }

    /// Whether the installed Chinese & Japanese second-reading pack is also used in Capture Text.
    public var usesSecondReadingInCaptureText: Bool {
        didSet { defaults.set(usesSecondReadingInCaptureText, forKey: Key.usesSecondReadingInCaptureText) }
    }

    /// Remembered Auto-scroll speed multiplier for Scrolling Capture (0.25 to 3.0).
    public var scrollingAutoSpeed: Double {
        didSet { defaults.set(scrollingAutoSpeed, forKey: Key.scrollingAutoSpeed) }
    }

    /// How copied LaTeX formulas are delimited (`raw`, `$…$`, `$$…$$`, or `\(…\)`).
    public var formulaDelimiter: FormulaDelimiter {
        didSet { defaults.set(formulaDelimiter.rawValue, forKey: Key.formulaDelimiter) }
    }

    /// Optional custom Hugging Face mirror base URL (e.g. `https://hf-mirror.com`) tried before huggingface.co.
    public var modelPackMirrorURL: String {
        didSet { defaults.set(modelPackMirrorURL, forKey: Key.modelPackMirrorURL) }
    }

    /// Temporarily hides desktop icons while capturing or recording without keeping a persistent cover when idle.
    public var hidesDesktopIconsWhileCapturing: Bool {
        didSet { defaults.set(hidesDesktopIconsWhileCapturing, forKey: Key.hidesDesktopIconsWhileCapturing) }
    }

    public func isModelPackEnabled(_ packID: String) -> Bool {
        !disabledModelPacks.contains(packID)
    }

    public func setModelPackEnabled(_ enabled: Bool, for packID: String) {
        if enabled {
            disabledModelPacks.removeAll { $0 == packID }
        } else if !disabledModelPacks.contains(packID) {
            disabledModelPacks.append(packID)
        }
    }

    /// Hold the screen still while selecting, so hover states and open menus can be captured.
    public var freezeScreen: Bool {
        didSet { defaults.set(freezeScreen, forKey: Key.freezeScreen) }
    }

    /// Whether screenshots show the pointer, where it was when they were taken. Off by default, as macOS's own are.
    public var screenshotShowsCursor: Bool {
        didSet { defaults.set(screenshotShowsCursor, forKey: Key.screenshotShowsCursor) }
    }

    /// How the capture overlay's magnifier shows the pixels at the pointer: magnified (the default), at their own size, or not
    /// at all.
    public var captureLoupeStyle: CaptureLoupeStyle {
        didSet { defaults.set(captureLoupeStyle.rawValue, forKey: Key.captureLoupeStyle) }
    }

    /// The square and the actual-size lens's size; Small leaves more of the screen visible.
    public var captureLoupeSize: CaptureLoupeSize {
        didSet { defaults.set(captureLoupeSize.rawValue, forKey: Key.captureLoupeSize) }
    }

    /// How the magnifier is drawn, and which one Command brings up.
    public var captureLoupeLook: CaptureLoupeLook {
        didSet { defaults.set(try? JSONEncoder().encode(captureLoupeLook), forKey: Key.captureLoupeLook) }
    }

    /// When lines through the pointer cross the display while an area is chosen.
    public var captureGuideLines: CaptureGuideLines {
        didSet { defaults.set(captureGuideLines.rawValue, forKey: Key.captureGuideLines) }
    }

    /// When the capture overlay lists the keys that work right then in a panel in a corner of the screen: always (the
    /// default, so they are found without knowing ?), once ? is pressed, or never.
    public var shortcutHints: ShortcutHints {
        didSet { defaults.set(shortcutHints.rawValue, forKey: Key.shortcutHints) }
    }

    /// The shape Shift keeps while an area is dragged out, as "16:9"; empty for a square.
    public var areaShape: String {
        didSet { defaults.set(areaShape, forKey: Key.areaShape) }
    }

    /// The shape Shift keeps, or nil for a square.
    public var areaRatio: AspectRatio? {
        AspectRatio(label: areaShape)
    }

    /// On a frozen screen, the edges of a selection snap to the blocks of text near them. Off by default: it
    /// pulls edges as the pointer passes, which only a person who wants it should have to put up with.
    public var snapSelectionToText: Bool {
        didSet { defaults.set(snapSelectionToText, forKey: Key.snapSelectionToText) }
    }

    /// While an area is chosen, the window or part of one under the pointer is highlighted and a click takes it.
    public var snapSelectionToElements: Bool {
        didSet { defaults.set(snapSelectionToElements, forKey: Key.snapSelectionToElements) }
    }

    /// QR codes and barcodes are looked for: a chip over each one in a selection that stays on a frozen screen
    /// (in-place annotation, All-In-One's frame), and an item for each in a screenshot's Quick Access card menu, to
    /// copy what it says or open its web page. On by default: nothing shows unless there is a code.
    public var showsCodesInSelection: Bool {
        didSet { defaults.set(showsCodesInSelection, forKey: Key.showsCodesInSelection) }
    }

    /// How long Self-Timer waits, in seconds, between choosing what to capture and capturing it.
    public var selfTimerDelay: Int {
        didSet { defaults.set(selfTimerDelay, forKey: Key.selfTimerDelay) }
    }

    /// The delays Self-Timer offers, in seconds.
    public static let selfTimerDelays = [2, 3, 5, 10, 15]

    /// Pins' corners, in points; 0 is square. Pins have their own look, apart from how captures are taken.
    public var pinCornerRadius: Double {
        didSet { defaults.set(pinCornerRadius, forKey: Key.pinCornerRadius) }
    }

    /// The corner radii Settings offers for pins, in points.
    public static let pinCornerRadii: ClosedRange<Double> = 0...24

    /// Whether pins cast a shadow.
    public var pinShadow: Bool {
        didSet { defaults.set(pinShadow, forKey: Key.pinShadow) }
    }

    /// Whether pins have a hairline edge, so a white picture still reads against a white window.
    public var pinBorder: Bool {
        didSet { defaults.set(pinBorder, forKey: Key.pinBorder) }
    }

    /// Whether pins are in new screenshots, as they are on screen.
    public var pinsAppearInCaptures: Bool {
        didSet { defaults.set(pinsAppearInCaptures, forKey: Key.pinsAppearInCaptures) }
    }

    /// Whether Guides & Layout overlays are included in screenshots taken while active.
    public var guidesAppearInCaptures: Bool {
        didSet { defaults.set(guidesAppearInCaptures, forKey: Key.guidesAppearInCaptures) }
    }

    /// Whether the pins open when the app quits come back at the next launch, kept on this Mac until they close. Until
    /// it is chosen it follows Keep captures: on while captures are kept, off with Never, which keeps nothing on disk.
    public var pinsComeBack: Bool {
        get { pinsComeBackChoice ?? (historyRetention != .never) }
        set { pinsComeBackChoice = newValue }
    }

    /// Bring pins back after relaunch as chosen in Settings, nil until it is.
    private var pinsComeBackChoice: Bool? {
        didSet { defaults.set(pinsComeBackChoice, forKey: Key.pinsComeBack) }
    }

    /// The notation a picked color goes to the clipboard in.
    public var colorFormat: ColorFormat {
        didSet { defaults.set(colorFormat.rawValue, forKey: Key.colorFormat) }
    }

    /// What the ruler reads in; switched with Tab while measuring, and remembered.
    public var measureUnit: MeasureUnit {
        didSet { defaults.set(measureUnit.rawValue, forKey: Key.measureUnit) }
    }

    /// How readily the ruler detects pixel boundaries; adjusted while measuring and remembered.
    public var measureTolerance: MeasureTolerance {
        didSet { defaults.set(measureTolerance.rawValue, forKey: Key.measureTolerance) }
    }

    /// Whether drawn measurement boxes shrink to the content they enclose.
    public var measureSnapsToContent: Bool {
        didSet { defaults.set(measureSnapsToContent, forKey: Key.measureSnapsToContent) }
    }

    // MARK: Recording

    /// Frames per second recordings aim for; Low Power Mode records at 30 whatever this says.
    public var recordingFrameRate: Int {
        didSet { defaults.set(recordingFrameRate, forKey: Key.recordingFrameRate) }
    }

    /// The frame rates Settings offers.
    public static let recordingFrameRates = [30, 60]

    /// HEVC for every recording rather than only those too large for H.264: smaller files, fewer players.
    public var recordingPrefersHEVC: Bool {
        didSet { defaults.set(recordingPrefersHEVC, forKey: Key.recordingPrefersHEVC) }
    }

    /// Maximum output resolution for window and full-screen recordings; `.native` keeps full framebuffer pixels.
    public var recordingResolution: RecordingResolution {
        didSet { defaults.set(recordingResolution.rawValue, forKey: Key.recordingResolution) }
    }

    /// Optional target recording file size in decimal megabytes (0 = Off). When positive, tracks live size while
    /// recording and reports final size pass/fail on finish.
    public var recordingTargetSizeMB: Int {
        didSet {
            let clamped = RecordingSizeTarget.clampedMB(recordingTargetSizeMB)
            if recordingTargetSizeMB != clamped {
                recordingTargetSizeMB = clamped
                return
            }
            defaults.set(clamped, forKey: Key.recordingTargetSizeMB)
        }
    }

    /// When a target file size is set, automatically stops recording before the movie exceeds the target size.
    public var recordingStopsAtTargetSize: Bool {
        didSet { defaults.set(recordingStopsAtTargetSize, forKey: Key.recordingStopsAtTargetSize) }
    }

    /// Seconds counted down between choosing what to record and recording it; 0 starts at once.
    public var recordingCountdown: Int {
        didSet { defaults.set(recordingCountdown, forKey: Key.recordingCountdown) }
    }

    /// The countdowns Settings offers, in seconds.
    public static let recordingCountdowns = [0, 3, 5]

    /// How an area being recorded shows on screen: outlined, the rest of the display dimmed, or framed in red.
    public var recordingHighlight: RecordingHighlight {
        didSet { defaults.set(recordingHighlight.rawValue, forKey: Key.recordingHighlight) }
    }

    /// Whether the pointer is in recordings.
    public var recordingShowsCursor: Bool {
        didSet { defaults.set(recordingShowsCursor, forKey: Key.recordingShowsCursor) }
    }

    /// Whether clicks show in recordings, as the system draws them. Toggled on the recording bar too.
    public var recordingShowsClicks: Bool {
        didSet { defaults.set(recordingShowsClicks, forKey: Key.recordingShowsClicks) }
    }

    /// How clicks show when Show Clicks is on: the system's circles, or accent rings.
    public var recordingClickStyle: ClickStyle {
        didSet { defaults.set(recordingClickStyle.rawValue, forKey: Key.recordingClickStyle) }
    }

    /// Whether recordings take what the Mac plays. Toggled on the recording bar.
    public var recordingSystemAudio: Bool {
        didSet { defaults.set(recordingSystemAudio, forKey: Key.recordingSystemAudio) }
    }

    /// Whether recordings take the microphone. Toggled on the recording bar.
    public var recordingMicrophone: Bool {
        didSet { defaults.set(recordingMicrophone, forKey: Key.recordingMicrophone) }
    }

    /// The microphone recordings take, by its unique ID; empty for the system's default input.
    public var recordingMicrophoneID: String {
        didSet { defaults.set(recordingMicrophoneID, forKey: Key.recordingMicrophoneID) }
    }

    /// Whether the voice is isolated in the microphone of a recording once it is recorded, its background noise taken
    /// away (`VoiceIsolation`). Off: it changes the voice too, and finishing takes longer.
    public var recordingIsolatesVoice: Bool {
        didSet { defaults.set(recordingIsolatesVoice, forKey: Key.recordingIsolatesVoice) }
    }

    /// Whether the small bar with the time, Pause, Restart, Delete, and Stop shows by what is recorded.
    public var recordingShowsControls: Bool {
        didSet { defaults.set(recordingShowsControls, forKey: Key.recordingShowsControls) }
    }

    /// A primary click on the recording timer opens the normal menu instead of stopping the recording.
    public var recordingTimerOpensMenu: Bool {
        didSet { defaults.set(recordingTimerOpensMenu, forKey: Key.recordingTimerOpensMenu) }
    }

    /// Live speech and translation are opt-in and use audio already selected for the recording.
    public var recordingCaptions: RecordingCaptionSettings {
        didSet { defaults.set(try? JSONEncoder().encode(recordingCaptions), forKey: Key.recordingCaptions) }
    }

    /// Whether recordings show the keys pressed. Toggled on the recording bar.
    public var recordingShowsKeystrokes: Bool {
        didSet { defaults.set(recordingShowsKeystrokes, forKey: Key.recordingShowsKeystrokes) }
    }

    /// Which keys recordings show: every key, or shortcuts and function keys only.
    public var recordingKeystrokeMode: KeystrokeMode {
        didSet { defaults.set(recordingKeystrokeMode.rawValue, forKey: Key.recordingKeystrokeMode) }
    }

    /// Whether a Studio recording writes down the keys pressed even when the bar's Show Keystrokes is off, so
    /// Studio can show them afterwards. Which keys is the Keystrokes choice above.
    public var recordingKeepsKeysForStudio: Bool {
        didSet { defaults.set(recordingKeepsKeysForStudio, forKey: Key.recordingKeepsKeysForStudio) }
    }

    /// Whether recordings show the camera in a bubble. Chosen on the recording bar.
    public var recordingCamera: Bool {
        didSet { defaults.set(recordingCamera, forKey: Key.recordingCamera) }
    }

    /// The camera recordings show, by its unique ID; empty for the system's default.
    public var recordingCameraID: String {
        didSet { defaults.set(recordingCameraID, forKey: Key.recordingCameraID) }
    }

    /// How the camera's bubble looks. Chosen from the camera's menu on the recording bar.
    public var recordingCameraStyle: CameraStyle {
        didSet {
            defaults.set(recordingCameraStyle.shape.rawValue, forKey: Key.recordingCameraShape)
            defaults.set(recordingCameraStyle.size.rawValue, forKey: Key.recordingCameraSize)
            defaults.set(recordingCameraStyle.mirrored, forKey: Key.recordingCameraMirrored)
        }
    }

    /// What the recording bar opens with: the last of Video and GIF chosen on it. Studio is never kept, so a take for
    /// Studio, which leaves the pointer and the camera out for Studio to draw, is never followed by another by mistake.
    public var recordingOutput: RecordingOutput {
        didSet {
            // Sound alone is Record Audio's, never the bar's.
            if recordingOutput == .studio || recordingOutput == .audio {
                recordingOutput = oldValue
            } else {
                defaults.set(recordingOutput.rawValue, forKey: Key.recordingOutput)
            }
        }
    }

    /// Frames per second in a GIF: more is smoother and larger.
    public var recordingGIFFrameRate: Int {
        didSet { defaults.set(recordingGIFFrameRate, forKey: Key.recordingGIFFrameRate) }
    }

    /// Whether recordings automatically zoom into clicks up to 10×.
    public var recordingClickToZoom: Bool {
        didSet { defaults.set(recordingClickToZoom, forKey: Key.recordingClickToZoom) }
    }

    /// Zoom factor used for click-to-zoom (1.2× to 10×).
    public var recordingClickZoomScale: Double {
        didSet {
            let clamped = Self.clampedRecordingZoom(recordingClickZoomScale)
            if clamped != recordingClickZoomScale { recordingClickZoomScale = clamped; return }
            defaults.set(clamped, forKey: Key.recordingClickZoomScale)
        }
    }

    /// Whether the recording camera smoothly follows the mouse pointer throughout the recording.
    public var recordingFollowMouse: Bool {
        didSet { defaults.set(recordingFollowMouse, forKey: Key.recordingFollowMouse) }
    }

    /// Zoom factor used while following the mouse pointer (1.2× to 10×).
    public var recordingFollowZoomScale: Double {
        didSet {
            let clamped = Self.clampedRecordingZoom(recordingFollowZoomScale)
            if clamped != recordingFollowZoomScale { recordingFollowZoomScale = clamped; return }
            defaults.set(clamped, forKey: Key.recordingFollowZoomScale)
        }
    }

    /// Whether zoomed frames use sharp bicubic + luminance sharpening to keep UI text crisp up to 10×.
    public var recordingSharpZoom: Bool {
        didSet { defaults.set(recordingSharpZoom, forKey: Key.recordingSharpZoom) }
    }

    /// Zoom presets offered in Settings and the recording bar (up to 10×).
    public static let recordingZoomPresets: [Double] = [1.5, 2.0, 2.5, 3.0, 5.0, 8.0, 10.0]

    /// A saved scale can be between presets. Keep it selectable until the user chooses a new one.
    package static func recordingZoomPresets(including current: Double) -> [Double] {
        let scale = clampedRecordingZoom(current)
        guard !recordingZoomPresets.contains(scale) else { return recordingZoomPresets }
        return (recordingZoomPresets + [scale]).sorted()
    }

    package static func recordingZoomLabel(_ scale: Double) -> String {
        scale.formatted(.number.precision(.fractionLength(0...16))) + "×"
    }

    public nonisolated static func clampedRecordingZoom(_ value: Double) -> Double {
        guard value.isFinite else { return 2.5 }
        return min(max(value, 1.2), 10.0)
    }

    /// The GIF frame rates Settings offers.
    public static let recordingGIFFrameRates = [10, 15, 20, 30]

    /// What clips saved from Instant Replay keep of the sound buffered with them.
    public var replaySound: ReplaySound {
        didSet { defaults.set(replaySound.rawValue, forKey: Key.replaySound) }
    }

    /// Whether Instant Replay stays armed continuously (remembered across app launches).
    public var replayEnabled: Bool {
        didSet { defaults.set(replayEnabled, forKey: Key.replayEnabled) }
    }

    /// How many seconds of recent screen activity Instant Replay keeps in its rolling buffer.
    public var replayDuration: ReplayDuration {
        didSet { defaults.set(replayDuration.rawValue, forKey: Key.replayDuration) }
    }

    public var replayQuickSaveDuration: ReplayDuration {
        didSet { defaults.set(replayQuickSaveDuration.rawValue, forKey: Key.replayQuickSaveDuration) }
    }

    public var effectiveReplayQuickSaveDuration: ReplayDuration {
        replayQuickSaveDuration.limited(to: replayDuration)
    }

    /// Output resolution cap for Instant Replay buffers. Defaults to 1080p for low memory and CPU overhead.
    public var replayResolution: RecordingResolution {
        didSet { defaults.set(replayResolution.rawValue, forKey: Key.replayResolution) }
    }

    /// Frame rate for Instant Replay buffers (30 or 60 fps).
    public var replayFrameRate: Int {
        didSet { defaults.set(replayFrameRate, forKey: Key.replayFrameRate) }
    }

    /// Effective Instant Replay frame rate: steps down to 30 in Low Power Mode.
    public var replayFramesPerSecond: Int {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? min(replayFrameRate, 30) : replayFrameRate
    }

    /// Whether Instant Replay prefers HEVC hardware encoding (smaller ring buffer and >4096 px support).
    public var replayPrefersHEVC: Bool {
        didSet { defaults.set(replayPrefersHEVC, forKey: Key.replayPrefersHEVC) }
    }

    /// Live microphone mute state for Instant Replay; toggles immediately without restarting active buffers.
    public var replayMicrophoneMuted: Bool {
        didSet { defaults.set(replayMicrophoneMuted, forKey: Key.replayMicrophoneMuted) }
    }

    /// Corner placement for the unobtrusive ShadowPlay-style on-screen status indicator (`.off` hides it).
    public var replayHUDPosition: ReplayHUDPosition {
        didSet { defaults.set(replayHUDPosition.rawValue, forKey: Key.replayHUDPosition) }
    }

    /// Whether saving an Instant Replay clip shows a non-intrusive corner toast notification with quick actions.
    public var replayShowsSaveToast: Bool {
        didSet { defaults.set(replayShowsSaveToast, forKey: Key.replayShowsSaveToast) }
    }

    /// Whether saving an Instant Replay clip plays a crisp confirmation sound (also respects global `playSounds`).
    public var replayPlaysSaveSound: Bool {
        didSet { defaults.set(replayPlaysSaveSound, forKey: Key.replayPlaysSaveSound) }
    }

    /// Which display(s) Instant Replay keeps in its rolling buffer.
    public var replayTargetMode: ReplayTargetMode {
        didSet { defaults.set(replayTargetMode.rawValue, forKey: Key.replayTargetMode) }
    }

    /// Only stable identities go to disk. A legacy list of display numbers proves no device's identity.
    public var replayDisplays: ReplayDisplaySelection {
        didSet {
            defaults.set(replayDisplays.stored, forKey: Key.replayDisplays)
            defaults.removeObject(forKey: Key.replayDisplayIDs)
        }
    }

    /// Whether Instant Replay automatically pauses background buffering while macOS Low Power Mode is active.
    public var replayPauseInLowPowerMode: Bool {
        didSet { defaults.set(replayPauseInLowPowerMode, forKey: Key.replayPauseInLowPowerMode) }
    }

    /// Frame rates offered for Instant Replay.
    public static let replayFrameRates = [30, 60]
    public static let defaultReplayFrameRate = 30

    /// Hide Desktop Icons: a picture of the wallpaper covers them, and does again after a relaunch.
    public var hidesDesktopIcons: Bool {
        didSet { defaults.set(hidesDesktopIcons, forKey: Key.hidesDesktopIcons) }
    }

    /// Window screenshots keep the window's shadow, as macOS's do.
    public var windowShadow: Bool {
        didSet { defaults.set(windowShadow, forKey: Key.windowShadow) }
    }

    /// What window screenshots are put on; Option held as the window is clicked takes it the other way round.
    public var windowBackground: WindowBackground {
        didSet { defaults.set(windowBackground.rawValue, forKey: Key.windowBackground) }
    }

    /// A click on a window in All-In-One's Auto captures it at once, as Capture on the bar would, rather than framing it
    /// to choose what to do with it. Off by default: a click frames the window.
    public var allInOneCapturesClickedWindow: Bool {
        didSet { defaults.set(allInOneCapturesClickedWindow, forKey: Key.allInOneCapturesClickedWindow) }
    }

    /// A window clicked or an area dragged over in All-In-One with nothing chosen first is marked up in place at once,
    /// as Mark Up would, rather than framed with the bar of every way to take it (Settings › Capture › All-In-One ›
    /// Go straight to Mark Up). Off by default: what is chosen is framed.
    public var allInOneMarksUpChosenArea: Bool {
        didSet { defaults.set(allInOneMarksUpChosenArea, forKey: Key.allInOneMarksUpChosenArea) }
    }

    /// All-In-One opens with the area it last captured, framed to adjust or take again. Off by default: All-In-One opens
    /// with nothing chosen.
    public var allInOneRemembersArea: Bool {
        didSet {
            defaults.set(allInOneRemembersArea, forKey: Key.allInOneRemembersArea)
            if !allInOneRemembersArea { allInOneArea = nil }
        }
    }

    /// Which buttons the toolbar under All-In-One's area shows, and in what order (Settings › Capture › All-In-One ›
    /// Customize Toolbar…): every button in its own order, Copy & Close left out, until chosen.
    public var allInOneToolbar: ItemLayout {
        didSet {
            defaults.set(allInOneToolbar.order, forKey: Key.allInOneToolbarOrder)
            defaults.set(allInOneToolbar.hidden.sorted(), forKey: Key.allInOneToolbarHidden)
            defaults.set(allInOneToolbar.shown.sorted(), forKey: Key.allInOneToolbarShown)
        }
    }

    /// Which of All-In-One's modes the bar at the foot of the screen shows before an area is chosen, and in what order,
    /// after Auto, Area, Window, and Screen (Customize Toolbar… too): every mode in its own order until chosen. None is
    /// hidden until chosen, so only the order and the modes left out are kept.
    public var allInOneModes: ItemLayout {
        didSet {
            defaults.set(allInOneModes.order, forKey: Key.allInOneModesOrder)
            defaults.set(allInOneModes.hidden.sorted(), forKey: Key.allInOneModesHidden)
        }
    }

    /// Screenshots of an area or a display leave out the menu bar and the Dock, the wallpaper showing in their place.
    /// Off by default: a screenshot is the screen as it shows. A window's capture never has them anyway.
    public var screenshotsHideMenuBar: Bool {
        didSet { defaults.set(screenshotsHideMenuBar, forKey: Key.screenshotsHideMenuBar) }
    }

    public var screenshotsHideDock: Bool {
        didSet { defaults.set(screenshotsHideDock, forKey: Key.screenshotsHideDock) }
    }

    /// Recordings of an area or a display leave out the menu bar and the Dock, chosen apart from screenshots.
    public var recordingsHideMenuBar: Bool {
        didSet { defaults.set(recordingsHideMenuBar, forKey: Key.recordingsHideMenuBar) }
    }

    public var recordingsHideDock: Bool {
        didSet { defaults.set(recordingsHideDock, forKey: Key.recordingsHideDock) }
    }

    /// What screenshots leave out of the screen.
    public var screenshotHiddenChrome: HiddenChrome {
        HiddenChrome(menuBar: screenshotsHideMenuBar, dock: screenshotsHideDock)
    }

    /// What recordings leave out of the screen.
    public var recordingHiddenChrome: HiddenChrome {
        HiddenChrome(menuBar: recordingsHideMenuBar, dock: recordingsHideDock)
    }

    /// Capture Area opens the way it was last left: choosing an area, or pointing at windows. Off by default: it opens on
    /// an area, as the system's screenshot shortcut does.
    public var remembersCaptureMethod: Bool {
        didSet { defaults.set(remembersCaptureMethod, forKey: Key.remembersCaptureMethod) }
    }

    /// The way Capture Area was last left, kept across launches; it opens that way only while `remembersCaptureMethod`.
    public var lastCaptureMethod: CaptureMethod {
        didSet { defaults.set(lastCaptureMethod.rawValue, forKey: Key.lastCaptureMethod) }
    }

    /// How Capture Area opens now.
    public var captureAreaMethod: CaptureMethod {
        remembersCaptureMethod ? lastCaptureMethod : .area
    }

    /// The area All-In-One last captured, kept across launches.
    public var allInOneArea: RememberedArea? {
        didSet { defaults.set(allInOneArea.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.allInOneArea) }
    }

    // MARK: Quick Access

    /// The corner Quick Access cards stack in.
    public var quickAccessCorner: QuickAccessCorner {
        didSet { defaults.set(quickAccessCorner.rawValue, forKey: Key.quickAccessCorner) }
    }

    /// How far in from their corner Quick Access cards stand, in points (`QuickAccessPreferences.offset`): zero in the
    /// corner itself. Holding Option and dragging the cards sets it, with the corner; choosing a corner clears it.
    public var quickAccessOffset: CGSize {
        didSet {
            defaults.set(Double(quickAccessOffset.width), forKey: Key.quickAccessOffsetX)
            defaults.set(Double(quickAccessOffset.height), forKey: Key.quickAccessOffsetY)
        }
    }

    /// How large Quick Access cards are: Small, Medium, Large, or a width dragged out on a card.
    public var quickAccessSize: QuickAccessSize {
        didSet { defaults.set(quickAccessSize.rawValue, forKey: Key.quickAccessSize) }
    }

    /// Quick Access goes to the display with the pointer. Off by default: the cards stay on the display the
    /// capture was taken on.
    public var quickAccessOnPointerDisplay: Bool {
        didSet { defaults.set(quickAccessOnPointerDisplay, forKey: Key.quickAccessOnPointerDisplay) }
    }

    /// Whether Quick Access automatically tucks to the screen edge when idle, revealing on hover.
    public var quickAccessAutoHidesAtEdge: Bool {
        didSet { defaults.set(quickAccessAutoHidesAtEdge, forKey: Key.quickAccessAutoHidesAtEdge) }
    }

    /// Seconds a Quick Access card stays before it closes by itself; 0, the default, keeps cards until they
    /// are closed.
    public var quickAccessCloseAfter: Int {
        didSet { defaults.set(quickAccessCloseAfter, forKey: Key.quickAccessCloseAfter) }
    }

    /// The delays Settings offers for closing cards, in seconds; 0 is never.
    public static let quickAccessCloseDelays = [0, 1, 2, 3, 5, 10, 20, 30, 60]

    /// What a card does when its time is up.
    public var quickAccessCloseAction: QuickAccessCloseAction {
        didSet { defaults.set(quickAccessCloseAction.rawValue, forKey: Key.quickAccessCloseAction) }
    }

    /// Whether copying, saving, pinning, printing, or dragging a Quick Access card closes it automatically.
    public var quickAccessClosesAfterAction: Bool {
        didSet { defaults.set(quickAccessClosesAfterAction, forKey: Key.quickAccessClosesAfterAction) }
    }

    /// Whether captures deleted from a Quick Access card or Capture History are erased at once rather than moved to
    /// the Trash (Settings › General › Deleting). Off by default: the Trash keeps them, as Finder does.
    public var deletesCapturesImmediately: Bool {
        didSet { defaults.set(deletesCapturesImmediately, forKey: Key.deletesCapturesImmediately) }
    }

    /// Seconds a Quick Access card moved to the Trash waits under Undo before it goes, and its capture with it; 0 sends
    /// it on at once, without Undo. 5 by default.
    public var quickAccessUndoTime: Int {
        didSet { defaults.set(quickAccessUndoTime, forKey: Key.quickAccessUndoTime) }
    }

    /// The times Settings offers for undoing a card's Delete, in seconds; 0 is Off.
    public static let quickAccessUndoTimes = [0, 2, 5]

    /// Which buttons a Quick Access card shows, and in what order (Settings › Quick Access › Customize Buttons…): Copy and
    /// Save, and down its sides every button in its own order, AirDrop and Share… left out, until chosen.
    public var quickAccessButtons: ItemLayout {
        didSet {
            defaults.set(quickAccessButtons.order, forKey: Key.quickAccessButtonsOrder)
            defaults.set(quickAccessButtons.hidden.sorted(), forKey: Key.quickAccessButtonsHidden)
            defaults.set(quickAccessButtons.shown.sorted(), forKey: Key.quickAccessButtonsShown)
        }
    }

    private static func cardButtons(in defaults: UserDefaults) -> ItemLayout {
        ItemLayout(
            order: defaults.stringArray(forKey: Key.quickAccessButtonsOrder) ?? [],
            hidden: Set(defaults.stringArray(forKey: Key.quickAccessButtonsHidden) ?? []),
            shown: Set(defaults.stringArray(forKey: Key.quickAccessButtonsShown) ?? [])
        )
    }

    /// Where each button of a Quick Access card was put, spot by spot (Settings › Quick Access › Customize Buttons…); nil
    /// while none was, and the card lays `quickAccessButtons` out itself.
    public var quickAccessSpots: CardSpots? {
        didSet {
            if let quickAccessSpots {
                defaults.set(quickAccessSpots.rawValues, forKey: Key.quickAccessSpots.rawValue)
            } else {
                defaults.removeObject(forKey: Key.quickAccessSpots)
            }
        }
    }

    /// The Quick Access settings together, as the cards read them.
    public var quickAccessPreferences: QuickAccessPreferences {
        QuickAccessPreferences(
            corner: quickAccessCorner, offset: quickAccessOffset, size: quickAccessSize, onPointerDisplay: quickAccessOnPointerDisplay,
            autoHidesAtEdge: quickAccessAutoHidesAtEdge,
            closeAfter: quickAccessCloseAfter, closeAction: quickAccessCloseAction,
            closesAfterAction: quickAccessClosesAfterAction, deletesImmediately: deletesCapturesImmediately,
            undoTime: quickAccessUndoTime, buttons: quickAccessButtons, spots: quickAccessSpots
        )
    }

    @ObservationIgnored private let defaults: UserDefaults

    private static var registeredDefaults: [Key: Any] {
        [
            .showMenuBarIcon: true,
            .launcherTileOrder: [String](),
            .launcherHiddenTiles: [String](),
            .menuBarStyle: Default.menuBarStyle.rawValue,
            .menuBarSectionOrder: [String](),
            .menuBarHiddenSections: [String](),
            .playSounds: true,
            .settingsWindowUsesGlass: false,
            .sendsUsageData: true,
            .checksForUpdates: true,
            .automationEnabled: true,
            .mcpEnabled: false,
            .copyAfterCapture: true,
            .uploadAfterCapture: false,
            .copyLinkAfterUpload: true,
            .saveAfterCapture: false,
            .screenshotFormat: Default.screenshotFormat.rawValue,
            .screenshotQuality: ScreenshotOutput.standardQuality,
            .savesRetinaAtOneX: false,
            .convertsToSRGB: false,
            .addsBorder: false,
            .addsWatermark: false,
            .watermarkText: "",
            .watermarkTone: Default.watermarkTone.rawValue,
            .watermarkOpacity: Default.watermarkOpacity,
            .watermarkSize: Default.watermarkSize,
            .fileNamePattern: Default.fileNamePattern,
            .nextFileNumber: Default.nextFileNumber,
            .asksForFileName: false,
            .clipboardFormat: Default.clipboardFormat.rawValue,
            .showQuickAccess: true,
            .historyRetention: Default.historyRetention.rawValue,
            .showTextResult: false,
            .captureTextOpensInWindow: false,
            .animatesTextSelection: true,
            .textResultPosition: Default.textResultPosition.rawValue,
            .textResultCloseAfter: Self.defaultTextResultCloseAfter,
            .textRecognitionKeepsLineBreaks: true,
            .textRecognitionWrapsText: true,
            .readsAppText: false,
            .translationTarget: Default.translationTarget,
            .liveTranslationPlacement: Default.liveTranslationPlacement.rawValue,
            .liveTranslationAppearsInRecordings: true,
            .usesSecondReadingInCaptureText: true,
            .scrollingAutoSpeed: Default.scrollingAutoSpeed,
            .formulaDelimiter: Default.formulaDelimiter.rawValue,
            .modelPackMirrorURL: "",
            .hidesDesktopIconsWhileCapturing: false,
            // Frozen by default: a hover card or menu that closes as the pointer leaves it can still be
            // captured, since the screen is taken the moment the shortcut is pressed.
            .freezeScreen: true,
            .screenshotShowsCursor: false,
            .captureLoupeStyle: Default.captureLoupeStyle.rawValue,
            .captureLoupeSize: Default.captureLoupeSize.rawValue,
            .captureGuideLines: Default.captureGuideLines.rawValue,
            .shortcutHints: Default.shortcutHints.rawValue,
            .areaShape: Default.areaShape,
            .snapSelectionToText: false,
            .snapSelectionToElements: false,
            .showsCodesInSelection: true,
            .allInOneRemembersArea: false,
            .allInOneToolbarOrder: [String](),
            .allInOneToolbarHidden: [String](),
            .allInOneToolbarShown: [String](),
            .allInOneModesOrder: [String](),
            .allInOneModesHidden: [String](),
            .remembersCaptureMethod: false,
            .screenshotsHideMenuBar: false,
            .screenshotsHideDock: false,
            .recordingsHideMenuBar: false,
            .recordingsHideDock: false,
            .windowShadow: true,
            .allInOneCapturesClickedWindow: false,
            .allInOneMarksUpChosenArea: false,
            .selfTimerDelay: Default.selfTimerDelay,
            .pinCornerRadius: 12.0,
            .pinShadow: true,
            .pinBorder: true,
            .pinsAppearInCaptures: true,
            .guidesAppearInCaptures: false,
            .colorFormat: Default.colorFormat.rawValue,
            .measureUnit: Default.measureUnit.rawValue,
            .measureTolerance: Default.measureTolerance.rawValue,
            .measureSnapsToContent: true,
            .recordingFrameRate: Default.recordingFrameRate,
            .recordingPrefersHEVC: false,
            .recordingResolution: Default.recordingResolution.rawValue,
            .recordingTargetSizeMB: 0,
            .recordingStopsAtTargetSize: false,
            .recordingCountdown: Default.recordingCountdown,
            .recordingHighlight: Default.recordingHighlight.rawValue,
            .recordingShowsCursor: true,
            .recordingShowsClicks: false,
            .recordingClickStyle: Default.recordingClickStyle.rawValue,
            .recordingSystemAudio: false,
            .recordingMicrophone: false,
            .recordingMicrophoneID: Default.recordingMicrophoneID,
            .recordingIsolatesVoice: false,
            .recordingShowsControls: true,
            .recordingTimerOpensMenu: false,
            .recordingCamera: false,
            .recordingCameraID: Default.recordingCameraID,
            .recordingCameraShape: Default.recordingCameraStyle.shape.rawValue,
            .recordingCameraSize: Default.recordingCameraStyle.size.rawValue,
            .recordingCameraMirrored: Default.recordingCameraStyle.mirrored,
            .recordingShowsKeystrokes: false,
            .recordingKeystrokeMode: Default.recordingKeystrokeMode.rawValue,
            // Off: what is typed is kept only when asked for.
            .recordingKeepsKeysForStudio: false,
            .recordingOutput: Default.recordingOutput.rawValue,
            .recordingGIFFrameRate: Default.recordingGIFFrameRate,
            .recordingClickToZoom: false,
            .recordingClickZoomScale: Default.recordingClickZoomScale,
            .recordingFollowMouse: false,
            .recordingFollowZoomScale: Default.recordingFollowZoomScale,
            .recordingSharpZoom: true,
            .replaySound: Default.replaySound.rawValue,
            .replayEnabled: false,
            .replayDuration: Default.replayDuration.rawValue,
            .replayQuickSaveDuration: Default.replayQuickSaveDuration.rawValue,
            .replayResolution: Default.replayResolution.rawValue,
            .replayFrameRate: Self.defaultReplayFrameRate,
            .replayPrefersHEVC: true,
            .replayMicrophoneMuted: false,
            .replayHUDPosition: Default.replayHUDPosition.rawValue,
            .replayShowsSaveToast: true,
            .replayPlaysSaveSound: true,
            .replayPauseInLowPowerMode: false,
            .quickAccessCorner: Default.quickAccessCorner.rawValue,
            .quickAccessSize: Default.quickAccessSize.rawValue,
            .quickAccessOffsetX: 0.0,
            .quickAccessOffsetY: 0.0,
            .quickAccessOnPointerDisplay: false,
            .quickAccessAutoHidesAtEdge: false,
            .quickAccessCloseAfter: Default.quickAccessCloseAfter,
            .quickAccessCloseAction: Default.quickAccessCloseAction.rawValue,
            .quickAccessClosesAfterAction: true,
            .deletesCapturesImmediately: false,
            .quickAccessUndoTime: Default.quickAccessUndoTime,
            .quickAccessButtonsOrder: [String](),
            .quickAccessButtonsHidden: [String](),
            .quickAccessButtonsShown: [String](),
        ]
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: Dictionary(uniqueKeysWithValues: Self.registeredDefaults.map { ($0.key.rawValue, $0.value) }))
        showMenuBarIcon = defaults.bool(forKey: Key.showMenuBarIcon)
        launcherTiles = LauncherTileLayout(
            order: defaults.stringArray(forKey: Key.launcherTileOrder) ?? [],
            hidden: Set(defaults.stringArray(forKey: Key.launcherHiddenTiles) ?? [])
        )
        menuBarStyle = defaults.string(forKey: Key.menuBarStyle).flatMap(MenuBarStyle.init(rawValue:)) ?? Default.menuBarStyle
        menuBarSections = ItemLayout(
            order: defaults.stringArray(forKey: Key.menuBarSectionOrder) ?? [],
            hidden: Set(defaults.stringArray(forKey: Key.menuBarHiddenSections) ?? [])
        )
        playSounds = defaults.bool(forKey: Key.playSounds)
        settingsWindowUsesGlass = defaults.bool(forKey: Key.settingsWindowUsesGlass)
        sendsUsageData = defaults.bool(forKey: Key.sendsUsageData)
        checksForUpdates = defaults.bool(forKey: Key.checksForUpdates)
        automationEnabled = defaults.bool(forKey: Key.automationEnabled)
        mcpEnabled = defaults.bool(forKey: Key.mcpEnabled)
        approvedAutomationCallers = defaults.stringArray(forKey: Key.approvedAutomationCallers) ?? []
        exportDirectory = defaults.string(forKey: Key.exportDirectory).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.desktopDirectory
        freezeScreen = defaults.bool(forKey: Key.freezeScreen)
        screenshotShowsCursor = defaults.bool(forKey: Key.screenshotShowsCursor)
        (captureLoupeStyle, captureLoupeSize, captureLoupeLook, captureGuideLines) = Self.magnifierSettings(in: defaults)
        shortcutHints = defaults.string(forKey: Key.shortcutHints).flatMap(ShortcutHints.init(rawValue:)) ?? Default.shortcutHints
        // Only a shape the picker lists is kept; anything else, a square included, is a square.
        let shape = defaults.string(forKey: Key.areaShape) ?? Default.areaShape
        areaShape = AspectRatio.presets.dropFirst().contains { $0.label == shape } ? shape : Default.areaShape
        snapSelectionToText = defaults.bool(forKey: Key.snapSelectionToText)
        snapSelectionToElements = defaults.bool(forKey: Key.snapSelectionToElements)
        showsCodesInSelection = defaults.bool(forKey: Key.showsCodesInSelection)
        let delay = defaults.integer(forKey: Key.selfTimerDelay)
        selfTimerDelay = Self.selfTimerDelays.contains(delay) ? delay : Default.selfTimerDelay
        pinCornerRadius = min(max(defaults.double(forKey: Key.pinCornerRadius), Self.pinCornerRadii.lowerBound), Self.pinCornerRadii.upperBound)
        pinShadow = defaults.bool(forKey: Key.pinShadow)
        pinBorder = defaults.bool(forKey: Key.pinBorder)
        pinsAppearInCaptures = defaults.bool(forKey: Key.pinsAppearInCaptures)
        guidesAppearInCaptures = defaults.bool(forKey: Key.guidesAppearInCaptures)
        pinsComeBackChoice = defaults.object(forKey: Key.pinsComeBack) as? Bool
        colorFormat = defaults.string(forKey: Key.colorFormat).flatMap(ColorFormat.init(rawValue:)) ?? Default.colorFormat
        measureUnit = defaults.string(forKey: Key.measureUnit).flatMap(MeasureUnit.init(rawValue:)) ?? Default.measureUnit
        measureTolerance = defaults.string(forKey: Key.measureTolerance).flatMap(MeasureTolerance.init(rawValue:)) ?? Default.measureTolerance
        measureSnapsToContent = defaults.bool(forKey: Key.measureSnapsToContent)
        let frameRate = defaults.integer(forKey: Key.recordingFrameRate)
        recordingFrameRate = Self.recordingFrameRates.contains(frameRate) ? frameRate : Default.recordingFrameRate
        recordingPrefersHEVC = defaults.bool(forKey: Key.recordingPrefersHEVC)
        recordingResolution = defaults.string(forKey: Key.recordingResolution).flatMap(RecordingResolution.init(rawValue:)) ?? Default.recordingResolution
        recordingTargetSizeMB = RecordingSizeTarget.clampedMB(defaults.integer(forKey: Key.recordingTargetSizeMB))
        recordingStopsAtTargetSize = defaults.bool(forKey: Key.recordingStopsAtTargetSize)
        let countdown = defaults.integer(forKey: Key.recordingCountdown)
        recordingCountdown = Self.recordingCountdowns.contains(countdown) ? countdown : Default.recordingCountdown
        recordingHighlight = defaults.string(forKey: Key.recordingHighlight).flatMap(RecordingHighlight.init(rawValue:)) ?? Default.recordingHighlight
        recordingShowsCursor = defaults.bool(forKey: Key.recordingShowsCursor)
        recordingShowsClicks = defaults.bool(forKey: Key.recordingShowsClicks)
        recordingClickStyle = defaults.string(forKey: Key.recordingClickStyle).flatMap(ClickStyle.init(rawValue:)) ?? Default.recordingClickStyle
        recordingSystemAudio = defaults.bool(forKey: Key.recordingSystemAudio)
        recordingMicrophone = defaults.bool(forKey: Key.recordingMicrophone)
        recordingMicrophoneID = defaults.string(forKey: Key.recordingMicrophoneID) ?? Default.recordingMicrophoneID
        recordingIsolatesVoice = defaults.bool(forKey: Key.recordingIsolatesVoice)
        recordingShowsControls = defaults.bool(forKey: Key.recordingShowsControls)
        recordingTimerOpensMenu = defaults.bool(forKey: Key.recordingTimerOpensMenu)
        recordingCaptions = defaults.data(forKey: Key.recordingCaptions)
            .flatMap { try? JSONDecoder().decode(RecordingCaptionSettings.self, from: $0) } ?? RecordingCaptionSettings()
        recordingCamera = defaults.bool(forKey: Key.recordingCamera)
        recordingCameraID = defaults.string(forKey: Key.recordingCameraID) ?? Default.recordingCameraID
        recordingCameraStyle = CameraStyle(
            shape: defaults.string(forKey: Key.recordingCameraShape).flatMap(CameraStyle.Shape.init(rawValue:)) ?? Default.recordingCameraStyle.shape,
            size: defaults.string(forKey: Key.recordingCameraSize).flatMap(CameraStyle.Size.init(rawValue:)) ?? Default.recordingCameraStyle.size,
            mirrored: defaults.bool(forKey: Key.recordingCameraMirrored)
        )
        recordingShowsKeystrokes = defaults.bool(forKey: Key.recordingShowsKeystrokes)
        recordingKeystrokeMode = defaults.string(forKey: Key.recordingKeystrokeMode).flatMap(KeystrokeMode.init(rawValue:)) ?? Default.recordingKeystrokeMode
        recordingKeepsKeysForStudio = defaults.bool(forKey: Key.recordingKeepsKeysForStudio)
        // Studio, kept before it was left out, opens as Video.
        recordingOutput = defaults.string(forKey: Key.recordingOutput).flatMap(RecordingOutput.init(rawValue:)).flatMap { $0 == .studio || $0 == .audio ? nil : $0 } ?? Default.recordingOutput
        let gifFrameRate = defaults.integer(forKey: Key.recordingGIFFrameRate)
        recordingGIFFrameRate = Self.recordingGIFFrameRates.contains(gifFrameRate) ? gifFrameRate : Default.recordingGIFFrameRate
        recordingClickToZoom = defaults.bool(forKey: Key.recordingClickToZoom)
        recordingClickZoomScale = Self.clampedRecordingZoom(defaults.double(forKey: Key.recordingClickZoomScale))
        recordingFollowMouse = defaults.bool(forKey: Key.recordingFollowMouse)
        recordingFollowZoomScale = Self.clampedRecordingZoom(defaults.double(forKey: Key.recordingFollowZoomScale))
        recordingSharpZoom = defaults.bool(forKey: Key.recordingSharpZoom)
        replaySound = defaults.string(forKey: Key.replaySound).flatMap(ReplaySound.init(rawValue:)) ?? Default.replaySound
        replayEnabled = defaults.bool(forKey: Key.replayEnabled)
        replayDuration = ReplayDuration(rawValue: defaults.integer(forKey: Key.replayDuration)) ?? Default.replayDuration
        replayQuickSaveDuration = ReplayDuration(rawValue: defaults.integer(forKey: Key.replayQuickSaveDuration)) ?? Default.replayQuickSaveDuration
        replayResolution = defaults.string(forKey: Key.replayResolution).flatMap(RecordingResolution.init(rawValue:)) ?? Default.replayResolution
        let savedReplayFPS = defaults.integer(forKey: Key.replayFrameRate)
        replayFrameRate = Self.replayFrameRates.contains(savedReplayFPS) ? savedReplayFPS : Self.defaultReplayFrameRate
        replayPrefersHEVC = defaults.bool(forKey: Key.replayPrefersHEVC)
        replayMicrophoneMuted = defaults.bool(forKey: Key.replayMicrophoneMuted)
        replayHUDPosition = defaults.string(forKey: Key.replayHUDPosition).flatMap(ReplayHUDPosition.init(rawValue:)) ?? Default.replayHUDPosition
        replayShowsSaveToast = defaults.bool(forKey: Key.replayShowsSaveToast)
        replayPlaysSaveSound = defaults.bool(forKey: Key.replayPlaysSaveSound)
        let replayMode = defaults.string(forKey: Key.replayTargetMode)
        let hasDisplayChoice = defaults.object(forKey: Key.replayDisplayIDs) != nil || defaults.data(forKey: Key.replayDisplays) != nil
        replayTargetMode = replayMode.flatMap(ReplayTargetMode.init(rawValue:))
            ?? (replayMode != nil || hasDisplayChoice ? .selectedDisplays : Default.replayTargetMode)
        replayDisplays = ReplayDisplaySelection(stored: defaults.data(forKey: Key.replayDisplays))
        replayPauseInLowPowerMode = defaults.bool(forKey: Key.replayPauseInLowPowerMode)
        hidesDesktopIcons = defaults.bool(forKey: Key.hidesDesktopIcons)
        let remembersArea = defaults.bool(forKey: Key.allInOneRemembersArea)
        allInOneRemembersArea = remembersArea
        allInOneToolbar = ItemLayout(
            order: defaults.stringArray(forKey: Key.allInOneToolbarOrder) ?? [],
            hidden: Set(defaults.stringArray(forKey: Key.allInOneToolbarHidden) ?? []),
            shown: Set(defaults.stringArray(forKey: Key.allInOneToolbarShown) ?? [])
        )
        allInOneModes = ItemLayout(
            order: defaults.stringArray(forKey: Key.allInOneModesOrder) ?? [],
            hidden: Set(defaults.stringArray(forKey: Key.allInOneModesHidden) ?? [])
        )
        remembersCaptureMethod = defaults.bool(forKey: Key.remembersCaptureMethod)
        screenshotsHideMenuBar = defaults.bool(forKey: Key.screenshotsHideMenuBar)
        screenshotsHideDock = defaults.bool(forKey: Key.screenshotsHideDock)
        recordingsHideMenuBar = defaults.bool(forKey: Key.recordingsHideMenuBar)
        recordingsHideDock = defaults.bool(forKey: Key.recordingsHideDock)
        lastCaptureMethod = defaults.string(forKey: Key.lastCaptureMethod).flatMap(CaptureMethod.init(rawValue:)) ?? .area
        windowShadow = defaults.bool(forKey: Key.windowShadow)
        windowBackground = defaults.string(forKey: Key.windowBackground).flatMap(WindowBackground.init(rawValue:)) ?? .asScreenshots
        allInOneCapturesClickedWindow = defaults.bool(forKey: Key.allInOneCapturesClickedWindow)
        allInOneMarksUpChosenArea = defaults.bool(forKey: Key.allInOneMarksUpChosenArea)
        // Only while it is remembered: an area kept before (when remembering was on by default, too) would otherwise come
        // back with L long after it was taken.
        allInOneArea = remembersArea
            ? defaults.data(forKey: Key.allInOneArea).flatMap { try? JSONDecoder().decode(RememberedArea.self, from: $0) }
            : nil
        if !remembersArea { defaults.removeObject(forKey: Key.allInOneArea) }
        quickAccessCorner = defaults.string(forKey: Key.quickAccessCorner).flatMap(QuickAccessCorner.init(rawValue:)) ?? Default.quickAccessCorner
        quickAccessSize = defaults.string(forKey: Key.quickAccessSize).flatMap(QuickAccessSize.init(rawValue:)) ?? Default.quickAccessSize
        let offsetX = defaults.double(forKey: Key.quickAccessOffsetX), offsetY = defaults.double(forKey: Key.quickAccessOffsetY)
        quickAccessOffset = CGSize(width: offsetX.isFinite ? max(offsetX, 0) : 0, height: offsetY.isFinite ? max(offsetY, 0) : 0)
        quickAccessOnPointerDisplay = defaults.bool(forKey: Key.quickAccessOnPointerDisplay)
        quickAccessAutoHidesAtEdge = defaults.bool(forKey: Key.quickAccessAutoHidesAtEdge)
        let closeAfter = defaults.integer(forKey: Key.quickAccessCloseAfter)
        quickAccessCloseAfter = Self.quickAccessCloseDelays.contains(closeAfter) ? closeAfter : Default.quickAccessCloseAfter
        quickAccessCloseAction = defaults.string(forKey: Key.quickAccessCloseAction).flatMap(QuickAccessCloseAction.init(rawValue:)) ?? Default.quickAccessCloseAction
        quickAccessClosesAfterAction = defaults.bool(forKey: Key.quickAccessClosesAfterAction)
        deletesCapturesImmediately = defaults.bool(forKey: Key.deletesCapturesImmediately)
        let undoTime = defaults.object(forKey: Key.quickAccessUndoTime) as? Int
        quickAccessUndoTime = undoTime.flatMap { Self.quickAccessUndoTimes.contains($0) ? $0 : nil } ?? Default.quickAccessUndoTime
        quickAccessButtons = Self.cardButtons(in: defaults)
        quickAccessSpots = (defaults.dictionary(forKey: Key.quickAccessSpots.rawValue) as? [String: String]).map(CardSpots.init(rawValues:))
        copyAfterCapture = defaults.bool(forKey: Key.copyAfterCapture)
        uploadAfterCapture = defaults.bool(forKey: Key.uploadAfterCapture)
        copyLinkAfterUpload = defaults.bool(forKey: Key.copyLinkAfterUpload)
        saveAfterCapture = defaults.bool(forKey: Key.saveAfterCapture)
        screenshotFormat = defaults.string(forKey: Key.screenshotFormat).flatMap(ImageExporter.Format.init(rawValue:)) ?? Default.screenshotFormat
        let quality = defaults.double(forKey: Key.screenshotQuality)
        screenshotQuality = min(max(quality, ScreenshotOutput.qualities.lowerBound), ScreenshotOutput.qualities.upperBound)
        savesRetinaAtOneX = defaults.bool(forKey: Key.savesRetinaAtOneX)
        convertsToSRGB = defaults.bool(forKey: Key.convertsToSRGB)
        addsBorder = defaults.bool(forKey: Key.addsBorder)
        addsWatermark = defaults.bool(forKey: Key.addsWatermark)
        watermarkText = defaults.string(forKey: Key.watermarkText) ?? ""
        watermarkTone = defaults.string(forKey: Key.watermarkTone).flatMap(Watermark.Tone.init(rawValue:)) ?? Default.watermarkTone
        let wmOpacity = defaults.double(forKey: Key.watermarkOpacity)
        watermarkOpacity = min(max(wmOpacity, Watermark.opacityRange.lowerBound), Watermark.opacityRange.upperBound)
        let wmSize = defaults.double(forKey: Key.watermarkSize)
        watermarkSize = min(max(wmSize, Watermark.sizeRange.lowerBound), Watermark.sizeRange.upperBound)
        fileNamePattern = defaults.string(forKey: Key.fileNamePattern) ?? Default.fileNamePattern
        nextFileNumber = max(defaults.integer(forKey: Key.nextFileNumber), Default.nextFileNumber)
        asksForFileName = defaults.bool(forKey: Key.asksForFileName)
        clipboardFormat = defaults.string(forKey: Key.clipboardFormat).flatMap(ClipboardFormat.init(rawValue:)) ?? Default.clipboardFormat
        showQuickAccess = defaults.bool(forKey: Key.showQuickAccess)
        copyAfterRecording = Self.recordingChoice(Key.copyAfterRecording, startingAs: Key.copyAfterCapture, in: defaults)
        showRecordingQuickAccess = Self.recordingChoice(Key.showRecordingQuickAccess, startingAs: Key.showQuickAccess, in: defaults)
        saveAfterRecording = Self.recordingChoice(Key.saveAfterRecording, startingAs: Key.saveAfterCapture, in: defaults)
        uploadAfterRecording = Self.recordingChoice(Key.uploadAfterRecording, startingAs: Key.uploadAfterCapture, in: defaults)
        historyRetention = defaults.string(forKey: Key.historyRetention).flatMap(HistoryRetention.init(rawValue:)) ?? Default.historyRetention
        captureTextOpensInWindow = defaults.bool(forKey: Key.captureTextOpensInWindow)
        animatesTextSelection = defaults.bool(forKey: Key.animatesTextSelection)
        showTextResult = defaults.bool(forKey: Key.showTextResult)
        textResultPosition = defaults.string(forKey: Key.textResultPosition).flatMap(TextResultPosition.init(rawValue:)) ?? Default.textResultPosition
        // Invalid types must not become 0 (Never), as integer(forKey:) would make an unreadable string.
        let storedTextResultCloseAfter = defaults.object(forKey: Key.textResultCloseAfter) as? NSNumber
        let textResultDelay = storedTextResultCloseAfter.flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0 as? Int } ?? Self.defaultTextResultCloseAfter
        textResultCloseAfter = Self.textResultCloseDelays.contains(textResultDelay) ? textResultDelay : Self.defaultTextResultCloseAfter
        textRecognitionKeepsLineBreaks = defaults.bool(forKey: Key.textRecognitionKeepsLineBreaks)
        textRecognitionWrapsText = defaults.bool(forKey: Key.textRecognitionWrapsText)
        readsAppText = defaults.bool(forKey: Key.readsAppText)
        translationTarget = defaults.string(forKey: Key.translationTarget) ?? Default.translationTarget
        translationModel = defaults.data(forKey: Key.translationModel).flatMap { try? JSONDecoder().decode(CloudModel.Choice.self, from: $0) }
        liveTranslationPlacement = defaults.string(forKey: Key.liveTranslationPlacement).flatMap(LiveTranslationPlacement.init(rawValue:)) ?? Default.liveTranslationPlacement
        liveTranslationAppearsInRecordings = defaults.bool(forKey: Key.liveTranslationAppearsInRecordings)
        ocrLanguages = defaults.stringArray(forKey: Key.ocrLanguages) ?? []
        disabledModelPacks = defaults.stringArray(forKey: Key.disabledModelPacks) ?? []
        usesSecondReadingInCaptureText = defaults.bool(forKey: Key.usesSecondReadingInCaptureText)
        let scrollSpeed = defaults.double(forKey: Key.scrollingAutoSpeed)
        scrollingAutoSpeed = min(max(scrollSpeed, 0.25), 3.0)
        formulaDelimiter = defaults.string(forKey: Key.formulaDelimiter).flatMap(FormulaDelimiter.init(rawValue:)) ?? Default.formulaDelimiter
        modelPackMirrorURL = defaults.string(forKey: Key.modelPackMirrorURL) ?? ""
        hidesDesktopIconsWhileCapturing = defaults.bool(forKey: Key.hidesDesktopIconsWhileCapturing)
    }

    /// Settings › General › Reset preserves the file counter, desktop icon visibility, approved automation
    /// callers, usage reporting choice and history retention policy. Turning off Remember Area clears the
    /// last All-In-One area. Shortcuts, destinations, language and saved cloud models live elsewhere and
    /// stay available. The choice of translation model resets.
    public func resetToDefaults() {
        let kept: Set<Key> = [.nextFileNumber, .allInOneArea, .hidesDesktopIcons, .approvedAutomationCallers, .sendsUsageData, .historyRetention]
        for key in Key.allCases where !kept.contains(key) {
            defaults.removeObject(forKey: key)
        }
        // Read back as a launch reads them; each value is set here so whatever observes it hears the change.
        let fresh = SettingsStore(defaults: defaults)
        showMenuBarIcon = fresh.showMenuBarIcon
        launcherTiles = fresh.launcherTiles
        menuBarStyle = fresh.menuBarStyle
        menuBarSections = fresh.menuBarSections
        playSounds = fresh.playSounds
        settingsWindowUsesGlass = fresh.settingsWindowUsesGlass
        sendsUsageData = fresh.sendsUsageData
        checksForUpdates = fresh.checksForUpdates
        automationEnabled = fresh.automationEnabled
        mcpEnabled = fresh.mcpEnabled
        copyAfterCapture = fresh.copyAfterCapture
        uploadAfterCapture = fresh.uploadAfterCapture
        copyLinkAfterUpload = fresh.copyLinkAfterUpload
        saveAfterCapture = fresh.saveAfterCapture
        showQuickAccess = fresh.showQuickAccess
        copyAfterRecording = fresh.copyAfterRecording
        showRecordingQuickAccess = fresh.showRecordingQuickAccess
        saveAfterRecording = fresh.saveAfterRecording
        uploadAfterRecording = fresh.uploadAfterRecording
        historyRetention = fresh.historyRetention
        exportDirectory = fresh.exportDirectory
        screenshotFormat = fresh.screenshotFormat
        screenshotQuality = fresh.screenshotQuality
        savesRetinaAtOneX = fresh.savesRetinaAtOneX
        convertsToSRGB = fresh.convertsToSRGB
        addsBorder = fresh.addsBorder
        addsWatermark = fresh.addsWatermark
        watermarkText = fresh.watermarkText
        watermarkTone = fresh.watermarkTone
        watermarkOpacity = fresh.watermarkOpacity
        watermarkSize = fresh.watermarkSize
        fileNamePattern = fresh.fileNamePattern
        asksForFileName = fresh.asksForFileName
        clipboardFormat = fresh.clipboardFormat
        captureTextOpensInWindow = fresh.captureTextOpensInWindow
        animatesTextSelection = fresh.animatesTextSelection
        showTextResult = fresh.showTextResult
        textResultPosition = fresh.textResultPosition
        textResultCloseAfter = fresh.textResultCloseAfter
        textRecognitionKeepsLineBreaks = fresh.textRecognitionKeepsLineBreaks
        textRecognitionWrapsText = fresh.textRecognitionWrapsText
        readsAppText = fresh.readsAppText
        translationTarget = fresh.translationTarget
        translationModel = fresh.translationModel
        liveTranslationPlacement = fresh.liveTranslationPlacement
        liveTranslationAppearsInRecordings = fresh.liveTranslationAppearsInRecordings
        ocrLanguages = fresh.ocrLanguages
        disabledModelPacks = fresh.disabledModelPacks
        usesSecondReadingInCaptureText = fresh.usesSecondReadingInCaptureText
        scrollingAutoSpeed = fresh.scrollingAutoSpeed
        formulaDelimiter = fresh.formulaDelimiter
        modelPackMirrorURL = fresh.modelPackMirrorURL
        hidesDesktopIconsWhileCapturing = fresh.hidesDesktopIconsWhileCapturing
        resetSelectionSettings(from: fresh)
        pinCornerRadius = fresh.pinCornerRadius
        pinShadow = fresh.pinShadow
        pinBorder = fresh.pinBorder
        pinsAppearInCaptures = fresh.pinsAppearInCaptures
        guidesAppearInCaptures = fresh.guidesAppearInCaptures
        pinsComeBackChoice = fresh.pinsComeBackChoice
        colorFormat = fresh.colorFormat
        measureUnit = fresh.measureUnit
        measureTolerance = fresh.measureTolerance
        measureSnapsToContent = fresh.measureSnapsToContent
        recordingFrameRate = fresh.recordingFrameRate
        recordingPrefersHEVC = fresh.recordingPrefersHEVC
        recordingResolution = fresh.recordingResolution
        recordingTargetSizeMB = fresh.recordingTargetSizeMB
        recordingStopsAtTargetSize = fresh.recordingStopsAtTargetSize
        recordingCountdown = fresh.recordingCountdown
        recordingHighlight = fresh.recordingHighlight
        recordingShowsCursor = fresh.recordingShowsCursor
        recordingShowsClicks = fresh.recordingShowsClicks
        recordingClickStyle = fresh.recordingClickStyle
        recordingSystemAudio = fresh.recordingSystemAudio
        recordingMicrophone = fresh.recordingMicrophone
        recordingMicrophoneID = fresh.recordingMicrophoneID
        recordingIsolatesVoice = fresh.recordingIsolatesVoice
        recordingShowsControls = fresh.recordingShowsControls
        recordingTimerOpensMenu = fresh.recordingTimerOpensMenu
        recordingCaptions = fresh.recordingCaptions
        recordingShowsKeystrokes = fresh.recordingShowsKeystrokes
        recordingKeystrokeMode = fresh.recordingKeystrokeMode
        recordingKeepsKeysForStudio = fresh.recordingKeepsKeysForStudio
        recordingCamera = fresh.recordingCamera
        recordingCameraID = fresh.recordingCameraID
        recordingCameraStyle = fresh.recordingCameraStyle
        recordingOutput = fresh.recordingOutput
        recordingGIFFrameRate = fresh.recordingGIFFrameRate
        recordingClickToZoom = fresh.recordingClickToZoom
        recordingClickZoomScale = fresh.recordingClickZoomScale
        recordingFollowMouse = fresh.recordingFollowMouse
        recordingFollowZoomScale = fresh.recordingFollowZoomScale
        recordingSharpZoom = fresh.recordingSharpZoom
        replaySound = fresh.replaySound
        replayEnabled = fresh.replayEnabled
        replayDuration = fresh.replayDuration
        replayQuickSaveDuration = fresh.replayQuickSaveDuration
        replayResolution = fresh.replayResolution
        replayFrameRate = fresh.replayFrameRate
        replayPrefersHEVC = fresh.replayPrefersHEVC
        replayMicrophoneMuted = fresh.replayMicrophoneMuted
        replayHUDPosition = fresh.replayHUDPosition
        replayShowsSaveToast = fresh.replayShowsSaveToast
        replayPlaysSaveSound = fresh.replayPlaysSaveSound
        replayTargetMode = fresh.replayTargetMode
        replayDisplays = fresh.replayDisplays
        replayPauseInLowPowerMode = fresh.replayPauseInLowPowerMode
        windowShadow = fresh.windowShadow
        windowBackground = fresh.windowBackground
        allInOneCapturesClickedWindow = fresh.allInOneCapturesClickedWindow
        allInOneMarksUpChosenArea = fresh.allInOneMarksUpChosenArea
        allInOneRemembersArea = fresh.allInOneRemembersArea
        allInOneToolbar = fresh.allInOneToolbar
        allInOneModes = fresh.allInOneModes
        remembersCaptureMethod = fresh.remembersCaptureMethod
        screenshotsHideMenuBar = fresh.screenshotsHideMenuBar
        screenshotsHideDock = fresh.screenshotsHideDock
        recordingsHideMenuBar = fresh.recordingsHideMenuBar
        recordingsHideDock = fresh.recordingsHideDock
        lastCaptureMethod = fresh.lastCaptureMethod
        resetQuickAccessSettings(from: fresh)
    }

    private func resetQuickAccessSettings(from fresh: SettingsStore) {
        quickAccessCorner = fresh.quickAccessCorner
        quickAccessSize = fresh.quickAccessSize
        quickAccessOffset = fresh.quickAccessOffset
        quickAccessOnPointerDisplay = fresh.quickAccessOnPointerDisplay
        quickAccessAutoHidesAtEdge = fresh.quickAccessAutoHidesAtEdge
        quickAccessCloseAfter = fresh.quickAccessCloseAfter
        quickAccessCloseAction = fresh.quickAccessCloseAction
        quickAccessClosesAfterAction = fresh.quickAccessClosesAfterAction
        deletesCapturesImmediately = fresh.deletesCapturesImmediately
        quickAccessUndoTime = fresh.quickAccessUndoTime
        quickAccessButtons = fresh.quickAccessButtons
        quickAccessSpots = fresh.quickAccessSpots
    }

    private func resetSelectionSettings(from fresh: SettingsStore) {
        freezeScreen = fresh.freezeScreen
        screenshotShowsCursor = fresh.screenshotShowsCursor
        captureLoupeStyle = fresh.captureLoupeStyle
        captureLoupeSize = fresh.captureLoupeSize
        captureLoupeLook = fresh.captureLoupeLook
        captureGuideLines = fresh.captureGuideLines
        shortcutHints = fresh.shortcutHints
        areaShape = fresh.areaShape
        snapSelectionToText = fresh.snapSelectionToText
        snapSelectionToElements = fresh.snapSelectionToElements
        showsCodesInSelection = fresh.showsCodesInSelection
        selfTimerDelay = fresh.selfTimerDelay
    }

    private static func magnifierSettings(in defaults: UserDefaults) -> (CaptureLoupeStyle, CaptureLoupeSize, CaptureLoupeLook, CaptureGuideLines) {
        let style = defaults.string(forKey: Key.captureLoupeStyle).flatMap(CaptureLoupeStyle.init(rawValue:)) ?? Default.captureLoupeStyle
        let size = defaults.string(forKey: Key.captureLoupeSize).flatMap(CaptureLoupeSize.init(rawValue:)) ?? Default.captureLoupeSize
        let look = defaults.data(forKey: Key.captureLoupeLook)
            .flatMap { try? JSONDecoder().decode(CaptureLoupeLook.self, from: $0) } ?? CaptureLoupeLook()
        let guides = defaults.string(forKey: Key.captureGuideLines).flatMap(CaptureGuideLines.init(rawValue:)) ?? Default.captureGuideLines
        return (style, size, look, guides)
    }

    /// A recording's choice: its own once it has one, else the choice for screenshots as it stands now, kept from then
    /// on. It is not registered as a default, since a default would stand in for the screenshots' value.
    private static func recordingChoice(_ key: Key, startingAs screenshotKey: Key, in defaults: UserDefaults) -> Bool {
        if let own = defaults.object(forKey: key) as? Bool { return own }
        let value = defaults.bool(forKey: screenshotKey)
        defaults.set(value, forKey: key)
        return value
    }

    /// What a new install has, for the settings whose default is read in two places: registered, as what the defaults
    /// answer while nothing is stored, and stood in for a stored value the app doesn't offer (any longer). The rest are
    /// registered alone, where they are read.
    private enum Default {
        static let menuBarStyle = MenuBarStyle.cards
        static let screenshotFormat = ImageExporter.Format.png
        static let fileNamePattern = FilenameTemplate.standard.pattern
        static let nextFileNumber = 1
        static let clipboardFormat = ClipboardFormat.pictureOnly
        static let historyRetention = HistoryRetention.oneWeek
        static let textResultPosition = TextResultPosition.belowSelection
        /// Automatic.
        static let translationTarget = ""
        static let liveTranslationPlacement = LiveTranslationPlacement.replace
        static let captureLoupeStyle = CaptureLoupeStyle.magnified
        static let captureLoupeSize = CaptureLoupeSize.small
        static let captureGuideLines = CaptureGuideLines.off
        static let shortcutHints = ShortcutHints.always
        /// A square.
        static let areaShape = ""
        static let selfTimerDelay = 5
        static let colorFormat = ColorFormat.hex
        static let measureUnit = MeasureUnit.points
        static let measureTolerance = MeasureTolerance.medium
        static let recordingFrameRate = 60
        static let recordingResolution = RecordingResolution.native
        static let recordingCountdown = 3
        static let recordingHighlight = RecordingHighlight.outline
        static let recordingClickStyle = ClickStyle.system
        /// The system's default input.
        static let recordingMicrophoneID = ""
        /// The system's default camera.
        static let recordingCameraID = ""
        static let recordingCameraStyle = CameraStyle(shape: .circle, size: .medium, mirrored: true)
        static let recordingKeystrokeMode = KeystrokeMode.all
        static let recordingOutput = RecordingOutput.video
        static let recordingGIFFrameRate = 15
        static let recordingClickZoomScale = 2.5
        static let recordingFollowZoomScale = 2.0
        static let replaySound = ReplaySound.all
        static let replayDuration = ReplayDuration.seconds30
        static let replayQuickSaveDuration = ReplayDuration.seconds30
        static let replayResolution = RecordingResolution.p1080
        static let replayHUDPosition = ReplayHUDPosition.topRight
        static let replayTargetMode = ReplayTargetMode.activeDisplay
        static let quickAccessCorner = QuickAccessCorner.bottomLeft
        static let quickAccessSize = QuickAccessSize.medium
        static let quickAccessCloseAfter = 0
        static let quickAccessCloseAction = QuickAccessCloseAction.close
        static let quickAccessUndoTime = 5
        static let watermarkTone = Watermark.Tone.dark
        static let watermarkOpacity = 0.15
        static let watermarkSize = 0.035
        static let scrollingAutoSpeed = 1.0
        static let formulaDelimiter = FormulaDelimiter.raw
    }

    /// Every key the store keeps, each spelled as the setting it holds; `resetToDefaults` goes through them all.
    fileprivate enum Key: String, CaseIterable {
        case showMenuBarIcon
        case launcherTileOrder
        case launcherHiddenTiles
        case menuBarStyle
        case menuBarSectionOrder
        case menuBarHiddenSections
        case playSounds
        case settingsWindowUsesGlass
        case sendsUsageData
        case checksForUpdates
        case automationEnabled
        case mcpEnabled
        case approvedAutomationCallers
        case exportDirectory
        case freezeScreen
        case screenshotShowsCursor
        case captureLoupeStyle
        case captureLoupeSize
        case captureLoupeLook
        case captureGuideLines
        case shortcutHints
        case areaShape
        case snapSelectionToText
        case snapSelectionToElements
        case showsCodesInSelection
        case selfTimerDelay
        case pinCornerRadius
        case pinShadow
        case pinBorder
        case pinsAppearInCaptures
        case guidesAppearInCaptures
        case pinsComeBack
        case colorFormat
        case measureUnit
        case measureTolerance
        case measureSnapsToContent
        case recordingFrameRate
        case recordingPrefersHEVC
        case recordingResolution
        case recordingTargetSizeMB
        case recordingStopsAtTargetSize
        case recordingCountdown
        case recordingHighlight
        case recordingShowsCursor
        case recordingShowsClicks
        case recordingClickStyle
        case recordingSystemAudio
        case recordingMicrophone
        case recordingMicrophoneID
        case recordingIsolatesVoice
        case recordingShowsControls
        case recordingTimerOpensMenu
        case recordingCaptions
        case recordingCamera
        case recordingCameraID
        case recordingCameraShape
        case recordingCameraSize
        case recordingCameraMirrored
        case recordingShowsKeystrokes
        case recordingKeystrokeMode
        case recordingKeepsKeysForStudio
        case recordingOutput
        case recordingGIFFrameRate
        case recordingClickToZoom
        case recordingClickZoomScale
        case recordingFollowMouse
        case recordingFollowZoomScale
        case recordingSharpZoom
        case replaySound
        case replayEnabled
        case replayDuration
        case replayQuickSaveDuration
        case replayResolution
        case replayFrameRate
        case replayPrefersHEVC
        case replayMicrophoneMuted
        case replayHUDPosition
        case replayShowsSaveToast
        case replayPlaysSaveSound
        case replayTargetMode
        case replayDisplayIDs
        case replayDisplays
        case replayPauseInLowPowerMode
        case copyAfterCapture
        case hidesDesktopIcons
        case allInOneRemembersArea
        case allInOneToolbarOrder
        case allInOneToolbarHidden
        case allInOneToolbarShown
        case allInOneModesOrder
        case allInOneModesHidden
        case remembersCaptureMethod
        case screenshotsHideMenuBar
        case screenshotsHideDock
        case recordingsHideMenuBar
        case recordingsHideDock
        case lastCaptureMethod
        case windowShadow
        case windowBackground
        case allInOneCapturesClickedWindow
        case allInOneMarksUpChosenArea
        case allInOneArea
        case quickAccessCorner
        case quickAccessSize
        case quickAccessOffsetX
        case quickAccessOffsetY
        case quickAccessOnPointerDisplay
        case quickAccessAutoHidesAtEdge
        case quickAccessCloseAfter
        case quickAccessCloseAction
        case quickAccessClosesAfterAction
        case deletesCapturesImmediately
        case quickAccessUndoTime
        case quickAccessButtonsOrder
        case quickAccessButtonsHidden
        case quickAccessButtonsShown
        case quickAccessSpots
        case uploadAfterCapture
        case copyLinkAfterUpload
        case saveAfterCapture
        case screenshotFormat
        case screenshotQuality
        case savesRetinaAtOneX
        case convertsToSRGB
        case addsBorder
        case addsWatermark
        case watermarkText
        case watermarkTone
        case watermarkOpacity
        case watermarkSize
        case fileNamePattern
        case nextFileNumber
        case asksForFileName
        case clipboardFormat
        case showQuickAccess
        case copyAfterRecording
        case showRecordingQuickAccess
        case saveAfterRecording
        case uploadAfterRecording
        case historyRetention
        case captureTextOpensInWindow
        case animatesTextSelection
        case showTextResult
        case textResultPosition
        case textResultCloseAfter
        case textRecognitionKeepsLineBreaks
        case textRecognitionWrapsText
        case readsAppText
        case translationTarget
        case translationModel
        case liveTranslationPlacement
        case liveTranslationAppearsInRecordings
        case ocrLanguages
        case disabledModelPacks
        case usesSecondReadingInCaptureText
        case scrollingAutoSpeed
        case formulaDelimiter
        case modelPackMirrorURL
        case hidesDesktopIconsWhileCapturing
    }
}

/// The store's reads and writes, by its own keys: a setting is stored under the one spelling its `Key` gives it.
fileprivate extension UserDefaults {
    func set(_ value: Any?, forKey key: SettingsStore.Key) { set(value, forKey: key.rawValue) }
    func removeObject(forKey key: SettingsStore.Key) { removeObject(forKey: key.rawValue) }
    func object(forKey key: SettingsStore.Key) -> Any? { object(forKey: key.rawValue) }
    func bool(forKey key: SettingsStore.Key) -> Bool { bool(forKey: key.rawValue) }
    func integer(forKey key: SettingsStore.Key) -> Int { integer(forKey: key.rawValue) }
    func double(forKey key: SettingsStore.Key) -> Double { double(forKey: key.rawValue) }
    func string(forKey key: SettingsStore.Key) -> String? { string(forKey: key.rawValue) }
    func stringArray(forKey key: SettingsStore.Key) -> [String]? { stringArray(forKey: key.rawValue) }
    func data(forKey key: SettingsStore.Key) -> Data? { data(forKey: key.rawValue) }
}
