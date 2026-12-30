import AppKit
import Foundation
import OMSCore
import OMSDesign

/// Presents and manages Quick Access cards for screenshots and recordings.
public final class QuickAccessController {
    private struct StackQuickLookReturn {
        let token: UUID
        let originID: UUID
    }

    enum RecordingDecision { case save, keepOpen, discard }

    public struct Actions {
        public var canPreview: (QuickAccessItem) -> Bool = { _ in true }
        public var copy: (QuickAccessItem) async -> Bool
        /// Saves a copy to the export location and says how it went: where it went, cancelled, or why it failed, which
        /// the card then shows. Converting a large capture takes a while, so a card marks itself saved when this returns.
        /// `asks`: whether it may ask for the name first, as Settings say; false for a save nobody waits at (Save All, a
        /// card closing by itself).
        public var save: (QuickAccessItem, _ asks: Bool) async -> SaveOutcome
        /// Asks where to save a copy, and says how it went.
        public var saveAs: (QuickAccessItem) async -> SaveOutcome
        public var open: (QuickAccessItem) -> Void
        public var continueRecording: ((QuickAccessItem) -> Void)?
        /// Opens the capture in the annotation editor.
        public var annotate: (QuickAccessItem) -> Void
        public var reveal: (QuickAccessItem) -> Void
        /// Opens the capture in the OCR panel.
        public var recognizeText: (QuickAccessItem) -> Void
        /// Reads the text in a screenshot and copies it (`TextCopier`).
        public var copyText: (QuickAccessItem) async -> TextCopy = { _ in .noText }
        /// Opens the capture in the OCR panel with translation enabled.
        public var translate: ((QuickAccessItem) -> Void)?
        /// Keeps the capture on screen as a pin.
        public var pin: (QuickAccessItem) async -> Bool
        /// Prints the capture's picture through the print panel.
        public var print: (QuickAccessItem) async -> Bool = { _ in false }
        public var moveToTrash: (QuickAccessItem) throws -> Void
        /// Without a permanent removal handler, Delete always moves the capture to the Trash.
        public var deleteImmediately: ((QuickAccessItem) throws -> Void)?
        /// Carries the primary file approved by the user through the app to History's mutation lock.
        public var removeChecked: ((QuickAccessItem, _ immediately: Bool, RegularFileStamp) throws -> Void)?
        /// Neither the visible stack nor Recently Closed holds this capture any longer.
        public var closed: (QuickAccessItem) -> Void
        /// The file to hand to another app for a capture, when it is dragged out of its card or shared: the capture
        /// itself, or a copy in the format Settings choose; or why that copy could not be made, which the card then
        /// shows, and nothing goes.
        public var fileToHandOver: (QuickAccessItem) -> Result<URL, ExportFailure> = { .success($0.fileURL) }
        /// The QR codes and barcodes in a screenshot, looked for once its card shows, which its menu then offers to
        /// open or copy; none when Settings say not to look.
        public var codes: (QuickAccessItem) async -> [FoundCode] = { _ in [] }

        /// Where the cards stand, how large they are, and when they close by themselves (Settings); read each
        /// time a card appears.
        public var preferences: () -> QuickAccessPreferences = { QuickAccessPreferences() }
        /// With History off, closing the card can discard the last copy of an unsaved capture.
        public var keepsHistory: () -> Bool = { true }
        public var didSave: (URL) -> Void = { _ in }
        public var didSaveBatch: (_ valid: [URL], _ attempted: Int) -> Void = { _, _ in }
        public var undo: CaptureUndoController?
        public var hasRecordingDraft: (UUID) -> Bool = { _ in false }
        var recordingDecision: (Int) -> RecordingDecision = { count in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = count == 1
                ? String(localized: "Discard the only copy of this recording?", bundle: .module)
                : String(localized: "Discard the only copies of these recordings?", bundle: .module)
            alert.informativeText = String(localized: "Save the recording before closing its recovery card to keep it.", bundle: .module)
            alert.addButton(withTitle: String(localized: "Save", bundle: .module))
            alert.addButton(withTitle: String(localized: "Keep Open", bundle: .module)).keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: String(localized: "Discard", bundle: .module)).hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .save
            case .alertThirdButtonReturn: return .discard
            default: return .keepOpen
            }
        }
        var unsavedCaptureDecision: (Int) -> RecordingDecision = { count in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = count == 1 ? String(localized: "Discard the only copy?", bundle: .module)
                : String(localized: "\(count) captures", bundle: .module)
            alert.informativeText = String(localized: "History is off: a card that closes unsaved takes its capture with it.", bundle: .module)
            alert.addButton(withTitle: String(localized: "Save", bundle: .module))
            alert.addButton(withTitle: String(localized: "Keep Open", bundle: .module)).keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: String(localized: "Discard", bundle: .module)).hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .save
            case .alertThirdButtonReturn: return .discard
            default: return .keepOpen
            }
        }
        var confirmLoss: (String, String, String) -> Bool = { title, detail, action in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = detail
            alert.addButton(withTitle: String(localized: "Keep Open", bundle: .module))
            alert.addButton(withTitle: action).hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }

        /// The cards were resized by dragging a card's inner edge: the size to keep (Settings › Quick Access › Size).
        public var resizeCards: (QuickAccessSize) -> Void = { _ in }
        /// The cards were put down elsewhere with Option held: the corner they keep to and how far in from it they
        /// stand (Settings › Quick Access › Position).
        public var placeCards: (QuickAccessCorner, CGSize) -> Void = { _, _ in }

        /// Whether the annotation editor has the capture open: a card is not closed by itself under it.
        public var isBeingEdited: (QuickAccessItem) -> Bool = { _ in false }

        /// Turns, flips, or scales the capture's picture, and shows the new one on its card (`update`).
        public var changePicture: (QuickAccessItem, PictureChange) -> Void = { _, _ in }
        /// What can be done to the capture's picture now; read when a menu opens or a key arrives.
        public var pictureChangeOffer: (QuickAccessItem) -> PictureChangeOffer = { _ in .unsupported }
        /// Lays two or more screenshot cards out together in the Collage window.
        public var combineIntoCollage: (([QuickAccessItem]) -> Void)?
        /// Exports two or more screenshot cards together as a single PDF.
        public var exportAsPDF: (([QuickAccessItem]) -> Void)?

        /// Uploading, for a person who set up a destination. Left as it is, the card offers none of it.
        public var sharing = Sharing()

        /// What a card needs to offer Upload, Cancel Upload, Retry and Copy Link.
        public struct Sharing {
            /// What the menu offers; read each time a menu opens, so a destination added or removed shows at once.
            public var menu: () -> UploadMenu = { .hidden }
            /// Uploads to a destination, or to the default for nil.
            public var upload: (QuickAccessItem, UUID?) -> Void = { _, _ in }
            public var cancel: (QuickAccessItem) -> Void = { _ in }
            public var retry: (QuickAccessItem) -> Void = { _ in }
            public var copyLink: (QuickAccessItem) -> Void = { _ in }
            /// Whether the capture has a link from an upload to copy.
            public var hasLink: (QuickAccessItem) -> Bool = { _ in false }
            public var offersCurrentVersion: (QuickAccessItem) -> Bool = { _ in false }
            /// Whether the capture's upload can be removed from its storage, and the card offers to.
            public var canDeleteFromStorage: (QuickAccessItem) -> Bool = { _ in false }
            /// Asks, then removes the capture's upload from its storage.
            public var deleteFromStorage: (QuickAccessItem) -> Void = { _ in }
            /// What a capture's upload is now, for a card shown after the upload began.
            public var current: (QuickAccessItem) -> CardUpload? = { _ in nil }
            public var canRetry: (QuickAccessItem) -> Bool = { _ in true }

            public init() {}
        }

        public init(
            copy: @escaping (QuickAccessItem) async -> Bool,
            save: @escaping (QuickAccessItem, _ asks: Bool) async -> SaveOutcome,
            saveAs: @escaping (QuickAccessItem) async -> SaveOutcome,
            open: @escaping (QuickAccessItem) -> Void,
            annotate: @escaping (QuickAccessItem) -> Void,
            reveal: @escaping (QuickAccessItem) -> Void,
            recognizeText: @escaping (QuickAccessItem) -> Void,
            pin: @escaping (QuickAccessItem) async -> Bool,
            moveToTrash: @escaping (QuickAccessItem) throws -> Void,
            closed: @escaping (QuickAccessItem) -> Void
        ) {
            self.copy = copy
            self.save = save
            self.saveAs = saveAs
            self.open = open
            self.annotate = annotate
            self.reveal = reveal
            self.recognizeText = recognizeText
            self.pin = pin
            self.moveToTrash = moveToTrash
            self.closed = closed
        }
    }

    /// Cards shown at once; fewer when the screen is short.
    public var maximumCards = 5
    /// Optional direct Translate entry for screenshot cards (overrides `Actions.translate`).
    public var onTranslate: ((QuickAccessItem) -> Void)?

    private var resolvedTranslate: ((QuickAccessItem) -> Void)? {
        onTranslate ?? actions.translate
    }

    let actions: Actions
    let history: HistoryStore?
    lazy var showTrashFailure: (String) -> Void = {
        let notice = CopiedHUD()
        return { notice.show($0, near: NSEvent.mouseLocation) }
    }()
    lazy var showExportFailure: (String) -> Void = { [unowned self] in showTrashFailure($0) }
    private var panel: QuickAccessPanel?
    private var firstCaptureHint: FirstCaptureHintController?
    /// The size the cards take while an edge is dragged, ahead of Settings, which hear of it once the edge is let go.
    private(set) var liveSize: QuickAccessSize?
    private var resizeStart: (width: CGFloat, pointerX: CGFloat)?
    private var moveStart: (panel: CGPoint, pointer: CGPoint)?

    /// Only the practice capture gets this hint. It holds that card's countdown without changing preferences.
    public func showFirstCaptureHint(for id: UUID, isCopied: Bool, skippedAutomaticUpload: Bool = false) {
        dismissFirstCaptureHint()
        untuckFromEdge(animated: false)
        guard let item = item(id), let frame = screenFrame(ofCard: id), !isTrashing(id) else { return }
        let hint = FirstCaptureHintController(
            captureID: id, isCopied: isCopied, isSaved: item.validatedSavedURL != nil, skippedAutomaticUpload: skippedAutomaticUpload
        ) { [weak self] in
            self?.dismissFirstCaptureHint()
        }
        firstCaptureHint = hint
        hold(.onboarding, for: id, if: true)
        hint.show(near: frame)
    }

    public func dismissFirstCaptureHint() {
        guard let hint = firstCaptureHint else { return }
        firstCaptureHint = nil
        hint.dismiss()
        hold(.onboarding, for: hint.captureID, if: false)
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
    }

    private func updateFirstCaptureHint() {
        guard let hint = firstCaptureHint else { return }
        guard item(hint.captureID) != nil, !isTrashing(hint.captureID), let frame = screenFrame(ofCard: hint.captureID) else {
            return dismissFirstCaptureHint()
        }
        hint.place(near: frame)
    }

    #if DEBUG
    /// The cards' panel while it shows, for scripted captures of it.
    public var debugPanel: NSWindow? { panel }
    public var debugFirstCaptureHintWindow: NSWindow? { firstCaptureHint?.debugWindow }
    /// The hint's card on screen, without the room its panel leaves around it for the shadow.
    public var debugFirstCaptureHintCardFrame: CGRect? { firstCaptureHint?.debugCardFrame }

    /// Opens the list of folded captures as hovering the count above the column does, for scripted checks.
    public func debugOpenOverflowPicker() { stack?.debugOpenOverflowPicker() }
    public func debugCloseOverflowPicker() { stack?.closeOverflowPicker() }
    /// Brings back the folded capture at `index` (0 is the newest) as choosing it in the list does.
    public func debugChooseOverflow(at index: Int) -> Bool { stack?.debugChooseOverflow(at: index) ?? false }
    public var debugOverflowPickerTracking: [String] { stack?.debugOverflowPickerTracking ?? [] }

    /// Drags a card's inner edge `travel` points away from the screen's edge (toward it when negative), in two steps,
    /// as the pointer would, then lets go: for scripted checks.
    public func debugResize(by travel: CGFloat) {
        let outward: CGFloat = actions.preferences().corner.slidesFromLeft ? 1 : -1
        let start = NSEvent.mouseLocation
        resizeCards(.began(start))
        resizeCards(.changed(CGPoint(x: start.x + outward * travel / 2, y: start.y)))
        let end = CGPoint(x: start.x + outward * travel, y: start.y)
        resizeCards(.changed(end))
        resizeCards(.ended(end))
    }

    /// Drags the stack by `delta` with Option held, in two steps, then puts it down: for scripted checks.
    public func debugMove(by delta: CGSize) {
        let start = NSEvent.mouseLocation
        moveStack(.began(start))
        moveStack(.changed(CGPoint(x: start.x + delta.width / 2, y: start.y + delta.height / 2)))
        let end = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
        moveStack(.changed(end))
        moveStack(.ended(end))
    }

    /// Moves the newest card to the Trash as its Trash button does, for scripted checks.
    public func debugTrashLatest() {
        guard let latest = liveItems.last else { return }
        trash(latest)
    }

    /// Opens the system share sheet for the newest card, as its Share… does.
    public func debugShareLatest() {
        guard let latest = items.last else { return }
        stack?.debugShare(of: latest.id)
    }

    /// Opens the newest card's menu as More does and keeps it open for a moment, long enough for `whileOpen` to
    /// look at it (it gets the menu's titles, submenus indented) and for a snapshot; then closes it. A menu
    /// blocks until it closes, so the closing is scheduled before it opens and cannot be missed.
    public func debugShowMenuOnLatest(whileOpen: @escaping @MainActor ([String]) async -> Void) {
        guard let latest = items.last else { return }
        stack?.debugShowMenu(of: latest.id, whileOpen: whileOpen)
    }
    #endif
    private(set) var stack: CardStackView?
    /// A timed save and a manual request for the same revision share one export.
    private let saves = SingleFlight<UUID, SaveOutcome>()
    /// Why a copy of a card's capture could not be saved, by capture, while its card says so and is held from closing.
    private var failures: [UUID: ExportFailure] = [:]
    var items: [QuickAccessItem] = []
    private var displayOrder: [UUID] = []
    /// A restore may make room for one more visible card, never for the entire overflow.
    private var revealed = Set<UUID>()
    private var cardLimit: Int { min(items.count, max(1, maximumCards)) + revealed.count }
    private var fittingCardCount = Int.max
    var availableStackHeight: (CGRect) -> CGFloat = QuickAccessPlacement.tallestStack(visible:)
    var stackPointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var recentlyClosed: [(item: QuickAccessItem, evicted: Bool)] = []
    struct SavedCopies {
        var saved: QuickAccessItem.SavedFile?
        var owned: QuickAccessItem.SavedFile?
    }
    var savedCopiesByID: [UUID: SavedCopies] = [:]
    var savedCopiesPrunedAt: TimeInterval?
    static let savedCopiesPruneInterval: TimeInterval = 60
    static let hiddenThumbnail: CGImage = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }()
    var thumbnailUpdates: [UUID: Task<Void, Never>] = [:]
    /// The removal choice belongs to the request, even if Settings changes while Undo is available.
    struct PendingTrash {
        let id: UUID
        let immediately: Bool
        let revision: UUID
        let expectedPrimary: RegularFileStamp?
        let owned: QuickAccessItem.SavedFile?
        var sender: Task<Void, Never>
        var deadline: ContinuousClock.Instant
    }
    private(set) var trashing: [PendingTrash] = []
    // Close All may hide a card before Undo expires. Keep its file identity, never its thumbnail.
    private var detachedTrash: [UUID: QuickAccessItem] = [:]
    /// Waits out a card's time under Undo; tests have it wait less.
    var waitUnderUndo: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The display the stack sits on.
    private var displayID: CGDirectDisplayID?
    private var windowLease: ActiveResources.Lease?

    /// Tracks each card's visual countdown ring progress so hover/menu/drag/focus holds freeze the ring
    /// in place and resuming continues smoothly without jumping backwards.
    private struct CountdownVisual {
        enum Mode: Equatable {
            case running(startedAt: TimeInterval, duration: TimeInterval, startFraction: CGFloat)
            case paused(fraction: CGFloat)
        }

        var interval: TimeInterval
        var mode: Mode

        func currentFraction(at now: TimeInterval) -> CGFloat {
            switch mode {
            case .paused(let fraction):
                return fraction
            case .running(let startedAt, let duration, let startFraction):
                guard duration > 0 else { return 0 }
                let elapsed = max(0, now - startedAt)
                let progress = min(max(1 - elapsed / duration, 0), 1)
                return startFraction * CGFloat(progress)
            }
        }
    }

    /// What keeps each card from closing by itself right now, and when each card closes while Settings says
    /// cards do.
    private var schedule = CardCloseSchedule()
    private var recoveryCompletions: [UUID: () -> Void] = [:]
    private enum MissingOutput { case copy, other }
    private var unsavedScreenshots: [UUID: MissingOutput] = [:]
    private var pendingWrites = 0
    public var hasPendingWrites: Bool { pendingWrites > 0 || !savingBeforeClose.isEmpty }

    private var countdownVisuals: [UUID: CountdownVisual] = [:]
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var lastCloseInterval: TimeInterval?
    private var closer: Task<Void, Never>?
    /// The card that has the keyboard, once the panel was clicked or asked for; it is held from closing by the
    /// keyboard, and let go when the keys go to another card.
    private(set) var selectedID: UUID?
    private var quickLookFocusReturn: StackQuickLookReturn?
    /// Whether Quick Access is currently auto-hidden against the screen edge.
    public private(set) var isTuckedAtEdge = false
    private var isPointerInStack = false
    private var restingPanelFrame: CGRect?
    private var restingScreenFrame: CGRect?
    private var edgeHideTask: Task<Void, Never>?
    private var edgeAnimationTask: Task<Void, Never>?
    private var edgeAnimationGeneration = 0
    /// Delay before newly arrived cards tuck to the screen edge when Auto-hide is enabled.
    var edgeHideInitialDelay: Duration = .milliseconds(2500)
    /// Delay after the pointer leaves the stack before tucking back to the screen edge.
    var edgeHideLeaveDelay: Duration = .milliseconds(450)
    var edgeSlideDuration: TimeInterval = Theme.Motion.slide

    public init(actions: Actions, history: HistoryStore? = nil) {
        self.actions = actions
        self.history = history
    }

    public var isEmpty: Bool { items.isEmpty }

    /// The captures Quick Access is holding, including cards tucked into the overflow stack.
    public var itemIDs: Set<UUID> { Set(items.map(\.id)) }

    private var visibleItemIDs: Set<UUID> {
        let ordered = displayItems
        let count = min(ordered.count, max(1, min(cardLimit, fittingCardCount)))
        return Set(ordered.suffix(count).map(\.id))
    }

    var visibleItems: [QuickAccessItem] {
        let visibleIDs = visibleItemIDs
        return items.filter { visibleIDs.contains($0.id) }
    }

    var overflowItems: [QuickAccessItem] {
        let visibleIDs = visibleItemIDs
        return items.filter { !visibleIDs.contains($0.id) && !isTrashing($0.id) }
    }

    private var displayItems: [QuickAccessItem] {
        let ids = Set(items.map(\.id))
        displayOrder.removeAll { !ids.contains($0) }
        var orderedIDs = Set(displayOrder)
        for item in items where orderedIDs.insert(item.id).inserted { displayOrder.append(item.id) }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        return displayOrder.compactMap { byID[$0] }
    }

    private func moveToEndOfDisplayOrder(_ id: UUID) {
        displayOrder.removeAll { $0 == id }
        displayOrder.append(id)
    }

    /// The capture held by a card, including a card in overflow.
    public func item(_ id: UUID) -> QuickAccessItem? {
        items.first { $0.id == id }
    }

    /// A tucked stack shows only its tab, so upload feedback and Retry need another home.
    public func hasVisibleCard(for id: UUID) -> Bool {
        panel?.isVisible == true && !isTuckedAtEdge && !isTrashing(id) && screenFrame(ofCard: id) != nil
    }

    private func isTrashing(_ id: UUID) -> Bool {
        trashing.contains { $0.id == id }
    }

    /// The cards not waiting to go to the Trash: what the keyboard, closing by itself, and the stack's commands act on.
    private var liveItems: [QuickAccessItem] {
        items.filter { !isTrashing($0.id) }
    }

    private var liveScreenshotItems: [QuickAccessItem] {
        liveItems.filter { $0.kind == .screenshot }
    }

    /// Shows a card for `item`, or brings an existing card for it back to the bottom of the stack.
    public func add(_ item: QuickAccessItem) {
        place(item, revealing: false)
    }

    func place(_ item: QuickAccessItem, revealing: Bool) {
        prepareForPlacement(item)
        insertIntoStack(item, restoring: revealing)
        if revealing { restartStackCountdowns() }
        showPlacedCard(item)
    }

    private func prepareForPlacement(_ item: QuickAccessItem) {
        if firstCaptureHint?.captureID != item.id { dismissFirstCaptureHint() }
        // Restoring a live capture from History only brings it to the front.
        // Keep its chosen write unless the input or saved-copy state changed.
        if !preservesSave(on: item) { invalidateActions(for: item.id) }
        // Restored while its card waits to go to the Trash: it stays.
        if takePendingTrash(item.id) != nil {
            stack?.setTrashing(false, for: item.id)
        }
    }

    /// Restart running and paused countdowns alike. The schedule reapplies existing holds
    /// when it syncs the stack. Failed saves and recovery cards remain outside the countdown.
    private func restartStackCountdowns() {
        for other in liveItems where schedule.isCounting(other.id) {
            schedule.restart(other.id)
            countdownVisuals[other.id] = nil
        }
    }

    private func showPlacedCard(_ item: QuickAccessItem) {
        detachedTrash[item.id] = nil
        actions.undo?.finishCard(item.id)
        if isTuckedAtEdge { untuckFromEdge(animated: false) }
        let preferences = actions.preferences()
        let target = QuickAccessPlacement.display(forCaptureOn: item.displayID, pointerOn: Self.pointerDisplayID(), followsPointer: preferences.onPointerDisplay)
        present(entering: item.id, on: target)
        panel?.orderFrontRegardless()
        stack?.updatePointerHover()
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        restartCountdown(for: item)
        updateCountdowns()
        scheduleEdgeTuckIfEligible(delay: edgeHideInitialDelay)
    }

    /// Trash drops the card's holds. History restore and Undo both need to put ongoing work back.
    private func restartCountdown(for item: QuickAccessItem) {
        schedule.restart(item.id)
        countdownVisuals[item.id] = nil
        if failures[item.id] != nil { hold(.failure, for: item.id, if: true) }
        if readingText[item.id] != nil { hold(.reading, for: item.id, if: true) }
        if let upload = actions.sharing.current(item) { hold(.upload, for: item.id, if: upload.holdsCard) }
        if actions.isBeingEdited(item) { hold(.editor, for: item.id, if: true) }
    }

    /// The card may be the only way to save a recovered recording. Keep its draft through
    /// Undo, failed saves and app termination until a save or an explicit dismissal.
    public func holdForRecovery(_ id: UUID, untilResolved completion: @escaping () -> Void) {
        guard item(id) != nil, !isTrashing(id) else { return }
        recoveryCompletions[id] = completion
        schedule.restart(id)
        scheduleCloser()
        cancelEdgeTuck()
    }

    /// Only a failed copy changes the Copy button. A canceled Save or pending
    /// upload needs the same protection without implying a clipboard failure.
    public func holdForUnsavedScreenshot(_ id: UUID, copyFailed: Bool) {
        guard let current = item(id), current.kind == .screenshot, !isTrashing(id), !actions.keepsHistory(),
              current.validatedSavedURL == nil, unsavedScreenshots[id] == nil else { return }
        unsavedScreenshots[id] = copyFailed ? .copy : .other
        schedule.restart(id)
        countdownVisuals[id] = nil
        stack?.setFailedCopy(copyFailed, for: id)
        stack?.setCountdownDisplay(nil, for: id)
        cancelEdgeTuck()
        if isTuckedAtEdge { untuckFromEdge(animated: true) }
        scheduleCloser()
    }

    func releaseUnsavedScreenshot(_ id: UUID) {
        guard unsavedScreenshots.removeValue(forKey: id) != nil else { return }
        stack?.setFailedCopy(false, for: id)
        updateCountdowns()
    }

    func resolveRecovery(_ id: UUID) {
        guard let completion = recoveryCompletions.removeValue(forKey: id) else { return }
        completion()
        updateCountdowns()
    }

    func insertIntoStack(_ item: QuickAccessItem) {
        insertIntoStack(item, restoring: false)
    }

    private func insertIntoStack(_ item: QuickAccessItem, restoring: Bool) {
        let item = restoreSavedCopies(for: item)
        items.removeAll { $0.id == item.id }
        recentlyClosed.removeAll { $0.item.id == item.id }
        if restoring {
            revealed.insert(item.id)
            let newer = items.firstIndex { $0.createdAt > item.createdAt }
            items.insert(item, at: newer ?? items.endIndex)
        } else {
            items.append(item)
        }
        // Keep the restored card visible even when an older capture belongs above the fold.
        moveToEndOfDisplayOrder(item.id)
    }

    @discardableResult
    public func selectOverflowItem(_ id: UUID) -> Bool {
        guard !isTrashing(id), items.contains(where: { $0.id == id }),
              !visibleItems.contains(where: { $0.id == id }) else { return false }
        moveToEndOfDisplayOrder(id)
        refresh()
        return true
    }

    func replaceVisibleCard(_ item: QuickAccessItem, at index: Int) {
        let isVisible = visibleItems.contains { $0.id == item.id }
        let size = actions.preferences().size
        let reshaped = isVisible && CaptureCardView.preferredHeight(for: item, size: size) != CaptureCardView.preferredHeight(for: items[index], size: size)
        items[index] = item
        if isVisible {
            stack?.replace(item)
        } else {
            stack?.updateOverflow(overflowItems)
        }
        if reshaped, let displayID {
            present(entering: nil, on: displayID)
        }
        // The preview, if it shows this card, shows the new picture.
        if selectedID == item.id { refreshPreview() }
    }

    /// Shows on capture `id`'s card why a copy of it could not be saved, or made to be dragged out, shared, or uploaded,
    /// says it to VoiceOver, and holds the card from closing by itself until a copy is saved (or, for one to hand over,
    /// made) or the card is closed, as a failed upload holds it. False when the capture has no card on screen to say it,
    /// so the caller can say it elsewhere; so too for a copy to hand over while the card says a copy could not be saved,
    /// which stays said and held, since making one to hand over saves nothing.
    @discardableResult
    public func showFailure(_ failure: ExportFailure, for id: UUID) -> Bool {
        guard item(id) != nil, !isTrashing(id) else { return false }
        guard failure.step == .saving || failures[id]?.step != .saving else { return false }
        failures[id] = failure
        stack?.setFailure(failure, for: id)
        hold(.failure, for: id, if: true)
        return hasVisibleCard(for: id)
    }

    private func reportFailure(_ failure: ExportFailure, for id: UUID) {
        if !showFailure(failure, for: id) { showExportFailure(failure.summary) }
    }

    /// Why capture `id`'s card says a copy of it could not be saved, while it does.
    func failure(for id: UUID) -> ExportFailure? {
        failures[id]
    }

    /// Capture `id`'s card no longer has a failure to show: a copy was saved, or made to hand over, after all.
    func clearFailure(for id: UUID) {
        guard failures.removeValue(forKey: id) != nil else { return }
        stack?.setFailure(nil, for: id)
        hold(.failure, for: id, if: false)
    }

    /// A copy of capture `id` to hand over (dragged out, shared, or uploaded) was made after all: its card no longer says
    /// one couldn't be. A copy that could not be saved is still said and held.
    public func clearHandOverFailure(for id: UUID) {
        if failures[id]?.step == .converting { clearFailure(for: id) }
    }

    /// Shows how a capture's upload stands on its card, if it has one; a card made later asks the actions. A card
    /// is not closed by itself while its upload goes, nor after it failed and waits for Retry.
    public func setUpload(_ upload: CardUpload?, for id: UUID) {
        stack?.setUpload(upload, for: id)
        if case .finished? = upload, let current = item(id), isCurrent(current) {
            releaseUnsavedScreenshot(id)
        }
        hold(.upload, for: id, if: upload?.holdsCard ?? false)
    }

    /// The annotation editor opened (or closed) on a capture. A card is not closed by itself while it is open, and has
    /// at least `CardCountdown.grace` more seconds once it is closed.
    public func setEditing(_ editing: Bool, for id: UUID) {
        if editing, firstCaptureHint?.captureID == id { dismissFirstCaptureHint() }
        hold(.editor, for: id, if: editing)
    }

    /// Where a capture's card is on screen, if it has one: for a confirmation shown beside it.
    public func screenFrame(ofCard id: UUID) -> CGRect? {
        stack?.screenFrame(ofCard: id)
    }

    /// The stack of cards as it stands on screen, shadow room left out, while it shows: what the text card keeps clear of.
    public var cardsFrame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        if isTuckedAtEdge, let layout = currentEdgeTuckLayout() {
            return layout.visiblePeekFrame
        }
        return (restingPanelFrame ?? panel.frame).insetBy(dx: CardStackView.margin, dy: CardStackView.margin)
    }

    /// Copies the newest card's capture: the keyboard path to Quick Access.
    public func copyLatest() {
        guard let latest = liveItems.last else { return }
        perform(.copy, on: latest, keyed: false)
    }

    /// Gives the newest card the keyboard, without the pointer: the cards then answer the keys of
    /// `CardKeys`. The app in front stays in front; Escape gives the keyboard back.
    public func focusLatest() {
        focus(on: liveItems.last?.id)
    }

    /// Opens the newest card's capture in the editor, as a double-click would, for scripted checks.
    public func annotateLatest() {
        guard let latest = liveItems.last else { return }
        actions.annotate(latest)
    }

    /// Shows the newest card's hover state without a pointer, for scripted checks.
    public func previewHoverOnLatest() {
        guard let latest = liveItems.last else { return }
        stack?.previewHover(latest.id)
    }

    /// A Finder replacement can keep the same History ID and revision while a
    /// confirmation or another card's filename panel is open.
    private struct CardVersion {
        let id: UUID
        let revision: UUID
        let primary: RegularFileStamp?

        init(_ item: QuickAccessItem) {
            id = item.id
            revision = item.contentRevision
            primary = RegularFileStamp(item.fileURL)
        }

        func matches(_ item: QuickAccessItem) -> Bool {
            item.id == id && item.contentRevision == revision && RegularFileStamp(item.fileURL) == primary
        }
    }

    private var savingBeforeClose: Set<UUID> = []
    private var approvedQuitFiles: [CardVersion] = []

    /// Other Quit decisions can run a nested event loop after Discard was chosen.
    public var hasChangedQuitFiles: Bool {
        approvedQuitFiles.contains { input in
            guard let current = item(input.id), !isTrashing(input.id), needsDismissalDecision(current) else { return false }
            return !input.matches(current)
        }
    }

    private func needsRecordingDecision(_ item: QuickAccessItem) -> Bool {
        guard recoveryCompletions[item.id] != nil || (item.kind == .recording && !actions.keepsHistory()) else { return false }
        return item.validatedSavedURL == nil || !isCurrent(item)
    }

    private func needsScreenshotDecision(_ item: QuickAccessItem) -> Bool {
        unsavedScreenshots[item.id] != nil && !actions.keepsHistory() && (item.validatedSavedURL == nil || !isCurrent(item))
    }

    private func needsDismissalDecision(_ item: QuickAccessItem) -> Bool {
        needsRecordingDecision(item) || needsScreenshotDecision(item)
    }

    private func isCurrent(_ item: QuickAccessItem) -> Bool {
        guard let history else { return true }
        guard let current = history.item(forFileAt: item.fileURL) else { return false }
        return current.id == item.id && current.effectiveContentRevision == item.contentRevision
    }

    /// The root compares this snapshot again after any other modal Quit decisions.
    public var pendingRecordingRevisions: [UUID: UUID] {
        Dictionary(uniqueKeysWithValues: liveItems.compactMap { item in
            guard needsRecordingDecision(item), !actions.hasRecordingDraft(item.id) else { return nil }
            return (item.id, history?.item(id: item.id)?.effectiveContentRevision ?? item.contentRevision)
        })
    }

    public var pendingScreenshotRevisions: [UUID: UUID] {
        Dictionary(uniqueKeysWithValues: liveItems.compactMap { item in
            guard needsScreenshotDecision(item) else { return nil }
            return (item.id, history?.item(id: item.id)?.effectiveContentRevision ?? item.contentRevision)
        })
    }

    public func canQuit() -> Bool {
        approvedQuitFiles.removeAll()
        guard !hasPendingWrites else { return false }
        let recordings = pendingRecordingRevisions, screenshots = pendingScreenshotRevisions
        let pending = Set(recordings.keys).union(screenshots.keys)
        guard !pending.isEmpty else { return true }
        let inputs = liveItems.filter { pending.contains($0.id) }.map(CardVersion.init)
        let decision = screenshots.isEmpty ? actions.recordingDecision(pending.count) : actions.unsavedCaptureDecision(pending.count)
        guard !hasPendingWrites, pendingRecordingRevisions == recordings, pendingScreenshotRevisions == screenshots,
              inputs.allSatisfy({ input in item(input.id).map(input.matches) == true }) else { return false }
        switch decision {
        case .save:
            saveBeforeClosing(inputs, close: [])
            return false
        case .keepOpen: return false
        case .discard:
            approvedQuitFiles = inputs
            return true
        }
    }

    /// A countdown hold alone cannot protect a queued export from Close All. Under
    /// Never, closing the card would release the file before the writer could read it.
    private func hasPendingSave(_ id: UUID) -> Bool {
        savingBeforeClose.contains(id) || activeActions[id]?.reservesWrite == true
    }

    private func allowsDismissal(of candidates: [QuickAccessItem]) -> Bool {
        guard !candidates.contains(where: { hasPendingSave($0.id) }) else { return false }
        let protected = candidates.filter { !isTrashing($0.id) && needsDismissalDecision($0) }
        guard !protected.isEmpty else { return true }
        let inputs = protected.map(CardVersion.init)
        let choice = protected.contains(where: needsScreenshotDecision)
            ? actions.unsavedCaptureDecision(protected.count) : actions.recordingDecision(protected.count)
        // A native alert runs its own event loop. It must never authorize a new revision or
        // a different recording that arrived while it was being read.
        guard inputs.allSatisfy({ input in item(input.id).map(input.matches) == true }),
              candidates.allSatisfy({ old in
            guard !hasPendingSave(old.id), let current = item(old.id), current.contentRevision == old.contentRevision else { return false }
            return isTrashing(current.id) || !needsDismissalDecision(current)
                || (protected.contains { $0.id == old.id } && isCurrent(current))
        }) else { return false }
        switch choice {
        case .keepOpen: return false
        case .discard: return true
        case .save:
            saveBeforeClosing(inputs, close: candidates)
            return false
        }
    }

    /// Hold recovery through the entire group. A later filename panel can
    /// outlive a previous card's export, even if the panel is cancelled.
    func resolveSavedCapture(_ id: UUID) {
        guard !savingBeforeClose.contains(id) else { return }
        releaseUnsavedScreenshot(id)
        resolveRecovery(id)
    }

    private func saveBeforeClosing(_ protected: [CardVersion], close candidates: [QuickAccessItem]) {
        let ids = Set(protected.map(\.id))
        guard savingBeforeClose.isDisjoint(with: ids) else { return }
        savingBeforeClose.formUnion(ids)
        Task { [weak self] in
            guard let self else { return }
            var written = Set<UUID>()
            defer {
                savingBeforeClose.subtract(ids)
                for input in protected {
                    guard let current = item(input.id), current.contentRevision == input.revision,
                          !isTrashing(input.id), isCurrent(current) else { continue }
                    if !input.matches(current) {
                        invalidateSavedCopy(of: current)
                        reportFailure(.saving(CocoaError(.fileReadUnknown), into: nil), for: input.id)
                    } else if current.validatedSavedURL != nil {
                        resolveSavedCapture(input.id)
                    } else if written.contains(input.id) {
                        _ = rejectInvalidSave(for: current, current: true)
                    }
                }
            }
            var requestedSaveAs = false
            for requested in protected {
                guard let current = item(requested.id), requested.matches(current),
                      isCurrent(current), !isTrashing(current.id) else { return }
                if current.validatedSavedURL != nil { continue }
                guard let activity = beginAction(.manual, for: current.id, saving: .save) else { return }
                let outcome = await save(current, .save, expected: requested)
                guard activeActions[current.id] === activity else { return }
                if activity.nextSaveAs != nil { requestedSaveAs = true }
                endAction(.manual, for: current.id, activity: activity)
                guard outcome.url != nil else { return }
                written.insert(current.id)
            }
            guard !requestedSaveAs, protected.allSatisfy({ input in
                guard let current = item(input.id), input.matches(current), isCurrent(current) else { return false }
                return current.validatedSavedURL != nil
            }), candidates.allSatisfy({ request in
                // Another card may have started its own Save while this group was waiting.
                guard activeActions[request.id]?.reservesWrite != true, let current = item(request.id),
                      current.contentRevision == request.contentRevision else { return false }
                return isTrashing(current.id) || !needsDismissalDecision(current)
            }) else { return }
            closeConfirmed(candidates)
        }
    }

    private func dismissAfterAction(_ id: UUID) {
        guard let current = item(id), !needsDismissalDecision(current), !hasPendingSave(id) else { return }
        dismiss(id)
    }

    public func dismiss(_ id: UUID) {
        guard !isTrashing(id), let current = item(id), allowsDismissal(of: [current]),
              !isTrashing(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
        close(items.remove(at: index))
        refresh()
        syncPreviewAfterChange()
    }

    /// Closes the newest card, the one nearest the corner.
    public func dismissLatest() {
        guard let latest = liveItems.last else { return }
        dismiss(latest.id)
    }

    /// Closing the stack must not shorten the configured Undo interval. Only the cards present
    /// when the person chose Close All are covered by a confirmation.
    public func dismissAll() {
        let candidates = items
        guard allowsDismissal(of: candidates) else { return }
        closeConfirmed(candidates)
    }

    private func closeConfirmed(_ candidates: [QuickAccessItem]) {
        guard !candidates.isEmpty else { return }
        let ids = Set(candidates.map(\.id))
        let closing = items.filter { ids.contains($0.id) }
        let closingIDs = Set(closing.map(\.id))
        items.removeAll { closingIDs.contains($0.id) }
        // A timeout may close only the neighbors of a card held by Quick Look.
        if let session = quickLookFocusReturn, quickLookFocusReturnTarget(for: session) == nil {
            quickLookFocusReturn = nil
        }
        for item in closing {
            if isTrashing(item.id), let undo = actions.undo, undo.contains(item.id) {
                var detached = QuickAccessItem(id: item.id, contentRevision: item.contentRevision, kind: item.kind, fileURL: item.fileURL, thumbnail: Self.hiddenThumbnail,
                                               pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight, displayID: item.displayID,
                                               createdAt: item.createdAt, duration: item.duration, recordingSizeReport: item.recordingSizeReport)
                detached.savedFile = item.savedFile
                detached.ownedFile = item.ownedFile
                detachedTrash[item.id] = detached
                undo.detachCard(item.id)
            } else {
                letGo(item, evicted: false)
            }
        }
        refresh()
    }

    /// The app is quitting: drop the restore history and send cards waiting under Undo on to the Trash.
    public func finishTrashingNow() {
        for id in trashing.map(\.id) { finishTrashing(id) }
        let released = recentlyClosed.filter(\.evicted)
        recentlyClosed.removeAll()
        for entry in released { actions.closed(entry.item) }
    }

    /// The restore command extends the stack's time even when it first undoes Trash.
    /// A card's own Undo still affects only that card.
    func restorePendingTrash() -> Bool {
        guard undoTrash() else { return false }
        restartStackCountdowns()
        updateCountdowns()
        return true
    }

    /// Brings back a card waiting to go to the Trash: the one moved last, without `id`. False when none waits.
    @discardableResult
    public func undoTrash(_ id: UUID? = nil) -> Bool {
        guard let id = id ?? trashing.last?.id, let restored = item(id) ?? detachedTrash[id],
              let pending = takePendingTrash(id) else { return false }
        defer { actions.undo?.finishCard(id) }
        let detached = detachedTrash.removeValue(forKey: id) != nil
        if history != nil, !isCurrent(restored) || RegularFileStamp(restored.fileURL) != pending.expectedPrimary {
            restoreChangedCapture(restored)
            return item(id) != nil
        }
        if detached {
            bringBackDetached(restored)
            return true
        }
        stack?.setTrashing(false, for: id)
        restartCountdown(for: restored)
        if panel?.isKeyWindow == true, selectedID == nil { select(id) }
        stack?.updateOverflow(overflowItems)
        updateCountdowns()
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        return true
    }

    private func bringBackDetached(_ detached: QuickAccessItem) {
        guard let entry = history?.item(forFileAt: detached.fileURL), entry.id == detached.id else {
            forgetMissingCard(detached.id)
            showTrashFailure(String(localized: "The capture’s file is missing.", bundle: .module))
            return
        }
        restore(entry, on: detached.displayID)
    }

    /// Saves a copy of every card's capture that has not been saved, as Save does on each, but under the file name
    /// pattern without asking: it is one command for many files, which Escape on one would not stop.
    public func saveAll() {
        // Hold the entire selection before yielding. An earlier export can outlast every
        // other countdown, including those of cards folded into the overflow list.
        let saving = liveItems.compactMap { item in
            beginAction(.manual, for: item.id, saving: .quiet).map { (item, $0) }
        }
        guard !saving.isEmpty else { return }
        pendingWrites += 1
        Task {
            defer { pendingWrites -= 1 }
            var saved = [QuickAccessItem.SavedFile]()
            var attempted = 0
            for (item, activity) in saving {
                await finish(item, activity: activity) { [self] in
                    guard let current = self.item(item.id), !isTrashing(item.id),
                          current.contentRevision == item.contentRevision else { return false }
                    guard isCurrent(current), let input = activity.reservation?.input, input.matches(current) else {
                        attempted += 1
                        reportFailure(.saving(CocoaError(.fileReadUnknown), into: nil), for: item.id)
                        return false
                    }
                    if current.validatedSavedURL != nil { return true }
                    attempted += 1
                    guard let url = await save(current, .quiet, expected: input).url,
                          let file = self.item(item.id)?.savedFile, file.validatedURL == url else { return false }
                    saved.append(file)
                    return true
                }
            }
            // Earlier files can move while later saves are still running.
            if attempted > 0 { actions.didSaveBatch(saved.compactMap(\.validatedURL), attempted) }
        }
    }

    /// Removes a capture that was deleted elsewhere: its card goes without the closed callback, and it
    /// can no longer be restored.
    public func remove(_ id: UUID) {
        savedCopiesByID[id] = nil
        thumbnailUpdates.removeValue(forKey: id)?.cancel()
        if firstCaptureHint?.captureID == id { dismissFirstCaptureHint() }
        activeActions[id] = nil
        failures[id] = nil
        recentlyClosed.removeAll { $0.item.id == id }
        takePendingTrash(id)
        detachedTrash[id] = nil
        unsavedScreenshots.removeValue(forKey: id)
        actions.undo?.finishCard(id)
        resolveRecovery(id)
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        schedule.forget(id)
        countdownVisuals[id] = nil
        refresh()
        syncPreviewAfterChange()
    }

    /// A failed lookup is not a confirmed deletion. Drop the stale card without telling
    /// the recording coordinator to erase its independently recoverable draft.
    private func forgetMissingCard(_ id: UUID) {
        recoveryCompletions[id] = nil
        remove(id)
    }

    /// Puts the stack back in its corner after a display is attached, removed, or changes mode: on the
    /// display it was on if that is still connected, otherwise on the main one.
    public func displaysChanged() {
        guard let displayID, !items.isEmpty else { return }
        present(entering: nil, on: displayID)
    }

    /// Applies live changes to Quick Access settings (corner, size, pointer display, auto-close timing) to visible cards.
    public func preferencesChanged() {
        let preferences = actions.preferences()
        let newInterval = preferences.closeInterval
        guard !items.isEmpty else {
            lastCloseInterval = newInterval
            return
        }
        if newInterval != lastCloseInterval {
            for item in liveItems {
                schedule.restart(item.id)
                countdownVisuals[item.id] = nil
            }
        }
        updateCountdowns()
        let target: CGDirectDisplayID
        if preferences.onPointerDisplay, let pointer = Self.pointerDisplayID() {
            target = pointer
        } else {
            target = displayID ?? items[items.count - 1].displayID
        }
        present(entering: nil, on: target)
        if !preferences.autoHidesAtEdge {
            untuckFromEdge(animated: true)
        } else if !isTuckedAtEdge {
            scheduleEdgeTuckIfEligible(delay: edgeHideInitialDelay)
        }
    }

    private func combineAllIntoCollage() {
        let screenshots = liveScreenshotItems
        guard screenshots.count >= 2 else { return }
        actions.combineIntoCollage?(screenshots)
    }

    private func exportAllAsPDF() {
        let screenshots = liveScreenshotItems
        guard screenshots.count >= 2 else { return }
        actions.exportAsPDF?(screenshots)
    }

    /// A card that left the stack goes on as it was: to the Trash if it waited to go there, else closed.
    private func letGo(_ item: QuickAccessItem, evicted: Bool) {
        if let pending = takePendingTrash(item.id) {
            sendToTrash(item, immediately: pending.immediately, expectedPrimary: pending.expectedPrimary)
        } else {
            close(item, evicted: evicted)
        }
    }

    private func rememberEvicted(_ item: QuickAccessItem) {
        close(item, evicted: true)
    }

    private func close(_ item: QuickAccessItem, evicted: Bool = false) {
        if firstCaptureHint?.captureID == item.id { dismissFirstCaptureHint() }
        activeActions[item.id] = nil
        failures[item.id] = nil
        recentlyClosed.append((item, evicted))
        if recentlyClosed.count > 20 {
            let oldest = recentlyClosed.removeFirst()
            if oldest.evicted { actions.closed(oldest.item) }
        }
        schedule.forget(item.id)
        countdownVisuals[item.id] = nil
        if !evicted {
            unsavedScreenshots.removeValue(forKey: item.id)
            resolveRecovery(item.id)
            actions.closed(item)
        }
        pruneSavedCopiesIfNeeded()
    }

    /// Re-lays the stack after cards left it; the last card slides out before the panel goes.
    private func refresh() {
        if !revealed.isEmpty { revealed.formIntersection(itemIDs) }
        updateCountdowns()
        if stack != nil, let latest = items.last {
            present(entering: nil, on: displayID ?? latest.displayID)
            return
        }
        reselectIfNeeded()
        stack?.show([], entering: nil) { [weak self] in self?.tearDown() }
    }

    /// Keeps the visible cards in their corner of the display, clearing the oldest ones into the hover stack when
    /// the display is short. The panel grows before the cards move up, and shrinks only after they have moved down.
    private func present(entering: UUID?, on displayID: CGDirectDisplayID) {
        // The panel is in the hand: it is laid out again where it is put down.
        guard moveStart == nil else { return }
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.displayID == displayID }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let preferences = actions.preferences()
        let margin = CardStackView.margin
        let size = liveSize ?? preferences.size
        // A stack moved up from its bottom corner, or down from its top one, has that much less room to grow.
        fitStack(to: availableStackHeight(visible) - min(max(preferences.offset.height, 0), visible.height), size: size)
        let stack = self.stack ?? makeStack()
        stack.size = size
        stack.corner = preferences.corner
        stack.deletesImmediately = preferences.deletesImmediately && actions.deleteImmediately != nil
        stack.buttons = preferences.buttons
        stack.spots = preferences.spots
        guard let panel else { return }
        let cornerFrame = QuickAccessPlacement.panelFrame(
            corner: preferences.corner, visible: visible, panelWidth: CardStackView.width(for: size),
            panelHeight: CardStackView.height(for: visibleItems, size: size), margin: margin, offset: preferences.offset
        )
        let frame = QuickAccessPlacement.keepingPanelOnDisplay(
            cornerFrame, display: screen.frame, neighboringDisplays: screens.filter { $0.frame != screen.frame }.map(\.frame)
        )
        restingPanelFrame = frame
        restingScreenFrame = screen.frame
        // A slide's final frame belongs to the layout that started it.
        let wasSliding = edgeAnimationTask != nil
        if wasSliding { cancelEdgeAnimation() }
        if entering != nil || !preferences.autoHidesAtEdge { isTuckedAtEdge = false }
        if isTuckedAtEdge, let tuck = currentEdgeTuckLayout() {
            panel.setFrame(tuck.tuckedPanelFrame, display: true)
            stack.setEdgeTuckOffset(tuck.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
            stack.show(visibleItems, overflow: overflowItems, entering: nil)
            stack.select(selectedID)
            self.displayID = screen.displayID ?? displayID
            return
        }
        if wasSliding || stack.isTuckedAtEdge {
            stack.isTuckedAtEdge = false
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
        }
        let oldFrame = panel.frame
        let sameEdge = abs(oldFrame.minX - frame.minX) < 0.5
            && abs(oldFrame.width - frame.width) < 0.5
            && (preferences.corner.isTop
                ? abs(oldFrame.maxY - frame.maxY) < 0.5
                : abs(oldFrame.minY - frame.minY) < 0.5)
        if !panel.isVisible || !sameEdge || frame.height >= oldFrame.height {
            let deltaY = (panel.isVisible && sameEdge && preferences.corner.isTop)
                ? oldFrame.origin.y - frame.origin.y
                : 0
            panel.setFrame(frame, display: true)
            if deltaY != 0 { stack.shiftCards(byY: deltaY) }
            stack.show(visibleItems, overflow: overflowItems, entering: entering)
        } else {
            let isTop = preferences.corner.isTop
            stack.show(visibleItems, overflow: overflowItems, entering: entering) { [weak self, weak panel, weak stack] in
                guard let self, let panel, let stack, !self.isTuckedAtEdge else { return }
                let deltaY = isTop ? panel.frame.origin.y - frame.origin.y : 0
                panel.setFrame(frame, display: true)
                if deltaY != 0 { stack.shiftCards(byY: deltaY) }
            }
        }
        stack.select(selectedID)
        stack.updatePointerHover()
        // The display actually used, so a stack moved off a removed display stays where it now is.
        self.displayID = screen.displayID ?? displayID
        updateFirstCaptureHint()
    }

    /// Every card takes the width a card's inner edge is dragged to, from the screen's edge side, as the pointer goes;
    /// Settings keep it once the edge is let go.
    func resizeCards(_ phase: CaptureCardView.GesturePhase) {
        let preferences = actions.preferences()
        switch phase {
        case .began(let pointer):
            untuckFromEdge(animated: false)
            resizeStart = ((liveSize ?? preferences.size).cardWidth, pointer.x)
            stack?.animatesLayout = false
        case .changed(let pointer):
            guard let start = resizeStart, let displayID else { return }
            let travel = pointer.x - start.pointerX
            let size = QuickAccessSize.dragged(to: start.width + (preferences.corner.slidesFromLeft ? travel : -travel))
            guard size != (liveSize ?? preferences.size) else { return }
            liveSize = size
            present(entering: nil, on: displayID)
        case .ended:
            guard resizeStart != nil else { return }
            resizeStart = nil
            stack?.animatesLayout = true
            if let size = liveSize {
                actions.resizeCards(size)
                liveSize = nil
            }
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    /// The panel follows the pointer while a card is dragged with Option held; put down, the cards keep to the corner
    /// of the display nearest them, as far in from it as they were left.
    func moveStack(_ phase: CaptureCardView.GesturePhase) {
        guard let panel else { return }
        switch phase {
        case .began(let pointer):
            untuckFromEdge(animated: false)
            moveStart = (panel.frame.origin, pointer)
        case .changed(let pointer):
            guard let start = moveStart else { return }
            panel.setFrameOrigin(CGPoint(x: start.panel.x + pointer.x - start.pointer.x, y: start.panel.y + pointer.y - start.pointer.y))
        case .ended:
            guard moveStart != nil else { return }
            moveStart = nil
            let cards = panel.frame.insetBy(dx: CardStackView.margin, dy: CardStackView.margin)
            let middle = CGPoint(x: cards.midX, y: cards.midY)
            let screen = NSScreen.screens.first { $0.frame.contains(middle) }
                ?? NSScreen.screens.min { Self.distance(from: middle, to: $0.frame) < Self.distance(from: middle, to: $1.frame) }
            guard let screen, let id = screen.displayID else { return }
            let placement = QuickAccessPlacement.placement(ofCards: cards, in: screen.visibleFrame)
            displayID = id
            actions.placeCards(placement.corner, placement.offset)
            present(entering: nil, on: id)
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    func fitStack(to height: CGFloat, size: QuickAccessSize) {
        let ordered = displayItems
        var count = min(ordered.count, cardLimit)
        while count > 1, CardStackView.height(for: Array(ordered.suffix(count)), size: size) - CardStackView.margin * 2 > height {
            count -= 1
        }
        fittingCardCount = count
        reselectIfNeeded()
    }

    private func tearDown() {
        guard items.isEmpty else { return }
        quickLookFocusReturn = nil
        dismissFirstCaptureHint()
        cancelEdgeTuck()
        cancelEdgeAnimation()
        isTuckedAtEdge = false
        isPointerInStack = false
        restingPanelFrame = nil
        restingScreenFrame = nil
        closer?.cancel()
        closer = nil
        schedule.removeAll()
        countdownVisuals.removeAll()
        selectedID = nil
        stack?.quickLook.close()
        stack?.quickLook.detach()
        stack?.closeOverflowPicker()
        stack?.swipeLatch.cancel()
        panel?.orderOut(nil)
        panel = nil
        stack = nil
        displayID = nil
        windowLease = nil
        MemoryRelief.returnFreedPages()
    }

    /// The display the pointer is on.
    private static func pointerDisplayID() -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }?.displayID
    }

    private func makeStack() -> CardStackView {
        let stack = CardStackView()
        stack.pointerLocation = stackPointerLocation
        stack.onCommand = { [weak self] command, item in self?.perform(command, on: item, keyed: false) }
        stack.onSelectOverflow = { [weak self] id in self?.selectOverflowItem(id) }
        stack.onCardCreated = { [weak self] card, item in
            guard let self else { return }
            self.restoreCardPresentation(card, for: item)
        }
        stack.hasTranslate = { [weak self] in self?.resolvedTranslate != nil }
        stack.onTranslate = { [weak self] item in
            guard let self, item.kind == .screenshot else { return }
            if self.firstCaptureHint?.captureID == item.id { self.dismissFirstCaptureHint() }
            self.resolvedTranslate?(item)
        }
        stack.fileToHandOver = { [weak self] item in self?.handover(item, forDrag: false) }
        stack.fileForDrag = { [weak self] item in self?.handover(item, forDrag: true) }
        stack.findCodes = actions.codes
        let sharing = actions.sharing
        stack.uploadMenu = sharing.menu
        stack.hasLink = sharing.hasLink
        stack.offersCurrentVersion = sharing.offersCurrentVersion
        stack.canDeleteFromStorage = sharing.canDeleteFromStorage
        stack.currentUpload = sharing.current
        stack.currentFailure = { [weak self] item in self?.failure(for: item.id) }
        stack.pictureOffer = actions.pictureChangeOffer
        stack.cardCount = { [weak self] in self?.liveItems.count ?? 0 }
        stack.onHold = { [weak self] id, hold, on in
            if hold == .drag, on, self?.firstCaptureHint?.captureID == id { self?.dismissFirstCaptureHint() }
            self?.hold(hold, for: id, if: on)
        }
        stack.onFocus = { [weak self] id in self?.focus(on: id) }
        stack.onPointerHover = { [weak self] id, hovering in self?.pointerHovered(id, hovering: hovering) }
        stack.onKey = { [weak self] command in self?.performKeyed(command) ?? false }
        stack.onResizeCards = { [weak self] phase in self?.resizeCards(phase) }
        stack.onMoveStack = { [weak self] phase in self?.moveStack(phase) }
        stack.onEdgeHoverChange = { [weak self] hovering in self?.handleEdgeHoverChange(hovering) }
        stack.onEdgeRevealClick = { [weak self] in self?.handleEdgeRevealClick() }
        stack.quickLook.onMove = { [weak self] offset in
            self?.move(by: offset, previewing: true)?.fileURL
        }
        stack.quickLook.onClose = { [weak self] in self?.previewClosed() }
        stack.quickLook.onOwnershipLost = { [weak self] in self?.endKeyboard() }
        let panel = QuickAccessPanel()
        panel.contentView = stack
        panel.onResignKey = { [weak self] in self?.keyboardLost() }
        panel.closesAfterAction = { [weak self] in self?.actions.preferences().closesAfterAction ?? true }
        panel.screenshotCardCount = { [weak self] in self?.liveScreenshotItems.count ?? 0 }
        panel.onCombineAllIntoCollage = actions.combineIntoCollage == nil ? nil : { [weak self] in self?.combineAllIntoCollage() }
        panel.onExportAllAsPDF = actions.exportAsPDF == nil ? nil : { [weak self] in self?.exportAllAsPDF() }
        self.panel = panel
        self.stack = stack
        return stack
    }

    func restoreCardPresentation(_ card: CaptureCardView, for item: QuickAccessItem) {
        if let latest = self.item(item.id) { card.item = latest }
        card.canRetry = { [weak self, id = item.id] in
            guard let self, let current = self.item(id) else { return false }
            return actions.sharing.canRetry(current)
        }
        card.refreshOutputState()
        card.copyFailed = unsavedScreenshots[item.id] == .copy
        card.allowsToss = { [weak self, id = item.id] in
            guard let self, let current = self.item(id) else { return false }
            guard unsavedScreenshots[id] == nil, recoveryCompletions[id] == nil, failures[id]?.step != .saving else { return false }
            // A stack moved away from the edge leaves room for drop targets on either side.
            guard actions.preferences().offset.width == 0 else { return false }
            return actions.keepsHistory() || current.validatedSavedURL != nil
        }
        card.closesAfterAction = { [weak self, id = item.id] in
            guard let self else { return false }
            guard let current = self.item(id), !needsDismissalDecision(current) else { return false }
            return actions.preferences().closesAfterAction
        }
        let pending = trashing.first { $0.id == item.id }
        if let pending { card.deletesImmediately = pending.immediately }
        card.isTrashing = pending != nil
        if let pending { card.updatePendingCopyName(pending.owned?.validatedURL?.lastPathComponent) }
        if let display = countdownDisplay(for: item.id) { card.setCountdownDisplay(display) }
    }

    func handover(_ item: QuickAccessItem, forDrag: Bool, in folder: URL = ExportedFiles.standardFolder) -> URL? {
        do {
            let file = try actions.fileToHandOver(item).get()
            let needsCopy = forDrag && file.standardizedFileURL == item.fileURL.standardizedFileURL
            let result = needsCopy ? try ExportedFiles.stagedCopy(of: file, in: folder) : file
            clearHandOverFailure(for: item.id)
            return result
        } catch {
            let failure = (error as? ExportFailure) ?? .converting(error)
            reportFailure(failure, for: item.id)
            return nil
        }
    }

    /// How a capture is saved.
    private enum SaveKind {
        /// The card's Save: named from the file name pattern, asking for the name when Settings say so.
        case save
        /// Save As…, in the system's panel.
        case saveAs
        /// A save nobody waits at (Save All, a card closing by itself): named from the pattern, never asked.
        case quiet
    }

    private struct SaveAsRequest {
        let revision: UUID
        let primary: RegularFileStamp?
        let keepsCard: Bool
    }

    /// Save As must get its own panel. If a regular export is starting or running,
    /// transfer the card to the panel when that export's last waiter finishes.
    private func requestSaveAs(_ item: QuickAccessItem, keepsCard: Bool) {
        if let activity = activeActions[item.id], activity.reservesWrite || activity.running.contains(.automatic) {
            guard activity.manualSave != .saveAs, activity.nextSaveAs == nil else { return }
            activity.nextSaveAs = SaveAsRequest(revision: item.contentRevision, primary: RegularFileStamp(item.fileURL), keepsCard: keepsCard)
            return
        }
        complete(item, keepsCard: keepsCard, saving: .saveAs) { [self] in await save(item, .saveAs).url != nil }
    }

    /// Join saves only for the same card and picture. An older export can still own its file,
    /// but it cannot mark the new picture saved or close the replacement card.
    private func save(_ item: QuickAccessItem, _ kind: SaveKind, expected: CardVersion? = nil) async -> SaveOutcome {
        guard let activity = activeActions[item.id] else { return .cancelled }
        // A manual Save can be accepted on the last turn of a timed write.
        // SingleFlight has then finished before the joining task gets its first turn.
        if let completed = activity.completedSave {
            guard let url = completed.validatedURL, self.item(item.id)?.validatedSavedURL == url, isCurrent(item) else {
                return rejectInvalidSave(for: item, current: isCurrent(item))
            }
            return .saved(url)
        }
        return await saves.run(activity.saveKey) { [self] in
            guard activeActions[item.id] === activity, expected?.matches(item) != false else { return .cancelled }
            let outcome = switch kind {
            case .save: await actions.save(item, true)
            case .saveAs: await actions.saveAs(item)
            case .quiet: await actions.save(item, false)
            }
            let current = activeActions[item.id] === activity && isCurrent(item) && expected?.matches(item) != false
            switch outcome {
            case .saved(let url):
                // A successful write callback may be stale by the time its caller resumes. Never
                // let a missing, replaced or non-regular destination consume the only live card.
                let saved = QuickAccessItem.SavedFile(url)
                guard saved.validatedURL != nil, !AtomicFileCopy.isSameFile(url, item.fileURL) else {
                    return rejectInvalidSave(for: item, current: current)
                }
                // Showing the receipt can re-enter the application. Do not resolve a recovery
                // draft, release the screenshot hold or claim a replacement at the same path.
                if current, activity.wantsSaveReceipt { actions.didSave(url) }
                let stillCurrent = current && activeActions[item.id] === activity && isCurrent(item) && expected?.matches(item) != false
                guard saved.validatedURL != nil else { return rejectInvalidSave(for: item, current: stillCurrent) }
                markSaved(item.id, file: saved, byCard: true, isCurrent: stillCurrent)
                guard stillCurrent else { return .cancelled }
                guard self.item(item.id)?.validatedSavedURL == url else {
                    return rejectInvalidSave(for: item, current: true)
                }
                activity.completedSave = saved
            case .failed(let failure):
                if current { reportFailure(failure, for: item.id) }
                else if activity.running.contains(.manual) { showExportFailure(failure.summary) }
            case .cancelled: break
            }
            return current ? outcome : .cancelled
        }
    }

    private func rejectInvalidSave(for item: QuickAccessItem, current: Bool) -> SaveOutcome {
        guard current else { return .cancelled }
        let message = String(localized: "The saved copy moved or changed.", bundle: .module)
        let failure = ExportFailure(cause: .other, summary: message, detail: message)
        reportFailure(failure, for: item.id)
        return .failed(failure)
    }

    /// Moves a capture to the Trash: its card waits under Undo as long as Settings gives it, then goes, and its capture
    /// with it; with Undo off it goes at once. When that card had the keyboard, the keyboard moves on to the card beside
    /// it; a card trashed with the pointer leaves the keyboard where it is.
    private func trash(_ requested: QuickAccessItem) {
        guard let item = item(requested.id), !isTrashing(item.id), actions.undo?.contains(item.id) != true else { return }
        guard !actions.isBeingEdited(item) else {
            showTrashFailure(String(localized: "Close the capture’s editor first.", bundle: .module))
            return
        }
        let preferences = actions.preferences()
        let immediately = preferences.deletesImmediately && actions.deleteImmediately != nil
        let expectedPrimary = RegularFileStamp(item.fileURL)
        let offeredCopy = item.validatedOwnSavedURL
        if preferences.undoTime == 0, losesRecovery(item.id, immediately: immediately) {
            let deletion = CaptureDeletionWording(immediately: immediately)
            let detail = immediately
                ? String(localized: "This permanently removes the capture, its marks and its text.", bundle: .module)
                : String(localized: "Putting the file back from the Trash won’t restore its marks or text.", bundle: .module)
            let copy = offeredCopy.map { url in String(localized: "This also removes “\(url.lastPathComponent)”.", bundle: .module) }
            guard actions.confirmLoss(deletion.action, Sentences.joined(detail, copy), deletion.action),
                  let checked = self.item(item.id), !isTrashing(item.id), checked.contentRevision == item.contentRevision,
                  item.validatedOwnSavedURL == offeredCopy, checked.validatedOwnSavedURL == offeredCopy else { return }
        }
        let requestedCopy = offeredCopy?.lastPathComponent
        untuckFromEdge(animated: true)
        actions.sharing.cancel(item)
        activeActions[item.id] = nil
        let next = visibleNeighbor(of: item.id)
        let hadKeyboard = selectedID == item.id
        schedule.forget(item.id)
        countdownVisuals[item.id] = nil
        let undoTime = preferences.undoTime
        let hadPanel = panel != nil
        if undoTime > 0 {
            holdUnderUndo(item, immediately: immediately, expectedPrimary: expectedPrimary, for: .seconds(undoTime))
        } else {
            goToTrash(item, immediately: immediately, expectedPrimary: expectedPrimary)
        }
        if hadKeyboard {
            if let next { focus(on: next) }
            else { select(nil) }
        }
        syncPreviewAfterChange()
        let failedToGo = undoTime == 0 && self.item(item.id) != nil
        if hadPanel, !failedToGo {
            VoiceOver.announce(CaptureDeletionWording(immediately: immediately).done(including: requestedCopy), from: panel)
        }
    }

    private func losesRecovery(_ id: UUID, immediately: Bool) -> Bool {
        if immediately || recoveryCompletions[id] != nil || unsavedScreenshots[id] != nil { return true }
        guard let history, let entry = history.item(id: id) else { return false }
        return CaptureUndoController.losesEdits(entry, in: history)
    }

    private func removalTimer(_ id: UUID, after time: Duration) -> Task<Void, Never> {
        let wait = waitUnderUndo
        return Task { [weak self] in
            try? await wait(time)
            guard !Task.isCancelled else { return }
            self?.finishTrashing(id)
        }
    }

    private func pauseRemoval(_ id: UUID) -> () -> Void {
        guard let pending = trashing.first(where: { $0.id == id }) else { return {} }
        let remaining = max(.zero, ContinuousClock.now.duration(to: pending.deadline))
        pending.sender.cancel()
        return { [weak self] in
            guard let self, let index = trashing.firstIndex(where: { $0.id == id && $0.sender == pending.sender }) else { return }
            trashing[index].deadline = ContinuousClock.now.advanced(by: remaining)
            trashing[index].sender = removalTimer(id, after: remaining)
        }
    }

    /// Keeps a trashed card under Undo for the original interval, even if the panel disappears.
    private func holdUnderUndo(_ item: QuickAccessItem, immediately: Bool, expectedPrimary: RegularFileStamp?, for time: Duration) {
        let id = item.id
        guard self.item(id) != nil else { return }
        let sender = removalTimer(id, after: time)
        trashing.append(PendingTrash(id: id, immediately: immediately, revision: item.contentRevision,
                                     expectedPrimary: expectedPrimary, owned: item.ownedFile,
                                     sender: sender, deadline: ContinuousClock.now.advanced(by: time)))
        let wording = CaptureDeletionWording(immediately: immediately).done(including: item.validatedOwnSavedURL?.lastPathComponent)
        actions.undo?.trackCard(id: id, wording: wording, undo: { [weak self] in self?.undoTrash(id) ?? false },
            commit: { [weak self] in self?.finishTrashing(id) },
            irreversible: { [weak self] in self?.losesRecovery(id, immediately: immediately) ?? immediately },
            pause: { [weak self] in self?.pauseRemoval(id) ?? {} })
        stack?.setTrashing(true, for: id, immediately: immediately)
        stack?.updateOverflow(overflowItems)
        updateCountdowns()
    }

    @discardableResult
    private func takePendingTrash(_ id: UUID) -> PendingTrash? {
        guard let index = trashing.firstIndex(where: { $0.id == id }) else { return nil }
        let pending = trashing.remove(at: index)
        pending.sender.cancel()
        return pending
    }

    /// A card's wait under Undo is over: it goes, and its capture to the Trash.
    private func finishTrashing(_ id: UUID) {
        guard var item = item(id) ?? detachedTrash[id], let pending = takePendingTrash(id) else { return }
        defer { actions.undo?.finishCard(id) }
        let detached = detachedTrash.removeValue(forKey: id) != nil
        if detached {
            item.savedFile = savedCopiesByID[id]?.saved
            item.ownedFile = savedCopiesByID[id]?.owned
        }
        guard item.contentRevision == pending.revision, isCurrent(item) else {
            restoreChangedCapture(item)
            return
        }
        // Neither a new path nor a replacement at the same path belongs to the old request.
        item.ownedFile = item.validatedOwnSavedURL == pending.owned?.validatedURL ? pending.owned : nil
        goToTrash(item, immediately: pending.immediately, expectedPrimary: pending.expectedPrimary)
    }

    private func restoreChangedCapture(_ old: QuickAccessItem) {
        let id = old.id
        stack?.setTrashing(false, for: id)
        if let history, let latest = history.item(id: id) {
            if item(id) == nil { restore(latest, on: old.displayID) }
            let url = history.fileURL(for: latest)
            pictureChanged(latest, savedCopyIsStale: true) {
                await HistoryStore.cardThumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels)
            }
            schedule.keepOpen(id)
        } else if history != nil {
            forgetMissingCard(id)
        }
        refresh()
        showTrashFailure(String(localized: "The capture changed. Nothing was deleted.", bundle: .module))
    }

    /// The card goes, and its capture to the Trash.
    private func goToTrash(_ item: QuickAccessItem, immediately: Bool, expectedPrimary: RegularFileStamp?) {
        sendToTrash(item, immediately: immediately, expectedPrimary: expectedPrimary)
        refresh()
        if !items.isEmpty, !isTuckedAtEdge {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    /// Moves a capture to the Trash after Undo expires. A failure keeps its card available for retry.
    private func sendToTrash(_ item: QuickAccessItem, immediately: Bool, expectedPrimary: RegularFileStamp?) {
        let message: String
        guard isCurrent(item), RegularFileStamp(item.fileURL) == expectedPrimary else { restoreChangedCapture(item); return }
        if actions.isBeingEdited(item) {
            message = String(localized: "Close the capture’s editor first.", bundle: .module)
        } else {
            do {
                if let checked = actions.removeChecked {
                    guard let expectedPrimary else { throw CocoaError(.fileReadNoSuchFile) }
                    try checked(item, immediately, expectedPrimary)
                } else if immediately, let delete = actions.deleteImmediately {
                    try delete(item)
                } else {
                    try actions.moveToTrash(item)
                }
                savedCopiesByID[item.id] = nil
                items.removeAll { $0.id == item.id }
                unsavedScreenshots.removeValue(forKey: item.id)
                resolveRecovery(item.id)
                failures[item.id] = nil
                countdownVisuals[item.id] = nil
                return
            } catch {
                if let latest = history?.item(id: item.id),
                   latest.effectiveContentRevision != item.contentRevision || RegularFileStamp(item.fileURL) != expectedPrimary {
                    restoreChangedCapture(item)
                    return
                }
                message = CaptureDeletionWording(immediately: immediately).failed
            }
        }
        if items.contains(where: { $0.id == item.id }) {
            stack?.setTrashing(false, for: item.id)
            schedule.keepOpen(item.id)
            updateCountdowns()
        } else if actions.undo?.contains(item.id) == true {
            bringBackDetached(item)
        } else {
            rememberEvicted(item)
        }
        showTrashFailure(message)
    }

    // MARK: Closing by itself

    /// The time now, to count the cards' time against; stops while the Mac sleeps.
    private var now: TimeInterval { clock() }

    /// A card is kept from closing by itself (the pointer over it, its menu open, a drag out of it, an upload),
    /// or let go.
    private func hold(_ hold: CardCountdown.Hold, for id: UUID, if on: Bool) {
        guard items.contains(where: { $0.id == id }), !isTrashing(id) else { return }
        schedule.hold(hold, for: id, if: on, at: now)
        if schedule.isCounting(id) { scheduleCloser() }
        if Self.blocksEdgeTuck(hold) {
            if on {
                untuckFromEdge(animated: true)
            } else {
                scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
            }
        }
    }

    // MARK: Screen-Edge Auto-Hide

    private static func blocksEdgeTuck(_ hold: CardCountdown.Hold) -> Bool {
        switch hold {
        case .pointer, .menu, .overflowPicker, .drag, .action, .sharing, .reading, .preview, .keyboard, .onboarding, .failure:
            true
        case .editor, .upload:
            false
        }
    }

    private var canTuckAtEdge: Bool {
        guard actions.preferences().autoHidesAtEdge,
              !items.isEmpty,
              panel?.isVisible == true,
              !isPointerInStack,
              selectedID == nil,
              moveStart == nil,
              resizeStart == nil,
              firstCaptureHint == nil,
              trashing.isEmpty, recoveryCompletions.isEmpty, unsavedScreenshots.isEmpty,
              stack?.isOverflowPickerPresented != true,
              stack?.quickLook.isShowing != true else {
            return false
        }
        return !liveItems.contains { item in
            schedule.holds(on: item.id).contains(where: Self.blocksEdgeTuck)
        }
    }

    private func currentEdgeTuckLayout() -> QuickAccessPlacement.EdgeTuckLayout? {
        guard let resting = restingPanelFrame, let screen = restingScreenFrame else { return nil }
        return QuickAccessPlacement.edgeTuckLayout(
            resting: resting,
            corner: actions.preferences().corner,
            screen: screen,
            margin: CardStackView.margin
        )
    }

    private func cancelEdgeTuck() {
        edgeHideTask?.cancel()
        edgeHideTask = nil
    }

    private func cancelEdgeAnimation() {
        edgeAnimationGeneration += 1
        edgeAnimationTask?.cancel()
        edgeAnimationTask = nil
    }

    private func scheduleEdgeTuckIfEligible(delay: Duration) {
        cancelEdgeTuck()
        guard canTuckAtEdge else { return }
        edgeHideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.canTuckAtEdge else { return }
            self.tuckToEdge(animated: true)
        }
    }

    func handleEdgeHoverChange(_ hovering: Bool) {
        isPointerInStack = hovering
        if hovering {
            untuckFromEdge(animated: true)
        } else {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    private func handleEdgeRevealClick() {
        isPointerInStack = true
        untuckFromEdge(animated: true)
    }

    func tuckToEdge(animated: Bool) {
        cancelEdgeTuck()
        guard !isTuckedAtEdge, canTuckAtEdge,
              let panel, let stack, let layout = currentEdgeTuckLayout() else { return }
        isTuckedAtEdge = true
        stack.isTuckedAtEdge = true
        cancelEdgeAnimation()
        let generation = edgeAnimationGeneration
        let duration = (animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? edgeSlideDuration : 0
        if duration > 0 {
            panel.setFrame(layout.animatedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.restingStackOffsetX, clipped: true, animated: false)
            stack.setEdgeTuckOffset(layout.tuckedStackOffsetX, clipped: true, animated: true, duration: duration)
            edgeAnimationTask = Task { [weak self, weak panel, weak stack] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, let panel, let stack,
                      self.edgeAnimationGeneration == generation, self.isTuckedAtEdge else { return }
                self.edgeAnimationTask = nil
                panel.setFrame(layout.tuckedPanelFrame, display: true)
                stack.setEdgeTuckOffset(layout.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
            }
        } else {
            panel.setFrame(layout.tuckedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
        }
    }

    func untuckFromEdge(animated: Bool) {
        cancelEdgeTuck()
        guard isTuckedAtEdge || (!animated && edgeAnimationTask != nil) else { return }
        isTuckedAtEdge = false
        cancelEdgeAnimation()
        let generation = edgeAnimationGeneration
        guard let panel, let stack else { return }
        stack.isTuckedAtEdge = false
        guard let resting = restingPanelFrame, let layout = currentEdgeTuckLayout() else {
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
            return
        }
        let duration = (animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? edgeSlideDuration : 0
        if duration > 0 {
            panel.setFrame(layout.animatedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.tuckedStackOffsetX, clipped: true, animated: false)
            stack.setEdgeTuckOffset(layout.restingStackOffsetX, clipped: true, animated: true, duration: duration)
            edgeAnimationTask = Task { [weak self, weak panel, weak stack] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, let panel, let stack,
                      self.edgeAnimationGeneration == generation, !self.isTuckedAtEdge else { return }
                self.edgeAnimationTask = nil
                panel.setFrame(resting, display: true)
                stack.setEdgeTuckOffset(0, clipped: false, animated: false)
                stack.updatePointerHover()
            }
        } else {
            panel.setFrame(resting, display: true)
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
            stack.updatePointerHover()
        }
    }

    /// Starts the time of every card that has none while Settings has cards close by themselves, and stops all of
    /// it while they do not. Cards already counting keep their own time, whatever the interval was.
    private func updateCountdowns() {
        let interval = actions.preferences().closeInterval
        lastCloseInterval = interval
        schedule.sync(cards: liveItems.compactMap { recoveryCompletions[$0.id] == nil && unsavedScreenshots[$0.id] == nil ? $0.id : nil }, interval: interval, at: now)
        scheduleCloser()
    }

    /// Sleeps until the first card is due; nothing runs while every card is held or none counts down.
    private func scheduleCloser() {
        closer?.cancel()
        closer = nil
        let current = now
        syncCountdownVisuals(at: current)
        guard let soonest = schedule.timeUntilNextClose(at: current) else { return }
        closer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(soonest + 0.02))
            guard !Task.isCancelled, let self else { return }
            self.closeDueCards(at: self.now)
        }
    }

    private func syncCountdownVisuals(at now: TimeInterval) {
        let liveIDs = Set(liveItems.map(\.id))
        for staleID in countdownVisuals.keys where !liveIDs.contains(staleID) || !schedule.isCounting(staleID) {
            countdownVisuals[staleID] = nil
            stack?.setCountdownDisplay(nil, for: staleID)
        }
        for item in liveItems {
            guard schedule.isCounting(item.id) else {
                countdownVisuals[item.id] = nil
                stack?.setCountdownDisplay(nil, for: item.id)
                continue
            }
            let existing = countdownVisuals[item.id]
            if let state = schedule.countdownState(for: item.id, at: now) {
                var fraction = CGFloat(min(max(state.remaining / max(state.interval, 0.1), 0), 1))
                if let existing {
                    switch existing.mode {
                    case .running(let startedAt, let duration, _):
                        // Already gliding toward the same deadline: leave Core Animation undisturbed.
                        if abs(existing.interval - state.interval) < 0.01,
                           abs((startedAt + duration) - (now + state.remaining)) < 0.05 {
                            continue
                        }
                    case .paused(let pausedFraction):
                        // Extending the deadline for hover grace must not refill the ring.
                        fraction = min(pausedFraction, fraction)
                    }
                }
                countdownVisuals[item.id] = CountdownVisual(
                    interval: state.interval,
                    mode: .running(startedAt: now, duration: state.remaining, startFraction: fraction)
                )
                stack?.setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: fraction), for: item.id)
            } else if !schedule.holds(on: item.id).isEmpty {
                if case .paused = existing?.mode { continue }
                let interval = existing?.interval ?? lastCloseInterval ?? 10
                let fraction = existing?.currentFraction(at: now) ?? 1
                countdownVisuals[item.id] = CountdownVisual(interval: interval, mode: .paused(fraction: fraction))
                stack?.setCountdownDisplay(.paused(fraction: fraction, interval: interval), for: item.id)
            } else {
                countdownVisuals[item.id] = nil
                stack?.setCountdownDisplay(nil, for: item.id)
            }
        }
    }

    private func countdownDisplay(for id: UUID) -> CaptureCardView.CountdownDisplay? {
        guard let visual = countdownVisuals[id] else { return nil }
        switch visual.mode {
        case .running(let startedAt, let duration, _):
            let remaining = max(0, duration - (now - startedAt))
            return .running(remaining: remaining, interval: visual.interval, startFraction: visual.currentFraction(at: now))
        case .paused(let fraction):
            return .paused(fraction: fraction, interval: visual.interval)
        }
    }

    func closeDueCards(at now: TimeInterval) {
        // Dismiss ordinary cards in stack order in one layout pass. A pending export must
        // finish independently before its card can close.
        let due = Set(schedule.takeDue(at: now))
        var closing: [QuickAccessItem] = []
        for item in liveItems where due.contains(item.id) {
            countdownVisuals[item.id] = nil
            if actions.preferences().closeAction == .saveAndClose, item.validatedSavedURL == nil {
                saveOnTimeout(item)
            } else if needsDismissalDecision(item) {
                schedule.keepOpen(item.id)
            } else if !hasPendingSave(item.id) {
                closing.append(item)
            }
        }
        if !closing.isEmpty {
            closeConfirmed(closing)
            syncPreviewAfterChange()
        }
        scheduleCloser()
    }

    private func saveOnTimeout(_ item: QuickAccessItem) {
        let id = item.id
        // The card goes once its copy is saved, which never asks for a name: nobody is waiting for it. A copy that
        // could not be saved leaves the card, which may be the capture's only holder; it is not tried again. A
        // copy being saved already (by hand) is the one waited for.
        guard let activity = beginAction(.automatic, for: id) else { return }
        pendingWrites += 1
        Task {
            defer { pendingWrites -= 1 }
            guard activeActions[id] === activity else { return }
            let saved = await save(item, .quiet)
            guard activeActions[id] === activity else { return }
            endAction(.automatic, for: id, activity: activity)
            if activity.nextSaveAs != nil {
                schedule.restart(id)
                updateCountdowns()
                return
            }
            guard saved.url != nil else {
                schedule.keepOpen(id)
                scheduleCloser()
                return
            }
            // If the user hovered, focused, or started interacting while saving, keep the card open.
            guard schedule.holds(on: id).isEmpty, recoveryCompletions[id] == nil else {
                schedule.restart(id)
                updateCountdowns()
                return
            }
            dismissAfterAction(id)
        }
    }

    // MARK: Keyboard

    /// Gives the keyboard to a card: ringed, and its keys answered. The panel takes the keys without the
    /// app coming forward, so the app in front stays in front and is typed in again once the keys go back.
    private func focus(on id: UUID?) {
        guard let id, items.contains(where: { $0.id == id }) else { return }
        if isTuckedAtEdge { untuckFromEdge(animated: true) }
        if !visibleItems.contains(where: { $0.id == id }) { _ = selectOverflowItem(id) }
        guard let panel, let stack else { return }
        panel.allowsKey = true
        panel.makeKey()
        panel.makeFirstResponder(stack)
        select(id)
    }

    /// The pointer actively entered a card (or left it, which changes nothing): when the panel already holds the
    /// keyboard, the selection ring moves to the card under it, without ordering or re-keying the panel.
    private func pointerHovered(_ id: UUID, hovering: Bool) {
        guard hovering, items.contains(where: { $0.id == id }), !isTrashing(id) else { return }
        if panel?.isKeyWindow == true, selectedID != id {
            select(id)
        }
    }

    /// Rings a card, holds it from closing, and lets the one before go; nil takes the ring away.
    func select(_ id: UUID?) {
        if let previous = selectedID { hold(.keyboard, for: previous, if: false) }
        selectedID = id
        if let id, items.contains(where: { $0.id == id }), !visibleItems.contains(where: { $0.id == id }) {
            _ = selectOverflowItem(id)
        }
        if let id { hold(.keyboard, for: id, if: true) }
        stack?.select(id)
    }

    /// The panel lost the keys (a click elsewhere, a window of this app in front). The ring goes unless the
    /// preview is up, which has the keys itself and returns them.
    private func keyboardLost() {
        guard stack?.quickLook.isShowing == true || quickLookFocusReturn != nil else {
            endKeyboard()
            return
        }
    }

    /// Gives the keyboard back to the app in front: the ring goes, and the panel is ordered out and in again,
    /// which hands the keys on without hiding the cards.
    private func endKeyboard() {
        quickLookFocusReturn = nil
        select(nil)
        // With no card selected, the preview closing does not take the keys back.
        stack?.quickLook.close()
        guard let panel else { return }
        let hadKeys = panel.isKeyWindow
        panel.allowsKey = false
        if hadKeys {
            stack?.closeOverflowPicker()
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
    }

    /// The keyboard moves to the newest card when the card that had it is gone.
    private func reselectIfNeeded() {
        guard let selectedID else { return }
        let isVisible = visibleItems.contains { $0.id == selectedID }
        guard !isVisible || !liveItems.contains(where: { $0.id == selectedID }) else { return }
        let newestVisible = visibleItems.last(where: { !isTrashing($0.id) })?.id
        select(newestVisible ?? liveItems.last?.id)
        syncPreviewAfterChange()
    }

    private func previewClosed() {
        guard let token = quickLookFocusReturn?.token else {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
            return
        }
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let session = self.quickLookFocusReturn, session.token == token else { return }
                guard self.stack?.quickLook.hasExternalOwner != true else {
                    self.endKeyboard()
                    return
                }
                let target = self.quickLookFocusReturnTarget(for: session)
                self.quickLookFocusReturn = nil
                if let target {
                    self.focus(on: target)
                } else {
                    self.scheduleEdgeTuckIfEligible(delay: self.edgeHideLeaveDelay)
                }
            }
        }
    }

    private func quickLookFocusReturnTarget(for session: StackQuickLookReturn) -> UUID? {
        if let selectedID, liveItems.contains(where: { $0.id == selectedID }) { return selectedID }
        guard liveItems.contains(where: { $0.id == session.originID }) else { return nil }
        return session.originID
    }

    /// Keeps Quick Look synchronized when the previewed card is dismissed, trashed, or removed.
    private func syncPreviewAfterChange() {
        guard let stack, stack.quickLook.isShowing else { return }
        if let selectedID, let current = item(selectedID), !isTrashing(selectedID), actions.canPreview(current) {
            stack.quickLook.replace(with: current.fileURL)
        } else {
            quickLookFocusReturn = nil
            select(nil)
            stack.quickLook.close()
        }
    }

    /// The next live card beside `id` in the visible stack, or the previous one if it is last.
    private func visibleNeighbor(of id: UUID) -> UUID? {
        let visible = visibleItems.filter { !isTrashing($0.id) }
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return nil }
        return visible[(index + 1)...].first?.id ?? visible[..<index].last?.id
    }

    /// Moves the keyboard `offset` cards on (-1 is the card above, an older one); the card it lands on, if any.
    @discardableResult
    func move(by offset: Int, previewing: Bool = false) -> QuickAccessItem? {
        let items = liveItems
        guard let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) else { return nil }
        let target = index + offset
        guard items.indices.contains(target), !previewing || actions.canPreview(items[target]) else { return nil }
        select(items[target].id)
        return items[target]
    }

    /// A key of the table arrived: done on the card that has the keyboard. False when no card has it.
    private func performKeyed(_ command: CardCommand) -> Bool {
        // ⌘Z brings back the card moved to the Trash last, whichever card has the ring.
        if command == .undoTrash { return undoTrash() }
        if let selectedID, let item = item(selectedID) {
            perform(command, on: item, keyed: true)
            return true
        }
        // Escape always gives the keyboard back while the panel holds it, even if no live card is ringed.
        if command == .releaseKeyboard, panel?.isKeyWindow == true {
            endKeyboard()
            return true
        }
        return false
    }

    private struct SaveReservation {
        let input: CardVersion
        let saved: QuickAccessItem.SavedFile?
        let owned: QuickAccessItem.SavedFile?

        init(_ item: QuickAccessItem) {
            input = CardVersion(item)
            saved = item.savedFile
            owned = item.ownedFile
        }

        func matches(_ item: QuickAccessItem) -> Bool {
            input.matches(item) && saved?.url == saved?.validatedURL && saved?.url == item.savedFile?.url
                && owned?.url == owned?.validatedURL && owned?.url == item.ownedFile?.url
        }
    }

    private func preservesSave(on incoming: QuickAccessItem) -> Bool {
        guard let activity = activeActions[incoming.id], activity.reservesWrite, let reservation = activity.reservation,
              let current = item(incoming.id) else { return false }
        return reservation.matches(current) && reservation.matches(incoming) && isCurrent(incoming)
    }

    /// The schedule has a single action hold. A timed save and an explicit command can
    /// overlap, so only the last one to finish on this card and picture releases it.
    private final class ActiveActions {
        enum Kind { case manual, automatic }
        let saveKey = UUID()
        var running: Set<Kind> = []
        var reservation: SaveReservation?
        var manualSave: SaveKind?
        var nextSaveAs: SaveAsRequest?
        var reservesWrite: Bool { manualSave != nil || nextSaveAs != nil }
        var wantsSaveReceipt = false
        var completedSave: QuickAccessItem.SavedFile?
    }
    private var activeActions: [UUID: ActiveActions] = [:]

    private func beginAction(_ kind: ActiveActions.Kind, for id: UUID, saving: SaveKind? = nil) -> ActiveActions? {
        guard let item = item(id), !isTrashing(id) else { return nil }
        let activity = activeActions[id] ?? ActiveActions()
        guard activity.nextSaveAs == nil, activity.running.insert(kind).inserted else { return nil }
        if activity.reservation == nil, saving != nil || kind == .automatic { activity.reservation = SaveReservation(item) }
        if kind == .manual { activity.manualSave = saving }
        if saving == .save || saving == .saveAs { activity.wantsSaveReceipt = true }
        activeActions[id] = activity
        hold(.action, for: id, if: true)
        return activity
    }

    private func endAction(_ kind: ActiveActions.Kind, for id: UUID, activity: ActiveActions) {
        activity.running.remove(kind)
        if kind == .manual { activity.manualSave = nil }
        guard activity.running.isEmpty else { return }
        activeActions[id] = nil
        hold(.action, for: id, if: false)
        guard let next = activity.nextSaveAs, let current = item(id), !isTrashing(id),
              current.contentRevision == next.revision else { return }
        guard isCurrent(current), RegularFileStamp(current.fileURL) == next.primary else {
            reportFailure(.saving(CocoaError(.fileReadUnknown), into: nil), for: id)
            return
        }
        requestSaveAs(current, keepsCard: next.keepsCard)
    }

    func invalidateActions(for id: UUID) {
        guard let activity = activeActions.removeValue(forKey: id) else { return }
        hold(.action, for: id, if: false)
        if activity.running.contains(.automatic) {
            schedule.restart(id)
            updateCountdowns()
        }
    }

    /// `keepsCard`: the card stays once the action succeeds, as it does after a copy made with Option.
    private func complete(
        _ item: QuickAccessItem, showsCopyConfirmation: Bool = false, keepsCard: Bool = false, saving: SaveKind? = nil,
        action: @escaping () async -> Bool
    ) {
        guard let activity = beginAction(.manual, for: item.id, saving: saving) else { return }
        // Account synchronously, before the task's first turn. An invalidated activity
        // can still be writing even after an edit removed it from activeActions.
        if saving != nil { pendingWrites += 1 }
        Task {
            defer { if saving != nil { pendingWrites -= 1 } }
            await finish(item, activity: activity, showsCopyConfirmation: showsCopyConfirmation, keepsCard: keepsCard, action: action)
        }
    }

    private func finish(
        _ item: QuickAccessItem, activity: ActiveActions, showsCopyConfirmation: Bool = false,
        keepsCard: Bool = false, action: () async -> Bool
    ) async {
        guard activeActions[item.id] === activity else { return }
        let succeeded = await action()
        guard activeActions[item.id] === activity else { return }
        let shouldClose = actions.preferences().closesAfterAction && !keepsCard
        if succeeded, showsCopyConfirmation, isCurrent(item) {
            releaseUnsavedScreenshot(item.id)
            stack?.showCopied(item.id)
            if shouldClose {
                try? await Task.sleep(for: .milliseconds(900))
                guard activeActions[item.id] === activity else { return }
            }
        }
        endAction(.manual, for: item.id, activity: activity)
        if succeeded, shouldClose, activity.running.isEmpty, activity.nextSaveAs == nil { dismissAfterAction(item.id) }
    }

    // MARK: Commands

    /// What a card is told to do by its buttons, its menu, VoiceOver, or the keyboard: every way in comes here, so
    /// each command is done one way. `keyed`: it came from a key, and one that takes the person to a window or a
    /// panel, or closes the card, gives the keyboard back to the app in front first, as the click that would have
    /// done it with the pointer never came. Close All gives it back however it was asked for: no card is left to hold it.
    func perform(_ command: CardCommand, on item: QuickAccessItem, keyed: Bool) {
        if firstCaptureHint?.captureID == item.id { dismissFirstCaptureHint() }
        // A card waiting to go to the Trash only comes back, or lets go of the keyboard.
        guard !isTrashing(item.id) else {
            if command == .undoTrash { undoTrash(item.id) }
            else if command == .releaseKeyboard { endKeyboard() }
            return
        }
        switch command {
        case .copy:
            if keyed { endKeyboard() }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            complete(item, showsCopyConfirmation: true, keepsCard: keepOpen) { [self] in await actions.copy(item) }
        case .copyAndKeep:
            complete(item, showsCopyConfirmation: true, keepsCard: true) { [self] in await actions.copy(item) }
        case .save:
            if keyed { endKeyboard() }
            let current = self.item(item.id) ?? item
            // Honor what was on screen when the key was pressed. Refresh before handing
            // off a stale reveal, so a subsequent Save Again can write the requested copy.
            let wasSaved = keyed && stack?.showsSavedCopy(for: current.id) == true
            if current.validatedSavedURL != nil || (wasSaved && current.savedURL != nil) {
                stack?.replace(current)
                actions.reveal(current)
                return
            }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            complete(current, keepsCard: keepOpen, saving: .save) { [self] in
                await save(current, .save).url != nil
            }
        case .saveAs:
            if keyed { endKeyboard() }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            requestSaveAs(item, keepsCard: keepOpen)
        case .annotate:
            if keyed { endKeyboard() }
            actions.annotate(item)
        case .continueRecording:
            guard item.media == .movie, isCurrent(item), self.item(item.id)?.contentRevision == item.contentRevision else { return }
            if keyed { endKeyboard() }
            actions.continueRecording?(item)
        case .open:
            if keyed { endKeyboard() }
            actions.open(item)
        case .reveal:
            guard let current = self.item(item.id) else { return }
            stack?.replace(current)
            actions.reveal(current)
        case .recognizeText:
            if keyed { endKeyboard() }
            actions.recognizeText(item)
        case .copyText:
            copyText(item)
        case .print:
            if keyed { endKeyboard() }
            complete(item) { [self] in await actions.print(item) }
        case .pin:
            if keyed { endKeyboard() }
            complete(item) { [self] in await actions.pin(item) }
        case .upload:
            // Asked again: a key arrives without a menu having been read.
            if actions.sharing.menu().hasDefault { actions.sharing.upload(item, nil) }
        case .uploadTo(let destination):
            actions.sharing.upload(item, destination)
        case .cancelUpload:
            actions.sharing.cancel(item)
        case .retryUpload:
            guard actions.sharing.canRetry(item) else { return }
            actions.sharing.retry(item)
        case .copyLink:
            guard actions.sharing.hasLink(item) else { return }
            actions.sharing.copyLink(item)
            if actions.preferences().closesAfterAction { dismissAfterAction(item.id) }
            if keyed { endKeyboard() }
        case .deleteFromStorage:
            actions.sharing.deleteFromStorage(item)
        case .quickLook:
            toggleQuickLook(of: item)
        case .picture(let change):
            // Asked again: a key arrives without a menu having been read.
            guard actions.pictureChangeOffer(item).availability == .available else { return NSSound.beep() }
            actions.changePicture(item, change)
        case .moveToTrash:
            trash(item)
        case .undoTrash:
            // Only a card waiting to go comes back (above); ⌘Z, which brings back the last one, never reaches here.
            break
        case .releaseKeyboard:
            endKeyboard()
        case .close:
            dismiss(item.id)
            if keyed { endKeyboard() }
        case .saveAll:
            if keyed { endKeyboard() }
            saveAll()
        case .closeAll:
            dismissAll()
            endKeyboard()
        case .selectOlder, .selectNewer:
            let previewing = stack?.quickLook.isShowing == true
            if let next = move(by: command == .selectOlder ? -1 : 1, previewing: previewing), previewing {
                stack?.quickLook.replace(with: next.fileURL)
            }
        }
    }

    /// The Copy Text reading going on each card: asked again, the newer one is the one the card waits for.
    private var readingText: [UUID: UUID] = [:]

    /// Copy Text: the screenshot's text goes to the clipboard and the card says how much, or that it held none, and
    /// stays, held from closing by itself while it is read. A reading overtaken by a newer copy says nothing.
    private func copyText(_ item: QuickAccessItem) {
        guard item.kind == .screenshot else { return }
        let reading = UUID()
        readingText[item.id] = reading
        hold(.reading, for: item.id, if: true)
        Task {
            let copy = await actions.copyText(item)
            guard readingText[item.id] == reading else { return }
            readingText[item.id] = nil
            hold(.reading, for: item.id, if: false)
            guard self.item(item.id) != nil, !isTrashing(item.id) else { return }
            stack?.showTextCopy(copy, on: item.id)
        }
    }

    private func toggleQuickLook(of item: QuickAccessItem) {
        guard let stack else { return }
        if stack.quickLook.isShowing {
            stack.quickLook.close()
            return
        }
        guard actions.canPreview(item) else { return }
        _ = beginStackQuickLookFocusReturn(for: item.id)
        focus(on: item.id)
        stack.quickLook.show(item.fileURL)
    }

    @discardableResult
    func beginStackQuickLookFocusReturn(for id: UUID) -> Bool {
        guard liveItems.contains(where: { $0.id == id }) else { return false }
        quickLookFocusReturn = StackQuickLookReturn(token: UUID(), originID: id)
        return true
    }

    private func refreshPreview() {
        guard let selectedID, let item = item(selectedID), stack?.quickLook.isShowing == true else { return }
        guard actions.canPreview(item) else { stack?.quickLook.close(); return }
        stack?.quickLook.replace(with: item.fileURL)
    }
}

extension CardUpload {
    /// Whether a card shows this upload and is kept from closing: one going, or one that failed and offers Retry.
    public var holdsCard: Bool {
        switch self {
        case .uploading, .failed: true
        case .finished: false
        }
    }
}

/// A transparent floating panel that never takes focus from the app being worked in. The cards draw
/// their own shadows. It takes the keys only when asked to (a click on a card, or the shortcut), and then
/// without bringing the app forward.
final class QuickAccessPanel: NSPanel {
    /// Whether the panel may become key: set when a card is clicked or the keyboard is asked for, and taken
    /// away when the keys go back.
    var allowsKey = false
    /// The panel gave up the keys.
    var onResignKey: (() -> Void)?
    /// Whether completing an action (drag-out, share) closes the card automatically.
    var closesAfterAction: () -> Bool = { true }
    /// Live screenshot cards currently in the stack, for multi-card Collage/PDF actions.
    var screenshotCardCount: () -> Int = { 0 }
    var onCombineAllIntoCollage: (() -> Void)?
    var onExportAllAsPDF: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        PinnedWindow.configure(self)
        hasShadow = false
        // A step above pins, which share the floating level: a card that comes and goes stays on top.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        // The buttons' names show while the app in front is another's, as it nearly always is.
        allowsToolTipsWhenApplicationIsInactive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}
