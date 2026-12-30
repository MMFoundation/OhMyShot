import AppKit
import Foundation
import OMSCore
import OMSDesign
import QuartzCore

/// One capture: the picture with rounded corners and a soft shadow; on hover, buttons to copy or save
/// it, close it, or reach the rest of its actions.
final class CaptureCardView: NSView, NSDraggingSource, NSMenuDelegate, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    /// Visual state of the zero-wakeup circular countdown progress ring around the top-left Close button.
    enum CountdownDisplay: Equatable {
        case running(remaining: TimeInterval, interval: TimeInterval, startFraction: CGFloat?)
        case paused(fraction: CGFloat, interval: TimeInterval)
    }

    private var sharingPicker: NSSharingServicePicker?
    private var sharingService: NSSharingService?
    /// What its buttons, its menu, VoiceOver, a double-click, or a swipe asked of the capture: Undo on a card
    /// waiting to go to the Trash too. Share, Send by Email, and Copy Error are the card's own, as they need the card
    /// (a sheet beside it) or only its upload.
    var onCommand: ((CardCommand) -> Void)?
    /// Optional direct Translate entry for screenshot cards.
    var onTranslate: (() -> Void)?
    var hasTranslate: (() -> Bool)?
    /// The file a drag, Share, or Send by Email hands over: the capture's own, or a copy in the format Settings choose;
    /// nil when that copy could not be made, which the card then shows, and nothing goes. Left out, the capture's own.
    var fileToHandOver: (() -> URL?)?
    var fileForDrag: (() -> URL?)?
    var uploadMenu: () -> UploadMenu = { .hidden }
    var hasLink: () -> Bool = { false }
    var canRetry: () -> Bool = { true }
    private(set) var displaysSavedCopy = false
    var offersCurrentVersion: () -> Bool = { false }
    var canDeleteFromStorage: () -> Bool = { false }
    var pictureOffer: () -> PictureChangeOffer = { .unsupported }
    var cardCount: () -> Int = { 1 }
    /// A recovery card must remain available after a drag or share until its draft is resolved.
    var closesAfterAction: (() -> Bool)?
    /// Checked both when deciding between file and card and when the pointer is released.
    var allowsToss: () -> Bool = { true }
    /// The card is kept from closing, or let go (see `CardCountdown.Hold`).
    var onHold: ((CardCountdown.Hold, Bool) -> Void)?
    /// The card was clicked: the keyboard goes to it.
    var onFocus: (() -> Void)?
    /// The pointer actively crossed into or out of the card (`mouseEntered`/`mouseExited`).
    var onPointerHover: ((Bool) -> Void)?
    var onPhotoHover: (() -> Void)?

    /// What a press on the card that is not a click or a drag of its file does, as it goes: resizing every card from
    /// the card's inner edge, or (with Option) moving the whole stack. Each phase carries the pointer on screen.
    enum GesturePhase: Equatable {
        case began(CGPoint)
        case changed(CGPoint)
        case ended(CGPoint)
    }

    private enum Gesture {
        case resize
        case move
    }

    /// Dragging the card's inner edge resizes the cards; nil leaves the edge to clicks and drags like the rest.
    var onResize: ((GesturePhase) -> Void)?
    /// Dragging the card with Option held moves the stack; nil leaves Option-drags to drag the file.
    var onMoveStack: ((GesturePhase) -> Void)?
    private var gesture: Gesture?
    private var showsResizeCursor = false

    /// How wide the strip along the card's inner edge (the side away from the screen's edge) is where a press resizes
    /// the cards. It stays clear of the side buttons, which stand `CardControlLayout.inset` in.
    static let resizeGrip: CGFloat = 6

    /// Copy and Save side by side fit a card narrower than Medium only as the smaller capsules.
    static func pillWidth(for size: QuickAccessSize) -> CGFloat {
        size.cardWidth < QuickAccessSize.medium.cardWidth - 10 ? 96 : 112
    }

    /// How large the card is; its Copy and Save capsules narrow with it.
    var size: QuickAccessSize {
        didSet {
            guard size != oldValue else { return }
            for button in [copyButton, saveButton, undoButton] { button.pillWidth = Self.pillWidth(for: size) }
            needsLayout = true
        }
    }

    /// Whether Delete erases the capture at once rather than moving it to the Trash (Settings › General › Deleting):
    /// the side button, its menu item, and the notice while Undo waits say which.
    var deletesImmediately = false {
        didSet {
            guard deletesImmediately != oldValue else { return }
            updateDeletionLabel()
            trashButton.symbolName = deletion.symbol
            needsLayout = true
            if isTrashing { noticeBadge.show(deletion.done(including: pendingCopyName), symbol: deletion.symbol) }
            updateAccessibility()
        }
    }

    private var deletion: CaptureDeletionWording { CaptureDeletionWording(immediately: deletesImmediately) }

    private var deletionTitle: String {
        guard item.validatedOwnSavedURL != nil else { return deletion.action }
        return deletesImmediately
            ? String(localized: "Delete Capture and Saved Copy", bundle: .module)
            : String(localized: "Move Capture and Saved Copy to Trash", bundle: .module)
    }

    private func updateDeletionLabel() {
        trashButton.title = deletionTitle
        trashButton.toolTip = item.validatedOwnSavedURL.map {
            String(localized: "This also removes “\($0.lastPathComponent)”.", bundle: .module)
        }
        trashButton.setAccessibilityHelp(trashButton.toolTip)
        trashButton.setAccessibilityLabel(deletion.action(including: item.validatedOwnSavedURL?.lastPathComponent))
    }

    /// Which buttons the card shows, and in what order (Settings › Quick Access › Customize Buttons…): Copy and Save in
    /// its middle, the rest down its sides.
    var buttons = ItemLayout() {
        didSet {
            guard buttons != oldValue, spots == nil else { return }
            arrangeCapsules()
            updateExtras()
        }
    }

    /// Where each button was put (Settings › Quick Access › Customize Buttons…); nil while the card lays `buttons` out
    /// itself. A tool in a middle spot is a capsule, and on an edge a round button.
    var spots: CardSpots? {
        didSet {
            guard spots != oldValue else { return }
            if spots == nil { restoreAutomaticButtons() }
            updateExtras()
            let shown = isHovering ? hoverControls : []
            for control in allHoverControls {
                control.isHidden = !shown.contains { $0 === control }
                control.alphaValue = control.isHidden ? 0 : 1
            }
            needsLayout = true
        }
    }

    /// Whether the card has the keyboard: ringed, and its keys answered.
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            selectionRing.isHidden = !isSelected
            setAccessibilitySelected(isSelected)
            // Driven from the keyboard, the card may never be hovered: its codes are looked for as it takes the keys.
            if isSelected {
                refreshOutputState()
                startLookingForCodes()
            }
        }
    }

    /// The capture's upload, shown in the capsule at the top. A finished one goes again after a moment; the
    /// menu keeps Copy Link.
    var upload: CardUpload? {
        didSet {
            guard upload != oldValue else { return }
            if case .failed? = upload { uploadBadge.canRetry = canRetry() }
            uploadBadge.show(upload)
            needsLayout = true
            updateAccessibility()
            if isHovering { updateExtras() }
            finishedReset?.cancel()
            guard case .finished? = upload else { return }
            finishedReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, case .finished? = upload else { return }
                uploadBadge.show(nil)
                needsLayout = true
            }
        }
    }

    /// Moved to the Trash and waiting to go, which `QuickAccessController` holds off for a few seconds: the picture is
    /// shaded under "Moved to Trash" and an Undo capsule, and the card does nothing else.
    private var pendingCopyName: String?

    func updatePendingCopyName(_ name: String?) {
        guard isTrashing, pendingCopyName != name else { return }
        pendingCopyName = name
        noticeBadge.show(deletion.done(including: name), symbol: deletion.symbol)
        updateAccessibility()
    }

    var isTrashing = false {
        didSet {
            guard isTrashing != oldValue else { return }
            pendingCopyName = isTrashing ? item.validatedOwnSavedURL?.lastPathComponent : nil
            if isTrashing {
                cancelCardMotion()
                setCountdownDisplay(nil)
                setHovering(false)
                noticeReset?.cancel()
                noticeBadge.show(deletion.done(including: pendingCopyName), symbol: deletion.symbol)
            } else {
                // Undo and History restore make the deletion notice invalid immediately. A pending
                // Copy Text may still be holding the card and will provide its own result later.
                noticeBadge.hide(animated: false)
                showRestingNotice()
            }
            undoButton.isHidden = !isTrashing
            for badge in [savedBadge, durationBadge, uploadBadge] as [NSView] { badge.alphaValue = isTrashing ? 0 : 1 }
            CATransaction.begin()
            CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            hoverShade.opacity = isTrashing ? 1 : 0
            CATransaction.commit()
            updateAccessibility()
            needsLayout = true
        }
    }

    /// Why a copy of the capture could not be saved, while that stands: said in the notice badge (unless the pointer is
    /// over the card or it waits to go to the Trash), with the system's account of it as the Save button's tooltip, in
    /// the card's VoiceOver value, and out loud when it comes.
    var failure: ExportFailure? {
        didSet {
            guard failure != oldValue else { return }
            showRestingNotice()
            updateSavedState()
            updateAccessibility()
            if let failure, window != nil { VoiceOver.announce(failure.summary, from: self) }
        }
    }

    var item: QuickAccessItem {
        didSet {
            if item.thumbnail !== oldValue.thumbnail || item.fileURL != oldValue.fileURL || item.kind != oldValue.kind {
                picture.contents = CardPicture.shownPart(of: item.thumbnail)
                codeLookup?.cancel()
                codeLookup = nil
                foundCodes = []
                if isHovering || isSelected { startLookingForCodes() }
            }
            updateSavedState()
            updateDuration()
            if item.recordingSizeReport != oldValue.recordingSizeReport {
                showRestingNotice()
            }
            updateAccessibility()
            if isHovering { updateExtras() }
        }
    }

    private let picture = CALayer()
    private let hoverShade = CALayer()
    /// The ring of a card that has the keyboard, like a pin's.
    private let selectionRing = CALayer()
    /// A subtle progress ring around the top-left Close button while the card counts down to close by itself, over a
    /// soft dark line so it reads on a light picture as the selection's white edge does.
    private let countdownRing = CAShapeLayer()
    private let countdownOutline = CAShapeLayer()
    let actions = NSStackView()
    let copyButton = CardButton(style: .pill, title: String(localized: "Copy", bundle: .module), symbolName: "doc.on.doc")
    let saveButton = CardButton(style: .pill, title: String(localized: "Save", bundle: .module), symbolName: "square.and.arrow.down")
    private let closeButton = CardButton(style: .round, title: String(localized: "Close", bundle: .module), symbolName: "xmark")
    private let moreButton = CardButton(style: .round, title: String(localized: "More", bundle: .module), symbolName: "ellipsis")
    // The small buttons down the card's sides, which `CardControlLayout` places.
    private let annotateButton = CardButton(style: .round, title: String(localized: "Annotate", bundle: .module), symbolName: "pencil.and.scribble")
    private let pinButton = CardButton(style: .round, title: String(localized: "Pin to Screen", bundle: .module), symbolName: "pin")
    private let uploadButton = CardButton(style: .round, title: String(localized: "Upload", bundle: .module), symbolName: "icloud.and.arrow.up")
    private let recognizeButton = CardButton(style: .round, title: String(localized: "Recognize Text", bundle: .module), symbolName: "text.viewfinder")
    private let trashButton = CardButton(style: .round, title: String(localized: "Move to Trash", bundle: .module), symbolName: "trash")
    private let airDropButton = CardButton(style: .round, title: String(localized: "AirDrop", bundle: .module), symbolName: "dot.radiowaves.up.forward")
    private let shareButton = CardButton(style: .round, title: String(localized: "Share…", bundle: .module), symbolName: "square.and.arrow.up")
    // Only where Settings put them (`spots`).
    private let saveAsButton = CardButton(style: .round, title: CardSpots.Tool.saveAs.title(), symbolName: CardSpots.Tool.saveAs.symbol())
    private let copyTextButton = CardButton(style: .round, title: CardSpots.Tool.copyText.title(), symbolName: CardSpots.Tool.copyText.symbol())
    private let quickLookButton = CardButton(style: .round, title: CardSpots.Tool.quickLook.title(), symbolName: CardSpots.Tool.quickLook.symbol())
    private let openButton = CardButton(style: .round, title: CardSpots.Tool.open.title(), symbolName: CardSpots.Tool.open.symbol())
    private let printButton = CardButton(style: .round, title: CardSpots.Tool.print.title(), symbolName: CardSpots.Tool.print.symbol())
    /// The tools this capture has, by the spot each was put in.
    private var spotTools: [CardSpots.Spot: CardSpots.Tool] = [:]
    /// "Copied" over a card copied while the pointer is elsewhere, "Moved to Trash" over one waiting to go, or why a
    /// copy of it could not be saved.
    private let noticeBadge = CardNoticeBadge()
    /// Brings back a card moved to the Trash, while it waits to go.
    private let undoButton = CardButton(style: .pill, title: String(localized: "Undo", bundle: .module), symbolName: "arrow.uturn.backward")
    private var noticeReset: Task<Void, Never>?
    /// The side buttons this capture has, in the order they take places, those away for now among them.
    private var arrangement: [CardControlLayout.Extra] = []
    /// The side buttons this capture has now, each with what it is.
    private var wantedExtras: [(CardButton, CardControlLayout.Extra)] = []
    /// Side buttons that are away for now but keep their places, so the columns spread the same.
    private var heldExtras: [CardControlLayout.Extra] = []
    private var isHovering = false
    private var isDeparting = false
    private let savedBadge = NSImageView()
    /// A recording's length and a play mark, in a small capsule in the corner.
    private let durationBadge = DurationBadge()
    private let uploadBadge = CardUploadBadge()
    private let displayOptions = DisplayOptionsObserver()
    private var finishedReset: Task<Void, Never>?
    /// The swipe going on, from when this card saw the fingers land.
    private var swipe: CardSwipe?
    /// Shared with the other cards in the stack, so a swipe stays on the card it began on.
    weak var swipeLatch: CardSwipeLatch?
    var slidesFromLeft = true {
        didSet { if slidesFromLeft != oldValue { cancelCardMotion() } }
    }
    private(set) var swipeTranslation: CGFloat = 0
    private var grab: CardGrab?
    private var draggingFile = false
    /// How fast the card was going toward its edge when let go to close.
    private var tossSpeed: CGFloat?
    private static let swipeMotion = "swipe"
    private static let shadowMotion = "swipe.shadow"
    private(set) var countdownDisplay: CountdownDisplay?
    var isCountdownRingVisible: Bool { !countdownRing.isHidden && countdownRing.opacity > 0 }
    var isCountdownRingPaused: Bool {
        if case .paused = countdownDisplay { return true }
        return false
    }
    var countdownRingFraction: CGFloat { countdownRing.strokeEnd }
    private var copiedReset: Task<Void, Never>?
    private var hoverGeneration = 0
    /// The QR codes and barcodes in the picture, which the menu offers to open or copy: a code's chips over the
    /// selection went with the overlay, and this is where the capture went. Looked for once, the first time the pointer
    /// rests on the card (a menu comes after that), so a card nobody touches never decodes its picture.
    private(set) var foundCodes: [FoundCode] = []
    var findCodes: ((QuickAccessItem) async -> [FoundCode])?
    private var codeLookup: Task<Void, Never>?

    /// Scan once per picture. Edits replace the old thumbnail with a blank until the new one is ready.
    private func startLookingForCodes() {
        guard codeLookup == nil, let findCodes, item.kind == .screenshot,
              item.thumbnail !== QuickAccessController.hiddenThumbnail else { return }
        codeLookup = Task { [weak self, item] in
            guard !Task.isCancelled else { return }
            let codes = await findCodes(item)
            guard !Task.isCancelled else { return }
            self?.foundCodes = codes
        }
    }

    init(item: QuickAccessItem, size: QuickAccessSize) {
        self.item = item
        self.size = size
        super.init(frame: .zero)
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = false
        layer.shadowColor = .black
        layer.shadowOpacity = Theme.Shadow.opacity
        layer.shadowRadius = Theme.Shadow.radius
        // The view is flipped, so a positive offset falls downward.
        layer.shadowOffset = CGSize(width: 0, height: Theme.Shadow.drop)

        picture.contents = CardPicture.shownPart(of: item.thumbnail)
        picture.contentsGravity = .resizeAspect
        picture.cornerRadius = Theme.Radius.card
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        hoverShade.backgroundColor = CGColor(gray: 0, alpha: 0.22)
        hoverShade.cornerRadius = Theme.Radius.card
        hoverShade.cornerCurve = .continuous
        hoverShade.opacity = 0
        selectionRing.borderWidth = 1.5
        selectionRing.cornerRadius = Theme.Radius.card
        selectionRing.cornerCurve = .continuous
        selectionRing.isHidden = true
        layer.addSublayer(picture)
        layer.addSublayer(hoverShade)
        layer.addSublayer(selectionRing)
        countdownOutline.fillColor = nil
        countdownOutline.strokeColor = CGColor(gray: 0, alpha: Theme.Overlay.outlineOpacity)
        countdownOutline.lineWidth = 2.5
        countdownOutline.lineCap = .round
        countdownRing.fillColor = nil
        countdownRing.strokeColor = CGColor(gray: 1, alpha: 0.85)
        countdownRing.lineWidth = 1.5
        countdownRing.lineCap = .round
        for line in [countdownOutline, countdownRing] {
            line.isHidden = true
            line.zPosition = 2
            layer.addSublayer(line)
        }
        for button in [copyButton, saveButton, undoButton] { button.pillWidth = Self.pillWidth(for: size) }

        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        actions.orientation = .vertical
        actions.spacing = 8
        actions.addArrangedSubview(copyButton)
        actions.addArrangedSubview(saveButton)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        moreButton.target = self
        moreButton.action = #selector(moreClicked(_:))
        connectSideButtons()
        // The buttons stand in columns down the card's sides: each names itself beside it, into the card, never over
        // the button below. The side buttons' columns are laid out with them.
        closeButton.hoverTagEdge = .maxX
        moreButton.hoverTagEdge = .minX
        // Copy and Save start in `actions`.
        for view in [actions] + cardButtons.filter({ $0.superview !== actions }) {
            view.isHidden = true
            view.alphaValue = 0
            addSubview(view)
        }
        savedBadge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: String(localized: "Saved", bundle: .module))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [.white, .systemGreen])))
        updateSavedState()
        addSubview(savedBadge)
        addSubview(durationBadge)
        addSubview(uploadBadge)
        addSubview(noticeBadge)
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        undoButton.isHidden = true
        addSubview(undoButton)
        uploadBadge.onAction = { [weak self] in
            guard let self else { return }
            if case .failed? = upload {
                guard canRetry() else { refreshOutputState(); return }
                onCommand?(.retryUpload)
            } else { onCommand?(.cancelUpload) }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateDuration()
        showRestingNotice()
        updateAccessibility()
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The picture keeps its proportions within sensible bounds; extreme shapes are letterboxed.
    static func preferredHeight(for item: QuickAccessItem, size: QuickAccessSize = .medium) -> CGFloat {
        size.cardHeight(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight)
    }

    /// Every control that shows while the pointer is over the card.
    private var allHoverControls: [NSView] {
        // Those in `actions` show and hide with it.
        [actions] + cardButtons.filter { $0.superview === self }
    }

    private lazy var buttonsByTool: [CardSpots.Tool: CardButton] = [
        .close: closeButton, .more: moreButton, .copy: copyButton, .save: saveButton,
        .annotate: annotateButton, .pin: pinButton, .upload: uploadButton, .recognizeText: recognizeButton,
        .trash: trashButton, .airDrop: airDropButton, .share: shareButton, .saveAs: saveAsButton,
        .copyText: copyTextButton, .quickLook: quickLookButton, .open: openButton, .print: printButton,
    ]

    private var cardButtons: [CardButton] {
        CardSpots.Tool.allCases.compactMap { buttonsByTool[$0] }
    }

    private func sideButton(for extra: CardControlLayout.Extra) -> CardButton {
        switch extra {
        case .annotate: annotateButton
        case .pin: pinButton
        case .upload: uploadButton
        case .recognizeText: recognizeButton
        case .trash: trashButton
        case .airDrop: airDropButton
        case .share: shareButton
        }
    }

    /// Points each side button at what it does on the card.
    private func connectSideButtons() {
        for (button, action) in [
            (annotateButton, #selector(annotateClicked)), (pinButton, #selector(pinClicked)), (uploadButton, #selector(uploadClicked)),
            (recognizeButton, #selector(recognizeTextClicked)), (trashButton, #selector(trashClicked)),
            (airDropButton, #selector(airDropClicked)), (shareButton, #selector(shareClicked)),
            (saveAsButton, #selector(saveAsClicked)), (copyTextButton, #selector(copyTextClicked)),
            (quickLookButton, #selector(quickLookClicked)), (openButton, #selector(openClicked)), (printButton, #selector(printClicked)),
        ] {
            button.target = self
            button.action = action
        }
    }

    /// The controls that show now: the capsules and corner buttons, and the side buttons that have room.
    private var hoverControls: [NSView] {
        guard spots != nil else { return [actions, closeButton, moreButton] + extraPlacements().map(\.button) }
        return [actions] + spotPlacements().filter { !CardSpots.Spot.middle.contains($0.spot) }.map(\.button)
    }

    private var holdsUploadPlace: Bool {
        switch upload {
        case .uploading?, .failed?: true
        default: false
        }
    }

    private var buttonScale: CGFloat { spots?.buttonSize.scale ?? 1 }

    /// The buttons that show now where Settings put them: those with room, but Upload while the badge at the top has it,
    /// and one the badge would cover.
    private typealias SpotPlacement = (spot: CardSpots.Spot, tool: CardSpots.Tool, button: CardButton, frame: CGRect)

    private func spotPlacements() -> [SpotPlacement] {
        let frames = CardSpotLayout.frames(in: bounds.size, occupied: Set(spotTools.keys), pillWidth: Self.pillWidth(for: size), scale: buttonScale)
        return CardSpots.Spot.allCases.compactMap { spot in
            guard let tool = spotTools[spot], let button = buttonsByTool[tool], let frame = frames[spot],
                  !(tool == .upload && holdsUploadPlace),
                  uploadBadge.isHidden || !frame.intersects(uploadBadge.frame) else { return nil }
            return (spot, tool, button, frame)
        }
    }

    /// Puts each button where Settings did: the middle ones as capsules in `actions`, the rest round on the card.
    private func arrangeSpots() {
        let placed = spotPlacements()
        let pills = placed.filter { CardSpots.Spot.middle.contains($0.spot) }
        arrangePills(pills)
        for button in cardButtons where button.superview !== actions {
            arrangeRoundButton(button, placement: placed.first { $0.button === button })
        }
    }

    private func arrangePills(_ pills: [SpotPlacement]) {
        setCapsules(pills.map(\.button))
        for pill in pills {
            pill.button.style = .pill
            pill.button.scale = buttonScale
            pill.button.shortTitle = pill.tool.pillTitle(deletesImmediately: deletesImmediately)
            pill.button.pillWidth = pill.frame.width
            pill.button.pillHeight = pill.frame.height
            pill.button.isHidden = false
            pill.button.alphaValue = 1
        }
        if let first = pills.first?.frame, let last = pills.last?.frame {
            if pills.count > 1 { actions.spacing = pills[1].frame.minY - first.maxY }
            actions.frame = first.union(last)
        } else {
            actions.frame = .zero
        }
    }

    private func setCapsules(_ capsules: [NSView]) {
        guard actions.arrangedSubviews != capsules else { return }
        for view in actions.arrangedSubviews {
            actions.removeArrangedSubview(view)
            if !capsules.contains(view) { returnToCard(view) }
        }
        for view in capsules { actions.addArrangedSubview(view) }
    }

    private func arrangeRoundButton(_ button: CardButton, placement: SpotPlacement?) {
        if button.superview !== self { returnToCard(button) }
        button.style = .round
        button.scale = buttonScale
        button.isLight = spots?.hasLightButtons ?? false
        button.isSolid = spots?.hasSolidButtons ?? false
        button.shortTitle = nil
        guard let placement else {
            button.isHidden = true
            return
        }
        button.hoverTagEdge = switch placement.spot {
        case .topCenter: .minY
        case .bottomCenter: .maxY
        default: CardSpots.Spot.leading.contains(placement.spot) ? .maxX : .minX
        }
        button.frame = placement.frame
        showIfHovering(button)
    }

    private func showIfHovering(_ button: CardButton) {
        guard isHovering, button.isHidden else { return }
        button.alphaValue = 1
        button.isHidden = false
    }

    /// A button taken out of `actions`, hidden until it is placed, under the card's badges.
    private func returnToCard(_ view: NSView) {
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.isHidden = true
        view.alphaValue = 0
        addSubview(view, positioned: .below, relativeTo: savedBadge)
    }

    /// Every button back to where it stands while nothing was put anywhere.
    private func restoreAutomaticButtons() {
        for button in cardButtons {
            let isCapsule = button === copyButton || button === saveButton
            if !isCapsule, button.superview === actions {
                actions.removeArrangedSubview(button)
                returnToCard(button)
            }
            button.style = isCapsule ? .pill : .round
            button.scale = 1
            button.isLight = false
            button.isSolid = false
            button.shortTitle = nil
        }
        for button in [copyButton, saveButton] {
            // An edge button can be fully faded out. Capsules take opacity from their stack.
            button.alphaValue = 1
            button.pillWidth = Self.pillWidth(for: size)
        }
        closeButton.hoverTagEdge = .maxX
        moreButton.hoverTagEdge = .minX
        arrangeCapsules()
        updateDurationVisibility()
    }

    /// A button put where a recording's length stands covers it while the pointer is over the card.
    private func updateDurationVisibility() {
        let covered = spots != nil && isHovering
            && spotPlacements().contains { $0.frame.intersects(durationBadge.frame) }
        durationBadge.alphaValue = isTrashing || covered ? 0 : 1
    }

    /// Which side buttons this capture has, in the order they take places: of the editor, Pin, Upload when there is a
    /// destination, Recognize Text, Move to Trash, AirDrop, and Share…, those Settings choose (`buttons`), in their order.
    /// A recording has no Pin or Recognize Text. Upload is away while an upload goes on or waits on Retry (the badge has
    /// those).
    private func updateExtras() {
        annotateButton.title = item.openTitle
        annotateButton.symbolName = item.openSymbolName
        if let spots {
            let uploads = uploadMenu().hasDefault
            spotTools = spots.tools.filter { $0.value.applies(onRecording: item.kind == .recording, uploads: uploads) }
            arrangeSpots()
            needsLayout = true
            return
        }
        for button in [saveAsButton, copyTextButton, quickLookButton, openButton, printButton] { button.isHidden = true }
        let available = CardControlLayout.available(onRecording: item.kind == .recording, uploads: uploadMenu().hasDefault)
        arrangement = CardControlLayout.arrangement(of: available, in: buttons)
        // Upload keeps its place while an upload goes on or waits on Retry, so the column doesn't close up under the pointer.
        heldExtras = switch upload {
        case .uploading?, .failed?: arrangement.filter { $0 == .upload }
        default: []
        }
        wantedExtras = arrangement.filter { !heldExtras.contains($0) }.map { (sideButton(for: $0), $0) }
        needsLayout = true
    }

    /// The side buttons that have a place at the card's height, with their places, which are fixed by the buttons the
    /// capture has (`CardControlLayout.place(of:onRecording:arrangement:)`), so a button that comes or goes moves no other.
    private func extraPlacements() -> [(button: CardButton, slot: CardControlLayout.Slot)] {
        let recording = item.kind == .recording
        let slots = CardControlLayout.slots(
            for: wantedExtras.map(\.1), onRecording: recording, height: bounds.height, leadingReserve: recording ? 24 : 0,
            arrangement: arrangement
        )
        return zip(wantedExtras, slots).compactMap { wanted, slot in slot.map { (wanted.0, $0) } }
    }

    /// Puts Copy and Save in the middle of the card as Settings choose (`buttons`): in their order, one left out away.
    private func arrangeCapsules() {
        let shown = CardControlLayout.capsules(in: buttons).map { $0 == .copy ? copyButton : saveButton }
        let order = shown + [copyButton, saveButton].filter { button in !shown.contains { $0 === button } }
        for button in [copyButton, saveButton] { button.isHidden = !shown.contains { $0 === button } }
        guard actions.arrangedSubviews != order else { return }
        for view in actions.arrangedSubviews { actions.removeArrangedSubview(view) }
        for button in order { actions.addArrangedSubview(button) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        hoverShade.frame = bounds
        selectionRing.frame = bounds
        layer?.shadowPath = .continuousRoundedRect(bounds, radius: Theme.Radius.card)
        CATransaction.commit()
        // Between the corner buttons, level with them.
        uploadBadge.widest = max(bounds.width - 20 - 2 * (CardControlLayout.buttonSize * buttonScale).rounded(), 0)
        let upload = uploadBadge.fittingSize
        uploadBadge.frame = CGRect(x: ((bounds.width - upload.width) / 2).rounded(), y: 8, width: upload.width, height: upload.height)
        if spots == nil {
            layoutAutomaticButtons()
        } else {
            arrangeSpots()
        }
        layoutCountdownRing()
        savedBadge.frame = CGRect(x: bounds.width - 26, y: bounds.height - 26, width: 18, height: 18)
        let badge = durationBadge.fittingSize
        durationBadge.frame = CGRect(x: 8, y: bounds.height - 8 - badge.height, width: badge.width, height: badge.height)
        updateDurationVisibility()
        // Centered, and over a card waiting to go, above its Undo capsule.
        noticeBadge.widest = max(bounds.width - 16, 0)
        let notice = noticeBadge.fittingSize
        let undo = undoButton.intrinsicContentSize
        let group = isTrashing ? notice.height + 8 + undo.height : notice.height
        let top = ((bounds.height - group) / 2).rounded()
        noticeBadge.frame = CGRect(x: ((bounds.width - notice.width) / 2).rounded(), y: top, width: notice.width, height: notice.height)
        undoButton.frame = CGRect(x: ((bounds.width - undo.width) / 2).rounded(), y: top + notice.height + 8, width: undo.width, height: undo.height)
    }

    private func layoutAutomaticButtons() {
        let compactActions = bounds.height > 0 && bounds.height < 124
        let desiredPillHeight: CGFloat = compactActions ? 26 : 30
        let desiredSpacing: CGFloat = compactActions ? 4 : 8
        copyButton.pillHeight = desiredPillHeight
        saveButton.pillHeight = desiredPillHeight
        if actions.spacing != desiredSpacing {
            actions.spacing = desiredSpacing
        }
        let actionsSize = actions.fittingSize
        actions.frame = CGRect(x: (bounds.width - actionsSize.width) / 2, y: (bounds.height - actionsSize.height) / 2, width: actionsSize.width, height: actionsSize.height)
        closeButton.frame = CGRect(x: 8, y: 8, width: 24, height: 24)
        moreButton.frame = CGRect(x: bounds.width - 32, y: 8, width: 24, height: 24)
        let placed = extraPlacements()
        let recording = item.kind == .recording
        let extras = wantedExtras.map(\.1) + heldExtras
        let spacing = { (side: CardControlLayout.Side) in
            CardControlLayout.spacing(
                on: side, for: extras, onRecording: recording, height: self.bounds.height,
                reserve: side == .leading && recording ? 24 : 0, arrangement: self.arrangement
            )
        }
        let spacings = [CardControlLayout.Side.leading: spacing(.leading), .trailing: spacing(.trailing)]
        for button in CardControlLayout.Extra.allCases.map(sideButton(for:)) where !placed.contains(where: { $0.button === button }) {
            button.isHidden = true
        }
        for (button, slot) in placed {
            button.hoverTagEdge = slot.side == .leading ? .maxX : .minX
            button.frame = CGRect(
                x: CardControlLayout.left(of: slot, width: bounds.width), y: CardControlLayout.top(of: slot, spacing: spacings[slot.side] ?? CardControlLayout.gap),
                width: CardControlLayout.buttonSize, height: CardControlLayout.buttonSize
            )
            // One that has come while the pointer is over the card (an upload ended) shows at once.
            showIfHovering(button)
        }
    }

    /// The ring goes around Close wherever it is a round button, and nowhere else.
    private func layoutCountdownRing() {
        var close: CGRect? = CGRect(x: 8, y: 8, width: 24, height: 24)
        if spots != nil {
            close = spotPlacements().first { $0.tool == .close && !CardSpots.Spot.middle.contains($0.spot) }?.frame
        }
        // The ring starts at twelve o'clock and runs clockwise, as the upload's and the Self-Timer's do (the view is
        // flipped, so a growing angle turns clockwise); as the time runs out it shrinks back to twelve.
        let ringPath = CGMutablePath()
        let middle = (close?.width ?? 24) / 2 + 1
        ringPath.addArc(center: CGPoint(x: middle, y: middle), radius: middle - 1, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for line in [countdownOutline, countdownRing] {
            line.opacity = close == nil ? 0 : 1
            line.frame = close?.insetBy(dx: -1, dy: -1) ?? .zero
            line.path = ringPath
        }
        CATransaction.commit()
    }

    /// A recording shows its length in the bottom-left corner, after a play mark, "Studio" for a Studio recording, "GIF" for
    /// a GIF, or a waveform for sound alone.
    private func updateDuration() {
        guard item.kind == .recording, let duration = item.duration else {
            durationBadge.isHidden = true
            return
        }
        let isGIF = item.media == .gif
        durationBadge.isGIF = isGIF
        durationBadge.isAudio = item.media == .audio
        durationBadge.isStudio = !isGIF && item.hasStudioProject
        durationBadge.text = Self.durationTitle(for: item) ?? Self.format(duration)
        durationBadge.isHidden = false
        needsLayout = true
    }

    /// What a recording's badge reads: its length, after "Studio" for a Studio recording or "GIF" for a GIF.
    static func durationTitle(for item: QuickAccessItem) -> String? {
        guard item.kind == .recording, let duration = item.duration else { return nil }
        if item.media == .gif { return "GIF \(format(duration))" }
        if item.hasStudioProject { return "\(CaptureMedia.studioBadgeTitle) \(format(duration))" }
        return format(duration)
    }

    /// A recording's length as cards show it: 0:42, 12:05, 1:02:09.
    static func format(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        let hours = total / 3600, minutes = total / 60 % 60, seconds = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// Increase Contrast switched while the card is up: its picture's edge and its badges take it at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayOptions.update(attached: window != nil) { [weak self] in
            guard let self else { return }
            self.applyAppearance()
            for badge in [self.noticeBadge, self.durationBadge, self.uploadBadge] as [NSView] {
                badge.viewDidChangeEffectiveAppearance()
            }
        }
    }

    isolated deinit {
        codeLookup?.cancel()
    }

    private func applyAppearance() {
        let dark = effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        picture.borderColor = Theme.PictureBorder.color(dark: dark, contrast: contrast)
        picture.borderWidth = Theme.PictureBorder.width(contrast: contrast)
        picture.backgroundColor = Theme.cgColor(.controlBackgroundColor, for: effectiveAppearance)
        selectionRing.borderColor = Theme.cgColor(.keyboardFocusIndicatorColor, for: effectiveAppearance)
    }

    /// What VoiceOver calls a capture, on its card or in the list of folded captures.
    static func spokenLabel(for item: QuickAccessItem) -> String {
        switch item.media {
        case .screenshot: String(localized: "Screenshot, \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        case .movie:
            item.hasStudioProject
                ? String(localized: "Studio recording, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
                : String(localized: "Recording, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        case .gif: String(localized: "GIF, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        case .audio: String(localized: "Audio recording, \(item.duration.map(format) ?? "")", bundle: .module)
        }
    }

    private func updateAccessibility() {
        setAccessibilityLabel(Self.spokenLabel(for: item))
        if isTrashing {
            setAccessibilityValue(deletion.done(including: pendingCopyName))
            return
        }
        let state: String? = switch upload {
        case .uploading(let fraction)?: String(localized: "Uploading, \(min(Int((fraction * 100).rounded()), 99)) percent", bundle: .module)
        case .finished(let copied)?: copied ? String(localized: "Link copied", bundle: .module) : String(localized: "Uploaded", bundle: .module)
        case .failed(let message)?: String(localized: "Upload failed. \(message)", bundle: .module)
        case nil: nil
        }
        let value = [
            item.savedURL == nil ? nil : (item.validatedSavedURL != nil
                ? String(localized: "Saved", bundle: .module)
                : String(localized: "The saved copy moved or changed.", bundle: .module)),
            failure?.summary,
            copyFailed ? String(localized: "Screenshot wasn’t copied", bundle: .module) : nil,
            item.recordingSizeReport?.summary,
            state,
        ].compactMap(\.self)
        setAccessibilityValue(value.isEmpty ? nil : value.joined(separator: ", "))
    }

    /// The card's actions for VoiceOver, made when asked: what uploading offers depends on the destinations
    /// at that moment, and with none it offers nothing.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        if isTrashing {
            return [NSAccessibilityCustomAction(name: String(localized: "Undo", bundle: .module)) { [weak self] in
                self?.onCommand?(.undoTrash)
                return true
            }]
        }
        func actions(in menu: NSMenu) -> [NSAccessibilityCustomAction] {
            menu.items.flatMap { entry -> [NSAccessibilityCustomAction] in
                guard entry.isEnabled, !entry.isHidden else { return [] }
                if let submenu = entry.submenu { return actions(in: submenu) }
                guard let selector = entry.action, !entry.isSeparatorItem else { return [] }
                let title = (entry.representedObject as? SharingEntry)?.actionTitle ?? entry.accessibilityLabel() ?? entry.title
                return [NSAccessibilityCustomAction(name: title) { [weak self] in
                    guard let self, !self.isTrashing else { return false }
                    if let request = entry.representedObject as? FileMenuAction { return performFileAction(request) }
                    return NSApplication.shared.sendAction(selector, to: self, from: entry)
                }]
            }
        }
        return actions(in: makeMenu())
    }

    private var canTranslate: Bool {
        item.kind == .screenshot && (hasTranslate?() ?? (onTranslate != nil))
    }

    private var panel: QuickAccessPanel? { window as? QuickAccessPanel }

    private var resolvedClosesAfterAction: Bool {
        closesAfterAction?() ?? panel?.closesAfterAction() ?? true
    }

    /// The changes to the picture the menu and VoiceOver offer, with their names; Scale to 1× only above one pixel
    /// per point.
    private func pictureChanges(for offer: PictureChangeOffer) -> [(String, PictureChange)] {
        var changes: [(String, PictureChange)] = [
            (String(localized: "Rotate Left", bundle: .module), .rotateLeft),
            (String(localized: "Rotate Right", bundle: .module), .rotateRight),
            (String(localized: "Flip Horizontal", bundle: .module), .flipHorizontal),
            (String(localized: "Flip Vertical", bundle: .module), .flipVertical),
        ]
        if offer.pixelsPerPoint > 1 {
            changes.append((String(localized: "Scale to 1×", bundle: .module), .scaleToOneX(pixelsPerPoint: offer.pixelsPerPoint)))
        }
        return changes
    }

    /// The card slides in from the screen edge with a short ease-out, or simply appears with Reduce
    /// Motion on.
    func slideIn(fromLeft: Bool = true) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = fromLeft ? -36 : 36
        slide.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = Theme.Motion.slide
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "slideIn")
    }

    var copyFailed = false {
        didSet {
            guard copyFailed != oldValue else { return }
            copiedReset?.cancel()
            copyButton.title = copyActionTitle
            copyButton.symbolName = "doc.on.doc"
            showRestingNotice()
            updateAccessibility()
            if copyFailed, window != nil {
                VoiceOver.announce(String(localized: "Screenshot wasn’t copied", bundle: .module), from: self)
            }
        }
    }

    private var copyActionTitle: String {
        copyFailed ? String(localized: "Copy Again", bundle: .module) : String(localized: "Copy", bundle: .module)
    }

    func showCopied() {
        copyButton.title = String(localized: "Copied", bundle: .module)
        copyButton.symbolName = "checkmark"
        // Copied from the keyboard, or the Copy Latest Capture shortcut, the capsule that says so is not showing; nor on
        // a card without Copy, where the capsules make way for the notice under the pointer.
        if !isHovering || copyButton.isHidden, !isTrashing {
            noticeBadge.show(String(localized: "Copied", bundle: .module), symbol: "checkmark.circle.fill", colors: [.white, .systemGreen])
            resetNotice(after: .seconds(1.2))
        }
        VoiceOver.announce(String(localized: "Copied", bundle: .module), from: self)
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            copyButton.title = String(localized: "Copy", bundle: .module)
            copyButton.symbolName = "doc.on.doc"
        }
    }

    /// What the notice badge says when nothing passing is shown in it: why a copy of the capture could not be saved,
    /// while that stands, in the upload badge's orange warning; else a recording's target file-size report when set;
    /// else nothing. A card under the pointer shows its controls instead, and one waiting to go to the Trash says so.
    private func showRestingNotice() {
        noticeReset?.cancel()
        noticeReset = nil
        guard !isTrashing else { return }
        if isHovering {
            noticeBadge.hide()
            bringBackCapsules()
            return
        }
        if let failure {
            noticeBadge.toolTip = failure.detail
            noticeBadge.show(failure.summary, symbol: "exclamationmark.triangle.fill", colors: [.systemOrange])
            return
        }
        if copyFailed {
            let message = String(localized: "Screenshot wasn’t copied", bundle: .module)
            noticeBadge.toolTip = message
            noticeBadge.show(message, symbol: "exclamationmark.triangle.fill", colors: [.systemOrange])
            return
        }
        if let report = item.recordingSizeReport {
            noticeBadge.toolTip = report.summary
            if report.metTarget {
                noticeBadge.show(report.badgeText, symbol: "checkmark.circle.fill", colors: [.white, .systemGreen])
            } else {
                noticeBadge.show(report.badgeText, symbol: "exclamationmark.triangle.fill", colors: [.systemOrange])
            }
            return
        }
        noticeBadge.toolTip = nil
        noticeBadge.hide()
    }

    /// Copy Text came to `copy`: "Copied 42 characters", or "No text found", in the notice over the card, which stays, and
    /// said aloud. Under the pointer the notice stands where the Copy and Save capsules are, which make way for it.
    func showTextCopy(_ copy: TextCopy) {
        guard let message = copy.message, !isTrashing else { return }
        if case .copied = copy {
            noticeBadge.show(message, symbol: "checkmark.circle.fill", colors: [.white, .systemGreen])
        } else {
            noticeBadge.show(message, symbol: "text.magnifyingglass")
        }
        VoiceOver.announce(message, from: self)
        resetNotice(after: .seconds(1.6))
    }

    private func resetNotice(after duration: Duration) {
        if isHovering { actions.isHidden = true }
        noticeReset?.cancel()
        noticeReset = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, !isTrashing else { return }
            showRestingNotice()
        }
    }

    /// The Copy and Save capsules come back where the notice was, while the pointer is still over the card.
    private func bringBackCapsules() {
        guard isHovering, actions.isHidden else { return }
        actions.alphaValue = 0
        actions.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
            actions.animator().alphaValue = 1
        }
    }

    /// What the notice over the card says while it shows.
    var notice: String? { noticeBadge.isHidden ? nil : noticeBadge.text }

    /// Check external changes only on interaction. No polling or file presenters on idle cards.
    func refreshOutputState() {
        updateSavedState()
        if case .failed? = upload { uploadBadge.canRetry = canRetry() }
        updateAccessibility()
    }

    private func updateSavedState() {
        let saved = item.validatedSavedURL != nil
        displaysSavedCopy = saved
        let stale = item.savedURL != nil && !saved
        saveButton.title = saved ? String(localized: "Saved", bundle: .module) :
            (stale ? String(localized: "Save Again", bundle: .module) : String(localized: "Save", bundle: .module))
        saveButton.symbolName = saved ? "checkmark" : "square.and.arrow.down"
        saveButton.toolTip = saved ? String(localized: "Show in Finder", bundle: .module) :
            failure?.detail ?? (stale ? String(localized: "The saved copy moved or changed.", bundle: .module) : nil)
        saveButton.setAccessibilityHelp(saveButton.toolTip)
        savedBadge.isHidden = !saved || isHovering
        updateDeletionLabel()
    }

    // MARK: Hover

    func beginDeparture() {
        // A card leaving under the pointer gives the pointer back, and a resize or move it carried ends here.
        if let gesture {
            self.gesture = nil
            report(.ended(NSEvent.mouseLocation), for: gesture)
            onHold?(.drag, false)
            showsResizeCursor = true
        }
        isDeparting = true
        cancelCardMotion()
        updateResizeCursor(at: nil)
        setHovering(false)
    }

    private var acceptsHover: Bool { !isDeparting && !isTrashing }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isDeparting ? nil : super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    /// Whether `point` (in the card) is on the strip along its inner edge that resizes the cards.
    func isOnResizeGrip(_ point: CGPoint) -> Bool {
        guard onResize != nil, acceptsHover, bounds.contains(point) else { return false }
        guard slidesFromLeft ? point.x >= bounds.maxX - Self.resizeGrip : point.x <= bounds.minX + Self.resizeGrip else { return false }
        // A button reaching the edge, such as Close or More in a corner, keeps its clicks.
        if let superview, hitTest(convert(point, to: superview)) is NSControl { return false }
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        updateResizeCursor(at: convert(event.locationInWindow, from: nil))
    }

    /// The left-and-right arrows over the inner edge, the arrow elsewhere. OhMyShot is seldom the app in front while
    /// a card is pointed at, so the pointer is changed from behind it (`BackgroundCursor`) only while it is over the edge.
    private func updateResizeCursor(at point: CGPoint?) {
        guard gesture == nil else { return }
        if let point, isOnResizeGrip(point) {
            BackgroundCursor.allow(true, for: .quickAccess)
            NSCursor.resizeLeftRight.set()
            showsResizeCursor = true
        } else if showsResizeCursor {
            NSCursor.arrow.set()
            BackgroundCursor.allow(false, for: .quickAccess)
            showsResizeCursor = false
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard acceptsHover else { return }
        setHovering(true)
        onPointerHover?(true)
        if picture.frame.contains(convert(event.locationInWindow, from: nil)) { onPhotoHover?() }
    }

    override func mouseExited(with event: NSEvent) {
        updateResizeCursor(at: nil)
        setHovering(false)
        onPointerHover?(false)
    }

    /// The shade and the buttons fade in over a moment, or simply appear with Reduce Motion on.
    func setHovering(_ hovering: Bool) {
        // A card waiting to go to the Trash offers only Undo.
        let hovering = hovering && acceptsHover
        guard hovering != isHovering else { return }
        if hovering { startLookingForCodes() }
        refreshOutputState()
        hoverGeneration += 1
        let generation = hoverGeneration
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
        isHovering = hovering
        onHold?(.pointer, hovering)
        if hovering {
            // Which side buttons the capture has is asked each time: an upload may have ended, or a destination
            // been added, since the pointer was last here.
            updateExtras()
            let shown = hoverControls
            for control in allHoverControls { control.isHidden = !shown.contains { $0 === control } }
            savedBadge.isHidden = true
            showRestingNotice()
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setDisableActions(duration == 0)
        hoverShade.opacity = hovering || isTrashing ? 1 : 0
        CATransaction.commit()
        updateDurationVisibility()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            allHoverControls.forEach { $0.animator().alphaValue = hovering ? 1 : 0 }
        }
        guard !hovering else { return }
        showRestingNotice()
        // Hidden once faded, so invisible buttons never take clicks.
        Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            guard let self, generation == hoverGeneration else { return }
            allHoverControls.forEach { $0.isHidden = true }
            savedBadge.isHidden = item.validatedSavedURL == nil
        }
    }

    // MARK: Click, drag, swipe, menu

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Clicking a card must not pull this app in front of the one being worked in.
        NSApp.preventWindowOrdering()
        guard acceptsHover, !draggingFile else { return }
        cancelCardMotion()
        // A Control-click is the menu's, wherever it lands.
        guard !event.modifierFlags.contains(.control) else { return }
        if event.clickCount == 2 {
            // The first click has already done what Settings chose.
            if pictureTool == nil { onCommand?(.annotate) }
            return
        }
        guard event.clickCount == 1 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if isOnResizeGrip(point) {
            begin(.resize)
            return
        }
        if onMoveStack != nil, event.modifierFlags.contains(.option) {
            begin(.move)
            return
        }
        grab = CardGrab(
            anchor: point, start: screenPoint(event), display: window?.screen?.frame,
            edgeOnLeft: slidesFromLeft, at: event.timestamp
        )
    }

    private func screenPoint(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    /// Never let an interrupted gesture affect the next press or a restored card.
    private func cancelCardMotion() {
        swipeLatch?.release(self)
        swipe = nil
        let held = grab?.isDragging == true
        grab = nil
        if held { onHold?(.drag, false) }
        if isDeparting { return } // Keep the final offset and speed for the exit animation.
        tossSpeed = nil
        setSwipeOffset(0, animated: false)
    }

    private func begin(_ gesture: Gesture) {
        self.gesture = gesture
        onHold?(.drag, true)
        BackgroundCursor.allow(true, for: .quickAccess)
        (gesture == .resize ? NSCursor.resizeLeftRight : NSCursor.closedHand).set()
        report(.began(NSEvent.mouseLocation), for: gesture)
    }

    private func report(_ phase: GesturePhase, for gesture: Gesture) {
        switch gesture {
        case .resize: onResize?(phase)
        case .move: onMoveStack?(phase)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let gesture {
            (gesture == .resize ? NSCursor.resizeLeftRight : NSCursor.closedHand).set()
            report(.changed(NSEvent.mouseLocation), for: gesture)
            return
        }
        guard var grab, acceptsHover else { return }
        let held = grab.isDragging
        let movement = grab.move(to: screenPoint(event), at: event.timestamp, height: bounds.height)
        guard movement != .waiting else { return }
        if !held { onHold?(.drag, true) }
        if case .toss(let offset) = movement, held || allowsToss() {
            self.grab = grab
            setSwipeOffset(offset, animated: false)
            return
        }
        self.grab = nil
        setSwipeOffset(0, animated: false)
        dragFile(with: event, anchor: grab.anchor)
    }

    /// Transfer the existing drag hold directly to AppKit, including when the first move already left the card.
    private func dragFile(with event: NSEvent, anchor: CGPoint) {
        guard let file = fileForDrag?(), acceptsHover else {
            onHold?(.drag, false)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let frame = bounds.offsetBy(dx: point.x - anchor.x, dy: point.y - anchor.y)
        let draggingItem = NSDraggingItem(pasteboardWriter: file as NSURL)
        draggingItem.setDraggingFrame(frame, contents: NSImage(cgImage: item.thumbnail, size: bounds.size))
        draggingFile = true
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    /// What a click on the picture does, where Settings chose something this capture has.
    private var pictureTool: CardSpots.Tool? {
        spots?.picture.flatMap { $0.applies(onRecording: item.kind == .recording, uploads: uploadMenu().hasDefault) ? $0 : nil }
    }

    private func clickPicture() {
        guard let tool = pictureTool else {
            onFocus?()
            return
        }
        guard let button = buttonsByTool[tool] else { return }
        button.sendAction(button.action, to: button.target)
    }

    override func mouseUp(with event: NSEvent) {
        if let gesture {
            self.gesture = nil
            report(.ended(NSEvent.mouseLocation), for: gesture)
            onHold?(.drag, false)
            showsResizeCursor = true
            updateResizeCursor(at: convert(event.locationInWindow, from: nil))
            return
        }
        guard var grab else { return }
        self.grab = nil
        guard grab.isDragging else {
            if event.clickCount == 1, acceptsHover, bounds.contains(convert(event.locationInWindow, from: nil)) {
                clickPicture()
            }
            return
        }
        defer { onHold?(.drag, false) }
        // The last movement may have been coalesced into mouse-up. A drop there cannot start a file drag.
        guard case .toss = grab.move(to: screenPoint(event), at: event.timestamp, height: bounds.height),
              allowsToss() else {
            setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            return
        }
        settle(grab.swipe, at: event.timestamp)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggingFile = false
        onHold?(.drag, false)
        guard acceptsHover else { return }
        reconcilePointerHover()
        if !operation.isEmpty, resolvedClosesAfterAction { onCommand?(.close) }
    }

    private func reconcilePointerHover() {
        let inside: Bool = if let window, window.isVisible {
            window.convertToScreen(convert(bounds, to: nil)).contains(NSEvent.mouseLocation)
        } else {
            false
        }
        setHovering(inside)
    }

    var acceptsSwipe: Bool {
        acceptsHover && grab == nil && gesture == nil && !draggingFile
    }

    override func scrollWheel(with event: NSEvent) {
        let step = SwipeStep(event)
        if let swipeLatch {
            swipeLatch.card(self, received: step)
        } else {
            applySwipePhase(step.phase, deltaX: step.travel, at: step.time)
        }
    }

    /// How far the fingers moved right: a scroll's sign follows them only with Natural Scrolling on (AppKit reverses it
    /// with the setting off), but a swipe follows the fingers either way.
    static func fingerTravel(_ deltaX: CGFloat, invertedFromDevice: Bool) -> CGFloat {
        invertedFromDevice ? deltaX : -deltaX
    }

    /// Follows one step of a swipe: `deltaX` is how far the fingers moved right, at `time` on the clock
    /// `NSEvent.timestamp` keeps. Moves and an end from a gesture this card didn't see begin do nothing.
    func applySwipePhase(_ phase: NSEvent.Phase, deltaX: CGFloat, at time: TimeInterval = 0) {
        switch phase {
        case .began:
            guard acceptsSwipe else { return }
            tossSpeed = nil
            swipe = CardSwipe(began: time)
            if swipeTranslation != 0 { setSwipeOffset(0, animated: false) }
        case .changed:
            guard !isTrashing, swipe != nil else { return }
            swipe?.move(by: deltaX, at: time)
            let distance = swipe?.distance ?? 0
            // Strictly allow dismissing toward the nearest screen edge; ignore inward swipes toward screen center.
            let towardEdge = slidesFromLeft ? distance <= 0 : distance >= 0
            setSwipeOffset(towardEdge ? distance : 0, animated: false)
        case .ended:
            guard let swipe else { return }
            self.swipe = nil
            settle(swipe, at: time)
        case .cancelled:
            guard swipe != nil else { return }
            swipe = nil
            setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        default:
            break
        }
    }

    /// Closes the card if `swipe`, let go at `time`, took it far or fast enough toward its edge; else it springs back.
    private func settle(_ swipe: CardSwipe, at time: TimeInterval) {
        if !isTrashing, swipe.closes(width: bounds.width, edgeOnLeft: slidesFromLeft, liftedAt: time) {
            tossSpeed = max(0, swipe.speed(at: time) * (slidesFromLeft ? -1 : 1))
            onCommand?(.close)
        } else {
            setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }

    /// A swipe can lead to Keep Open or to a save that has yet to finish. The card
    /// must return to its controls while it is still the only way to retry.
    func restoreAfterCancelledClose() {
        guard tossSpeed != nil, !isDeparting else { return }
        tossSpeed = nil
        setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func setSwipeOffset(_ offset: CGFloat, animated: Bool) {
        let spring = animated ? CASpringAnimation(perceptualDuration: 0.32, bounce: 0.28) : nil
        moveSwipe(to: offset, with: spring)
    }

    /// Moves what the card shows sideways to `offset`, from where it is on screen when `animation` is given.
    private func moveSwipe(to offset: CGFloat, with animation: CABasicAnimation?) {
        swipeTranslation = offset
        guard let layer else { return }
        let shown = layer.presentation() ?? layer
        let previousTransform = shown.sublayerTransform
        let previousShadow = shown.shadowOffset
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.swipeMotion)
        layer.removeAnimation(forKey: Self.shadowMotion)
        // The shadow has its own path on the backing layer, outside the sublayer transform.
        layer.shadowOffset = CGSize(width: offset, height: Theme.Shadow.drop)
        layer.sublayerTransform = offset == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(offset, 0, 0)
        if let animation {
            animation.keyPath = "sublayerTransform"
            animation.fromValue = NSValue(caTransform3D: previousTransform)
            animation.toValue = NSValue(caTransform3D: layer.sublayerTransform)
            layer.add(animation, forKey: Self.swipeMotion)
            // CALayer copies the animation when adding it, so both paths use the same curve.
            animation.keyPath = "shadowOffset"
            animation.fromValue = NSValue(size: previousShadow)
            animation.toValue = NSValue(size: layer.shadowOffset)
            layer.add(animation, forKey: Self.shadowMotion)
        }
        CATransaction.commit()
    }

    /// Carries a tossed card on past its edge, `distance` from where it rests, no slower than it was let go; returns
    /// how long that takes, or nil for a card that wasn't tossed.
    func flyOff(over distance: CGFloat) -> TimeInterval? {
        guard let tossSpeed else { return nil }
        let left = max(distance - abs(swipeTranslation), 1)
        // The curve sets off at 1.5 times its average speed, so the card leaves the hand at the speed it had.
        let duration = min(max(1.5 * left / max(tossSpeed, 1), 0.12), 0.3)
        let flight = CABasicAnimation()
        flight.duration = duration
        flight.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0.5, 0.67, 0.83)
        moveSwipe(to: slidesFromLeft ? -distance : distance, with: flight)
        return duration
    }

    /// Shows or hides the zero-wakeup Core Animation countdown ring around the top-left corner.
    /// Under Reduce Motion the ring steps down once a second, as the Self-Timer's does, rather than gliding.
    func setCountdown(_ state: (remaining: TimeInterval, interval: TimeInterval)?) {
        if let state {
            setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: nil))
        } else {
            setCountdownDisplay(nil)
        }
    }

    /// Updates the countdown ring for running or hover-frozen paused states without jumping or polling timers.
    func setCountdownDisplay(_ display: CountdownDisplay?) {
        countdownDisplay = display
        let lines = [countdownOutline, countdownRing]
        lines.forEach { $0.removeAllAnimations() }
        guard let display, !isTrashing else {
            lines.forEach { $0.isHidden = true }
            return
        }
        switch display {
        case .paused(let fraction, _):
            let clamped = CGFloat(min(max(fraction, 0), 1))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for line in lines {
                line.isHidden = false
                line.strokeStart = 0
                line.strokeEnd = clamped
            }
            CATransaction.commit()
        case .running(let remaining, let interval, let startFraction):
            guard remaining > 0 else {
                lines.forEach { $0.isHidden = true }
                return
            }
            let safeInterval = max(interval, 0.1)
            let computed = CGFloat(min(max(remaining / safeInterval, 0), 1))
            let fraction = startFraction.map { CGFloat(min(max($0, 0), 1)) } ?? computed
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for line in lines {
                line.isHidden = false
                line.strokeStart = 0
                line.strokeEnd = 0
            }
            CATransaction.commit()
            let animation: CAAnimation
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                // Each whole second's length held until the next: discrete steps, still without waking the app.
                let seconds = max(1, Int(remaining.rounded(.up)))
                let stepping = CAKeyframeAnimation(keyPath: "strokeEnd")
                let times = (0...seconds).map { min(Double($0), remaining) }
                stepping.values = times.map { fraction * CGFloat(max(0, (remaining - $0) / remaining)) }
                stepping.keyTimes = times.map { NSNumber(value: $0 / remaining) }
                stepping.calculationMode = .discrete
                animation = stepping
            } else {
                let gliding = CABasicAnimation(keyPath: "strokeEnd")
                gliding.fromValue = fraction
                gliding.toValue = 0
                gliding.timingFunction = CAMediaTimingFunction(name: .linear)
                animation = gliding
            }
            animation.duration = remaining
            lines.forEach { $0.add(animation, forKey: "countdown") }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        isTrashing ? nil : makeMenu()
    }

    /// A menu or VoiceOver action can stay open across an edit or a completed export.
    /// Retain the identities behind its label without retaining the thumbnail.
    private struct FileMenuAction {
        let command: CardCommand
        let id: UUID
        let revision: UUID
        let primary: RegularFileStamp?
        let saved: QuickAccessItem.SavedFile?
        let owned: QuickAccessItem.SavedFile?
        let immediately: Bool
    }

    @objc private func fileMenuClicked(_ sender: NSMenuItem) {
        if let request = sender.representedObject as? FileMenuAction { _ = performFileAction(request) }
    }

    private func performFileAction(_ request: FileMenuAction) -> Bool {
        guard !isTrashing, !isDeparting else { return false }
        refreshOutputState()
        guard item.id == request.id, item.contentRevision == request.revision,
              RegularFileStamp(item.fileURL) == request.primary else { return false }
        switch request.command {
        case .moveToTrash:
            guard request.immediately == deletesImmediately else { return false }
            if let owned = request.owned {
                // Both live lookups can become nil after a replacement. The menu
                // explicitly named this copy, so its original identity must survive.
                guard let original = owned.validatedURL, original == item.validatedOwnSavedURL else { return false }
            } else if item.validatedOwnSavedURL != nil { return false }
        case .reveal:
            if let saved = request.saved {
                guard let original = saved.validatedURL, original == item.validatedSavedURL else { return false }
            } else if item.savedURL != nil { return false }
        case .save:
            guard !displaysSavedCopy else { return false }
        case .saveAs: break
        case .continueRecording:
            guard item.media == .movie, request.primary != nil else { return false }
        default: return false
        }
        onCommand?(request.command)
        return true
    }

    private func makeMenu() -> NSMenu {
        refreshOutputState()
        let menu = NSMenu()
        menu.delegate = self
        // Items are enabled by what the card allows, not by whether a target answers.
        menu.autoenablesItems = false
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector, _ command: CardCommand? = nil) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menuItem.target = self
            if let command { Self.showKey(of: command, on: menuItem) }
            menu.addItem(menuItem)
            return menuItem
        }
        let primary = RegularFileStamp(item.fileURL)
        let owned = item.validatedOwnSavedURL == nil ? nil : item.ownedFile
        @discardableResult
        func addFileAction(_ title: String, _ symbol: String, _ command: CardCommand, key: CardCommand?) -> NSMenuItem {
            let entry = add(title, symbol, #selector(fileMenuClicked(_:)), key)
            entry.representedObject = FileMenuAction(command: command, id: item.id, revision: item.contentRevision,
                primary: primary, saved: item.savedFile, owned: owned, immediately: deletesImmediately)
            return entry
        }
        add(copyActionTitle, "doc.on.doc", #selector(copyClicked), .copy)
        if displaysSavedCopy {
            addFileAction(String(localized: "Show in Finder", bundle: .module), "folder", .reveal, key: .save)
        } else {
            addFileAction(saveButton.title, "square.and.arrow.down", .save, key: .save)
        }
        addFileAction(String(localized: "Save As…", bundle: .module), "square.and.arrow.down.on.square", .saveAs, key: .saveAs)
        menu.addItem(.separator())
        // A picture is marked up, a movie trimmed and made smaller (or filmed again in Studio); a GIF only plays (`CaptureMedia.openMenuTitle`).
        add(item.openMenuTitle, item.openSymbolName, #selector(annotateClicked), .annotate)
        if item.media == .movie {
            addFileAction(String(localized: "Continue Recording…", bundle: .module), "record.circle", .continueRecording, key: nil)
                .isEnabled = primary != nil
        }
        add(String(localized: "Open", bundle: .module), "arrow.up.forward.app", #selector(openClicked), .open)
        add(String(localized: "Quick Look", bundle: .module), "eye", #selector(quickLookClicked), .quickLook)
        if item.kind == .screenshot {
            add(String(localized: "Recognize Text…", bundle: .module), "text.viewfinder", #selector(recognizeTextClicked), .recognizeText)
            add(String(localized: "Copy Text", bundle: .module), "doc.plaintext", #selector(copyTextClicked), .copyText)
            if canTranslate {
                add(String(localized: "Translate…", bundle: .module), "translate", #selector(translateClicked))
            }
            addCodeItems(to: menu)
            add(String(localized: "Pin to Screen", bundle: .module), "pin", #selector(pinClicked), .pin)
            add(String(localized: "Print…", bundle: .module), "printer", #selector(printClicked), .print)
            addPictureItems(to: menu)
        }
        if item.savedURL == nil {
            addFileAction(String(localized: "Show Original in Finder", bundle: .module), "folder", .reveal, key: nil)
        }
        menu.addItem(.separator())
        addSharingItems(to: menu, add: add)
        let trashTitle = deletion.action(including: owned?.url.lastPathComponent)
        addFileAction(trashTitle, deletion.symbol, .moveToTrash, key: .moveToTrash).toolTip = trashButton.toolTip
        add(String(localized: "Close", bundle: .module), "xmark", #selector(closeClicked), .close)
        // What the whole stack can do, once there is more than one card.
        if cardCount() > 1 {
            menu.addItem(.separator())
            if let panel, panel.screenshotCardCount() >= 2 {
                if panel.onCombineAllIntoCollage != nil {
                    add(String(localized: "Combine All into Collage…", bundle: .module), "rectangle.grid.2x2", #selector(combineAllClicked))
                }
                if panel.onExportAllAsPDF != nil {
                    add(String(localized: "Export All as PDF…", bundle: .module), "doc.richtext", #selector(exportAllPDFClicked))
                }
            }
            add(String(localized: "Save All", bundle: .module), "tray.and.arrow.down", #selector(saveAllClicked), .saveAll)
            add(String(localized: "Close All", bundle: .module), "xmark.square", #selector(closeAllClicked), .closeAll)
        }
        return menu
    }

    /// Shows the key a command has on the keyboard beside its menu item. (The item is not answered by that key:
    /// the cards answer their own keys, see `CardStackView`.)
    private static func showKey(of command: CardCommand, on menuItem: NSMenuItem) {
        guard let binding = CardKeys.binding(for: command) else { return }
        menuItem.keyEquivalent = CardKeys.menuEquivalent(for: binding.key)
        var mask: NSEvent.ModifierFlags = []
        if binding.modifiers.contains(.command) { mask.insert(.command) }
        if binding.modifiers.contains(.shift) { mask.insert(.shift) }
        if binding.modifiers.contains(.option) { mask.insert(.option) }
        if binding.modifiers.contains(.control) { mask.insert(.control) }
        menuItem.keyEquivalentModifierMask = mask
    }

    /// One item for each different code the picture shows, at most five: structured payloads get tailored
    /// summaries and quick actions (open link/mail/phone, copy Wi-Fi password, copy contact); plain codes copy.
    private func addCodeItems(to menu: NSMenu) {
        var seen = Set<String>()
        let codes = foundCodes.filter { seen.insert($0.payload).inserted }.prefix(5)
        for code in codes {
            let title: String
            let symbol: String
            var toolTip: String? = code.payload.count > 48 ? code.payload : nil
            switch code.structured {
            case .web(let url):
                let shown = CodeChipsView.shortened(url.absoluteString, to: 48)
                title = String(localized: "Open Link “\(shown)”", bundle: .module)
                symbol = code.isMatrix ? "qrcode" : "barcode"
            case .wifi(let ssid, let password, _, _):
                let shown = CodeChipsView.shortened(ssid, to: 36)
                if let password, !password.isEmpty {
                    title = String(localized: "Copy Password for “\(shown)”", bundle: .module)
                } else {
                    title = String(localized: "Copy Wi-Fi “\(shown)”", bundle: .module)
                }
                symbol = "wifi"
                toolTip = code.displaySummary
            case .mailto(let address, _, _):
                let shown = CodeChipsView.shortened(address, to: 40)
                title = String(localized: "Open Mail “\(shown)”", bundle: .module)
                symbol = "envelope"
                toolTip = code.displaySummary
            case .phone(let number, _):
                let shown = CodeChipsView.shortened(number, to: 40)
                title = String(localized: "Call “\(shown)”", bundle: .module)
                symbol = "phone"
                toolTip = code.displaySummary
            case .contact(let name, let organization, _, _, _):
                if let label = name ?? organization {
                    let shown = CodeChipsView.shortened(label, to: 36)
                    title = String(localized: "Copy Contact “\(shown)”", bundle: .module)
                } else {
                    title = String(localized: "Copy Contact", bundle: .module)
                }
                symbol = "person.crop.rectangle"
                toolTip = code.displaySummary
            case nil:
                let shown = CodeChipsView.shortened(code.payload, to: 48)
                title = String(localized: "Copy Code “\(shown)”", bundle: .module)
                symbol = code.isMatrix ? "qrcode" : "barcode"
            }
            let entry = NSMenuItem(title: title, action: #selector(codeClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = code.payload
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            entry.toolTip = toolTip
            menu.addItem(entry)
        }
    }

    @objc private func codeClicked(_ sender: NSMenuItem) {
        if let message = performCodeAction(sender, open: { NSWorkspace.shared.open($0) }, copy: Self.copyString) {
            VoiceOver.announce(message, from: self)
        }
    }

    /// A menu or VoiceOver action can outlive its picture. Only act on codes the current picture still offers.
    func performCodeAction(_ sender: NSMenuItem, open: (URL) -> Void, copy: (String) -> Bool) -> String? {
        guard !isTrashing, !isDeparting, let payload = sender.representedObject as? String,
              let code = foundCodes.first(where: { $0.payload == payload }) else { return nil }
        if let url = code.openableURL {
            open(url)
            return nil
        }
        return copy(code.primaryCopyValue) ? String(localized: "Copied", bundle: .module) : String(localized: "Couldn’t copy", bundle: .module)
    }

    private static func copyString(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Transform: turn, flip, or scale the picture. Offered to a screenshot whose picture the card can change;
    /// dimmed, with the reason as a tooltip, while it cannot (edited, on a background, or open in the editor).
    private func addPictureItems(to menu: NSMenu) {
        let offer = pictureOffer()
        guard offer.availability != .unsupported else { return }
        let reason: String? = switch offer.availability {
        case .marked: String(localized: "This capture has marks or a background. They would stay as they were.", bundle: .module)
        case .beingEdited: String(localized: "Close the capture’s editor first.", bundle: .module)
        default: nil
        }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (title, change) in pictureChanges(for: offer) {
            let entry = NSMenuItem(title: title, action: #selector(pictureChangeClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = change
            entry.isEnabled = offer.availability == .available
            entry.toolTip = reason
            Self.showKey(of: .picture(change), on: entry)
            submenu.addItem(entry)
        }
        if offer.pixelsPerPoint <= 1 {
            // Already at one pixel per point: the entry stays, dimmed, so the menu does not change shape.
            let entry = NSMenuItem(title: String(localized: "Scale to 1×", bundle: .module), action: nil, keyEquivalent: "")
            entry.isEnabled = false
            entry.toolTip = String(localized: "Already one pixel per point.", bundle: .module)
            submenu.addItem(entry)
        }
        let parent = NSMenuItem(title: String(localized: "Transform", bundle: .module), action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "rotate.right", accessibilityDescription: nil)
        parent.submenu = submenu
        menu.addItem(parent)
    }

    func menuWillOpen(_ menu: NSMenu) {
        onHold?(.menu, true)
    }

    func menuDidClose(_ menu: NSMenu) {
        onHold?(.menu, false)
        reconcilePointerHover()
    }

    /// Share and AirDrop, always, and Send by Email while a message can be started; then the upload entries, which
    /// exist only for a person who set up a destination.
    private func addSharingItems(to menu: NSMenu, add: (String, String, Selector, CardCommand?) -> NSMenuItem) {
        // Not the system's own Share item, which draws an icon the rest of this menu does not have.
        _ = add(String(localized: "Share…", bundle: .module), "square.and.arrow.up", #selector(shareClicked), nil)
        _ = add(String(localized: "AirDrop", bundle: .module), "dot.radiowaves.up.forward", #selector(airDropClicked), nil)
        if EmailSharing.canSend(item.fileURL) {
            _ = add(String(localized: "Send by Email", bundle: .module), "envelope", #selector(emailClicked), nil)
        }
        for entry in sharingEntries() {
            guard case .uploadTo(let targets) = entry else {
                // The plain Upload shows the key it has.
                let key: CardCommand? = switch entry {
                case .upload, .uploadCurrentVersion: .upload
                default: nil
                }
                add(entry.menuTitle, entry.symbolName, #selector(sharingEntryClicked(_:)), key).representedObject = entry
                continue
            }
            let choice = NSMenuItem(title: entry.menuTitle, action: nil, keyEquivalent: "")
            choice.image = NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil)
            let submenu = NSMenu()
            for target in targets {
                let entry = NSMenuItem(title: target.name, action: #selector(uploadToClicked(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = target.id
                entry.setAccessibilityLabel(SharingEntry.uploadTitle(to: target))
                entry.state = target.isDefault ? .on : .off
                submenu.addItem(entry)
            }
            choice.submenu = submenu
            menu.addItem(choice)
        }
        menu.addItem(.separator())
    }

    /// The upload entries the card offers now, for its menu and VoiceOver alike.
    private func sharingEntries() -> [SharingEntry] {
        let state: UploadState = switch upload {
        case .uploading?: .uploading
        case .failed?: .failed
        case .finished?, nil: .idle
        }
        return uploadMenu().deliveryEntries(state: state, hasLink: hasLink(), canDelete: canDeleteFromStorage(),
                                            offersCurrentVersion: offersCurrentVersion(), canRetry: canRetry())
    }

    /// Does what an upload entry of the menu or VoiceOver says; Upload To is a destination's own entry.
    private func run(_ entry: SharingEntry) {
        switch entry {
        case .cancelUpload: onCommand?(.cancelUpload)
        case .retryUpload: onCommand?(.retryUpload)
        case .copyError: copyError()
        case .upload, .uploadCurrentVersion: onCommand?(.upload)
        case .uploadTo: break
        case .copyLink: onCommand?(.copyLink)
        case .deleteFromStorage: onCommand?(.deleteFromStorage)
        }
    }

    @objc private func uploadClicked() { onCommand?(.upload) }
    @objc private func uploadToClicked(_ sender: NSMenuItem) {
        guard let destination = sender.representedObject as? UUID else { return }
        onCommand?(.uploadTo(destination))
    }
    @objc private func sharingEntryClicked(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? SharingEntry else { return }
        run(entry)
    }
    /// Puts the failure's sentence on the clipboard, for a bug report or a server's owner.
    private func copyError() {
        guard case .failed(let message)? = upload else { return }
        _ = Self.copyString(message)
    }
    #if DEBUG
    func debugShare() { shareClicked() }
    #endif

    @objc private func shareClicked() {
        guard let file = handedOverFile() else { return }
        let picker = NSSharingServicePicker(items: [file])
        sharingPicker = picker
        picker.delegate = self
        onHold?(.sharing, true)
        picker.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? {
        self
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        sharingService = service
        sharingPicker = nil
        if service == nil {
            onHold?(.sharing, false)
            reconcilePointerHover()
        }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        self.sharingService = nil
        onHold?(.sharing, false)
        reconcilePointerHover()
        if resolvedClosesAfterAction { onCommand?(.close) }
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        self.sharingService = nil
        onHold?(.sharing, false)
        reconcilePointerHover()
    }

    @objc private func emailClicked() { share(using: .composeEmail) }
    @objc private func airDropClicked() { share(using: .sendViaAirDrop) }

    /// Share in the chosen file format, closing the card only after the service succeeds.
    private func share(using name: NSSharingService.Name) {
        guard let file = handedOverFile() else { return }
        guard let service = NSSharingService(named: name), service.canPerform(withItems: [file]) else {
            return NSSound.beep()
        }
        sharingService = service
        service.delegate = self
        if name == .composeEmail { service.subject = EmailSharing.subject(for: file) }
        onHold?(.sharing, true)
        service.perform(withItems: [file])
    }

    private func handedOverFile() -> URL? {
        guard let fileToHandOver else { return item.fileURL }
        return fileToHandOver()
    }

    @objc private func copyClicked() { onCommand?(Self.copyCommand(with: NSEvent.modifierFlags)) }

    /// What Copy does when clicked with `modifiers` held: with Option, the card stays once copied, as ⌥⌘C keeps it.
    static func copyCommand(with modifiers: NSEvent.ModifierFlags) -> CardCommand {
        modifiers.contains(.option) ? .copyAndKeep : .copy
    }
    @objc private func saveClicked() {
        // A click on “Saved” is always a reveal request, even if the file changed under the pointer.
        let reveal = displaysSavedCopy
        refreshOutputState()
        onCommand?(reveal ? .reveal : .save)
    }
    @objc private func saveAsClicked() { onCommand?(.saveAs) }
    @objc private func openClicked() { onCommand?(.open) }
    @objc private func annotateClicked() { onCommand?(.annotate) }
    @objc private func recognizeTextClicked() { onCommand?(.recognizeText) }
    @objc private func copyTextClicked() { onCommand?(.copyText) }
    @objc private func translateClicked() { onTranslate?() }
    @objc private func pinClicked() { onCommand?(.pin) }
    @objc private func printClicked() { onCommand?(.print) }
    @objc private func trashClicked() { onCommand?(.moveToTrash) }
    @objc private func undoClicked() { onCommand?(.undoTrash) }
    @objc private func closeClicked() { onCommand?(.close) }
    @objc private func quickLookClicked() { onCommand?(.quickLook) }
    @objc private func saveAllClicked() { onCommand?(.saveAll) }
    @objc private func closeAllClicked() { onCommand?(.closeAll) }
    @objc private func combineAllClicked() { panel?.onCombineAllIntoCollage?() }
    @objc private func exportAllPDFClicked() { panel?.onExportAllAsPDF?() }
    @objc private func pictureChangeClicked(_ sender: NSMenuItem) {
        guard let change = sender.representedObject as? PictureChange else { return }
        onCommand?(.picture(change))
    }

    #if DEBUG
    func debugShowMenu(whileOpen: @escaping @MainActor ([String]) async -> Void) {
        let menu = makeMenu()
        func titles(_ menu: NSMenu, _ indent: String = "") -> [String] {
            menu.items.flatMap { item -> [String] in
                item.isSeparatorItem ? [indent + "-"] : [indent + item.title] + (item.submenu.map { titles($0, indent + "  ") } ?? [])
            }
        }
        let shown = titles(menu)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            let look = Task { await whileOpen(shown) }
            try? await Task.sleep(for: .milliseconds(2200))
            look.cancel()
            menu.cancelTracking()
        }
        menu.popUp(beside: moreButton, outside: self)
    }
    #endif

    @objc private func moreClicked(_ sender: NSView) {
        makeMenu().popUp(beside: sender, outside: self)
    }
}

/// A recording's length on its card: a play mark (a waveform for sound alone, or the word GIF, set in the text) and the
/// time in the reading face, small, in a capsule of the reading capsule's materials.
private final class DurationBadge: NSView {
    private let mark = NSImageView()
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    /// A GIF plays on its own: no play mark.
    var isGIF = false {
        didSet {
            mark.isHidden = isGIF
            needsLayout = true
        }
    }

    /// A Studio recording uses the Studio sparkles glyph in place of the plain play triangle.
    var isStudio = false {
        didSet {
            guard isStudio != oldValue else { return }
            updateMark()
        }
    }

    /// Sound alone has a waveform in place of the play triangle.
    var isAudio = false {
        didSet {
            guard isAudio != oldValue else { return }
            updateMark()
        }
    }

    /// The mark's width, a wider glyph for Studio and for sound alone.
    private var markWidth: CGFloat {
        isStudio || isAudio ? 9 : 7
    }

    /// Where the label begins: after the mark, or at the capsule's padding.
    private var labelX: CGFloat {
        isGIF ? 7 : 7 + markWidth + 4
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        BadgeMaterial.configure(self, label: label)
        updateMark()
        addSubview(mark)
        addSubview(label)
        setAccessibilityElement(false)
        applyAppearance()
    }

    private func updateMark() {
        let name = isStudio ? "wand.and.sparkles" : isAudio ? "waveform" : "play.fill"
        let pointSize: CGFloat = isStudio || isAudio ? 8.5 : 7
        mark.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .bold))
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        NSSize(width: ceil(label.intrinsicContentSize.width) + labelX + 7, height: 18)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let markHeight: CGFloat = isStudio || isAudio ? 10 : 8
        mark.frame = CGRect(x: 7, y: (height - markHeight) / 2, width: markWidth, height: markHeight)
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: labelX, y: ((height - size.height) / 2).rounded(), width: ceil(size.width), height: size.height)
        layer?.cornerRadius = height / 2
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// The reading capsule's materials: white (a dark gray in Dark), the hairline, dark ink.
    private func applyAppearance() {
        let ink = BadgeMaterial.apply(to: layer, in: self)
        label.textColor = ink
        mark.contentTintColor = ink
    }
}
