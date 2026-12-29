import AppKit
import CoreGraphics
import ImageIO
import OMSDesign
import Observation
import OMSCore
import SwiftUI
import UniformTypeIdentifiers

/// The annotation editor: a standard window holding the canvas, its tool rail and style capsule, and a
/// toolbar with Undo and Redo, zoom, a handle to drag the capture out, Save, and Copy.
///
/// Edits are kept in the capture itself (its file shows the marks, and the marks stay editable) when the
/// window closes and whenever the capture leaves it: copied, saved, dragged out, pinned, uploaded, or shared.
public final class AnnotationEditorWindowController: NSWindowController, NSWindowDelegate {
    /// One upload of the revision on screen at the click. A retry can recheck the source
    /// independently of the default destination that was selected for the first attempt.
    public struct PreparedUpload {
        public let file: URL
        public let destinationID: UUID
        public let sourceVersion: @MainActor () -> UploadSourceVersion
        public let whileAuthorized: @MainActor () -> Bool
    }

    public struct Actions {
        /// Keeps the marked-up capture in place of the capture: the PNG, the image, and the document that
        /// recreates it. Returns the file that now holds the capture.
        public var keep: (_ document: AnnotationDocument, _ png: Data, _ image: CGImage) -> URL?
        /// History also checks the capture ID and sidecar revision. A reopened editor must
        /// never adopt a replacement just because it has the old rendition's name.
        public var isCurrentHistoryFile: ((_ file: URL) -> Bool)?
        /// Saves a copy of the capture's file to the export location; returns where it went, or nil when it was not saved
        /// (cancelled, or failed, which it has said why for).
        public var save: (_ file: URL) async -> URL?
        /// Snapshot clipboard ownership and output settings before any rendering or await.
        public var prepareSaveAndCopy: (() -> @MainActor (URL) async -> URL?)?
        /// Asks where and how to save a copy of the capture's file, in the Save panel; returns where it went, or nil when
        /// it was not saved. Nil when the editor offers no Save As.
        public var saveAs: ((_ file: URL) async -> URL?)?
        /// Project snapshots carry the scale they had at Export, even during a later resize.
        public var exportProjectImage: ((_ file: URL, _ scale: Double, _ saveAs: Bool) async -> URL?)?
        /// The file to hand to another app when the capture is dragged out of the window: the capture's file itself, or a
        /// copy of it in the format Settings choose; nil when that copy could not be made, which the app says, and then
        /// nothing goes.
        public var fileToHandOver: (_ file: URL) -> URL? = { $0 }
        /// Puts the rendered picture on the clipboard, with its pixels per point, and returns whether it succeeded. Without a
        /// callback, the PNG goes as it is.
        public var copy: ((_ image: CGImage, _ png: Data, _ scale: CGFloat) async -> Bool)?
        /// Pins the picture as it looks now over the screen, at its pixels per point, and whether it was kept in the capture's
        /// file: one that wasn't is the pin's own, since the file doesn't show it. Nil when the editor offers no Pin to Screen.
        public var pin: ((_ image: CGImage, _ scale: CGFloat, _ kept: Bool) -> Void)?
        /// What the editor offers for uploading, asked each time the window comes forward: nothing without a destination.
        public var uploadMenu: () -> UploadMenu = { .hidden }
        /// Uploads the capture's file, its edits kept, to the default destination (nil) or the one chosen. Nil when the
        /// editor offers no Upload.
        public var upload: ((_ file: URL, _ destination: UUID?) -> Void)?
        /// Resolve the destination before the first suspension, including a single unnamed default.
        public var uploadDestination: ((UUID?) -> UploadDestination?)?
        public var uploadPrepared: ((PreparedUpload) -> Void)?
        /// Whether the capture is uploading now. A capture uploads once at a time, so Upload waits for that one to end.
        public var isUploading: () -> Bool = { false }
        /// Opens text recognition on the rendered capture. Nil when the editor offers no Recognize Text.
        public var recognizeText: ((_ image: CGImage, _ scale: CGFloat, _ title: String) -> Void)?
        /// Prints the rendered capture; nil prints directly from this window with `ImagePrinter`.
        public var print: ((_ image: CGImage, _ scale: CGFloat, _ title: String, _ window: NSWindow?) -> Void)?
        /// Says in words, by the pointer, why something asked for was not done. Nil leaves a beep, and the words to
        /// VoiceOver alone.
        public var tell: ((_ sentence: String) -> Void)?

        public init(keep: @escaping (AnnotationDocument, Data, CGImage) -> URL?, save: @escaping (URL) async -> URL?) {
            self.keep = keep
            self.save = save
        }
    }

    enum CloseChoice {
        case save
        case dontSave
        case cancel
    }

    public var onClose: (() -> Void)?
    /// Whether closing with unsaved changes prompts Save / Don't Save / Cancel instead of silently
    /// overwriting the file on disk (true for external `.ohmyshot` projects; false for History captures).
    public var confirmsSaveOnClose = false {
        didSet { model.isProject = confirmsSaveOnClose }
    }
    /// Overridable close-confirmation presenter for tests.
    var confirmSaveOnClose: ((_ title: String, _ completion: @escaping @MainActor (CloseChoice) -> Void) -> Void)?
    public let session: AnnotationSession

    /// Current thumbnail shown by `DragOutHandle`, exposed for tests.
    var currentThumbnail: CGImage? { model.thumbnail }

    private let model: EditorModel
    let content: EditorContentView
    private let actions: Actions
    private var fileURL: URL?
    private var fileStamp: RegularFileStamp?
    /// A display scale used for window sizing is not evidence of the imported picture's DPI.
    private var usesFallbackScale = false
    var handoffFolder: URL = ExportedFiles.standardFolder
    private var previewDocument: AnnotationDocument?
    private var pendingKeep: Task<Void, Never>?
    /// Keeping the History picture finishes before Save has converted and written its copy.
    /// With History off, closing the editor can remove the only source for that write.
    private var pendingOutputs: [UUID: Task<Void, Never>] = [:]
    private var outputFailedDuringClose = false
    /// The most recent Copy or Save chooses whether to close. A failure or cancellation from any
    /// overlapping request vetoes that close, and later edits stay in the editor.
    private var closeAfterOutputRevision: UInt64?
    private var pendingWork: Task<Void, Never>? { pendingKeep ?? pendingOutputs.values.first }
    private var keepSequence: UInt64 = 0
    /// AppKit asks for a drag synchronously; a copy already rendering must not overwrite the drag's newer keep.
    private var supersededKeepsThrough: UInt64 = 0
    private var windowLease: ActiveResources.Lease?
    private(set) var closing: Task<Bool, Never>?
    public private(set) var didClose = false
    /// The Image Size sheet, while it is down.
    private var imageSizeSheet: NSWindow?
    /// Background render task keeping `DragOutHandle`'s preview thumbnail in sync with edits.
    private(set) var thumbnailTask: Task<Void, Never>?
    private var thumbnailRevision: UInt64?
    let colorAdjustments: ColorAdjustmentsModel

    /// - Parameters:
    ///   - image: the capture as it was taken.
    ///   - scale: pixels per point of the screen it came from.
    ///   - document: marks made on it before.
    ///   - fileURL: the capture's file, which holds the marked-up picture once edits are kept. Nil for a capture in no file
    ///     yet (History couldn't take it): the picture and its marks start unkept, so nothing that needs the file goes
    ///     without them, and closing asks before they are lost, until `keep` gives a file.
    public convenience init(
        image: CGImage, scale: CGFloat, usesFallbackScale: Bool = false, document: AnnotationDocument?,
        title: String, fileURL: URL?, actions: Actions
    ) {
        let session = AnnotationSession(image: image, scale: scale, document: document, isKept: fileURL != nil)
        self.init(session: session, title: title, fileURL: fileURL, actions: actions)
        self.usesFallbackScale = usesFallbackScale
    }

    init(session editingSession: AnnotationSession, title: String, fileURL: URL?, actions: Actions) {
        session = editingSession
        content = EditorContentView(session: session)
        model = EditorModel()
        colorAdjustments = ColorAdjustmentsModel(session: session)
        self.actions = actions
        self.fileURL = fileURL
        fileStamp = fileURL.flatMap { RegularFileStamp($0) }
        let size = Self.preferredSize(for: session.document.pictureSize, scale: session.document.scale)
        let window = EditorWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = title
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = Self.minimumSize
        window.isDocumentEdited = session.hasUnkeptChanges
        super.init(window: window)
        model.controller = self
        model.thumbnail = session.document.isEmpty ? session.picture : nil
        model.locksCanvas = session.locksCanvas
        model.canRevertToOriginal = session.canRevertToOriginal
        model.hasColorAdjustments = !(session.document.adjustments?.isIdentity ?? true)
        model.hasSelection = !session.selection.isEmpty
        let hosting = NSHostingController(rootView: EditorView(model: model, content: content, colorAdjustments: colorAdjustments))
        hosting.sceneBridgingOptions = [.toolbars]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(size)
        window.center()
        window.delegate = self

        content.canvas.onCopy = { [weak self] in self?.copyFromCanvas() }
        content.canvas.onReturn = { [weak self] in self?.copy(thenClose: true) }
        content.canvas.onSave = { [weak self] in self?.save() }
        content.canvas.onSaveProject = { [weak self] in self?.saveProject() }
        if actions.saveAs != nil {
            content.canvas.onSaveAs = { [weak self] in self?.saveAs() }
        }
        content.canvas.openingTool = session.tool
        content.canvas.onPrint = { [weak self] in self?.printCapture() }
        content.canvas.onImageSize = { [weak self] in self?.presentImageSize() }
        session.onImageTooLarge = { [weak self] in
            self?.sayCouldNot(String(localized: "A picture can’t be this large.", bundle: .module))
        }
        content.canvas.onUndoStateChange = { [weak self] in self?.undoChanged() }
        content.onViewportChange = { [weak self] in self?.updateZoomLabel() }
        session.observe { [weak self] event in
            guard let self else { return }
            if event == .history || event == .document { undoChanged() }
            if event == .document {
                model.clearSaveFeedback()
                updateWindowSubtitle()
                model.canRevertToOriginal = session.canRevertToOriginal
                model.hasColorAdjustments = !(session.document.adjustments?.isIdentity ?? true)
            }
            if event == .selection || event == .document {
                model.hasSelection = !session.selection.isEmpty
            }
            if (event == .document && !session.isInLiveChange) || event == .history {
                scheduleThumbnailRefresh()
            }
            if event == .settings { model.locksCanvas = session.locksCanvas }
        }
        updateWindowSubtitle()
        if !session.document.isEmpty { scheduleThumbnailRefresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The smallest the window goes: room for the rail (534 pt) above the capsule's resting band (under the
    /// toolbar's 52 pt), and for the widest the style capsule is beside the rail with 8 pt to spare. A test measures them.
    static let minimumSize = CGSize(width: 996, height: 672)

    /// The window shows the picture at the size it had on screen, with room for the rail and the capsule,
    /// within most of the screen.
    private static func preferredSize(for pixels: CGSize, scale: CGFloat) -> CGSize {
        let picture = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let width = min(max(picture.width + 72 + 28, Self.minimumSize.width), visible.width * 0.9)
        let height = min(max(picture.height + 24 + 62 + 52, Self.minimumSize.height), visible.height * 0.9)
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    /// Positions this editor's window cascaded from `reference` so multiple editors stay clearly visible.
    public func cascade(from reference: NSWindow) {
        guard let window, window !== reference else { return }
        let nextTopLeft = reference.cascadeTopLeft(from: .zero)
        window.cascadeTopLeft(from: nextTopLeft)
    }

    public func show() {
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        model.uploadMenu = actions.uploadMenu()
        showWindow(nil)
        AppActivation.bringForward(window)
        window?.makeFirstResponder(content.canvas)
        updateZoomLabel()
    }

    #if DEBUG
    /// For scripted screenshots that show nothing: the window behind the wallpaper in the middle of the
    /// main display, ordered in without making the app active.
    public func showBehindWallpaper() {
        guard let window else { return }
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if let screen = NSScreen.screens.first {
            window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
        }
        window.orderFront(nil)
        window.makeFirstResponder(content.canvas)
        updateZoomLabel()
    }

    /// For scripted screenshots: a tool in hand, a mark selected (by its place in the document), a text
    /// mark being edited, the capture at its actual size.
    public func preview(tool: AnnotationTool?, select: Int?, editText: Int?, actualSize: Bool) {
        if let tool { session.tool = tool }
        if let select, session.document.items.indices.contains(select) {
            session.select([session.document.items[select].id])
        }
        if let editText, session.document.items.indices.contains(editText) {
            content.canvas.beginEditing(session.document.items[editText].id, isNew: false)
        }
        if actualSize { content.canvas.zoomToActualSize() }
    }

    /// Drags on the canvas with synthesized events, from and to points in the capture's pixels, as a
    /// pointer would, without moving the real one.
    public func simulateDrag(from start: CGPoint, to end: CGPoint, steps: Int = 8, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) {
        guard let window else { return }
        let canvas = content.canvas
        func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: canvas.windowPoint(forDocument: point), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clickCount, pressure: 1
            )
        }
        if let down = event(.leftMouseDown, at: start) { canvas.mouseDown(with: down) }
        for step in 1...max(steps, 1) {
            let fraction = CGFloat(step) / CGFloat(max(steps, 1))
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            if let drag = event(.leftMouseDragged, at: point) { canvas.mouseDragged(with: drag) }
        }
        if let up = event(.leftMouseUp, at: end) { canvas.mouseUp(with: up) }
    }

    /// Presses a key on the canvas, or types into the text being edited.
    public func simulateKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let window, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        ) else { return }
        if modifiers.contains(.command) {
            if !window.performKeyEquivalent(with: event) {
                // The main menu answers only for the key window, which a scripted run seldom has: send its
                // action down the responder chain the way the menu would.
                let item = NSApp.mainMenu.flatMap { Self.item(in: $0, key: characters.lowercased(), modifiers: modifiers) }
                if let item, let action = item.action, let responder = window.firstResponder {
                    let target = NSApp.target(forAction: action, to: nil, from: item) as? NSResponder ?? Self.responder(for: action, from: responder)
                    if let validator = target as? NSMenuItemValidation, !validator.validateMenuItem(item) {
                        NSSound.beep()
                    } else {
                        target?.tryToPerform(action, with: item)
                    }
                }
            }
        } else {
            window.firstResponder?.keyDown(with: event)
        }
    }

    private static func item(in menu: NSMenu, key: String, modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
        for item in menu.items {
            if let submenu = item.submenu, let found = self.item(in: submenu, key: key, modifiers: modifiers) { return found }
            if item.keyEquivalent.lowercased() == key, item.keyEquivalentModifierMask == modifiers.intersection([.command, .shift, .option, .control]) {
                return item
            }
        }
        return nil
    }

    private static func responder(for action: Selector, from start: NSResponder) -> NSResponder? {
        var responder: NSResponder? = start
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        return nil
    }

    public func simulateZoomIn(_ steps: Int) {
        guard steps > 0 else { return }
        for _ in 0..<min(steps, AnnotationCanvasView.zoomSteps.count) { content.canvas.zoomIn() }
    }

    public func simulateUndo(redo: Bool) {
        redo ? content.canvas.redo(nil) : content.canvas.undo(nil)
    }

    /// Opens the background's adjustments, as their chip in the capsule does.
    public func showBackdropAdjustments() {
        content.debugShowAdjustments()
    }

    /// Combines picture files into the capture at `point` (pixels), as a drop does.
    public func simulateDrop(_ urls: [URL], at point: CGPoint) {
        content.canvas.place(IncomingPicture.keep(urls), at: point)
    }

    /// Shows the canvas as pictures dragged over it see it.
    public func simulateDropTarget(_ shown: Bool) {
        content.canvas.debugShowDropTarget(shown)
    }

    /// Pastes pictures from `pasteboard`, as ⌘V does from the clipboard.
    public func simulatePaste(from pasteboard: NSPasteboard) {
        content.canvas.pastePictures(from: pasteboard)
    }

    /// Who would receive ⌘Z: each responder from the first responder up, whether it answers undo:,
    /// and the undo manager it would use.
    public var debugUndoChain: String {
        var parts: [String] = []
        var responder = window?.firstResponder
        let undo = #selector(AnnotationCanvasView.undo(_:))
        while let current = responder {
            let answers = current.responds(to: undo)
            let manager = current.undoManager
            let mark = manager === session.undoManager ? "session" : manager == nil ? "nil" : "other"
            parts.append("\(type(of: current))\(answers ? "*" : "")[\(mark)]")
            responder = current.nextResponder
        }
        return parts.joined(separator: " > ") + " windowUndo=\(window?.undoManager === session.undoManager) modelCanUndo=\(model.canUndo)"
    }

    /// A summary for scripted checks: the marks by kind, the selection, the tool, undo state.
    public var debugSummary: String {
        let kinds = session.document.items.map { item -> String in
            if case .counter(let counter) = item.shape { return "counter(\(counter.label))" }
            if case .image(let image) = item.shape { return "image(\(NSStringFromRect(image.rect)))" }
            if case .textHighlight(let highlight) = item.shape { return "textHighlight(\(highlight.rects.map { NSStringFromRect($0) }.joined(separator: "|")))" }
            return AnnotationSession.tool(for: item).rawValue
        }.joined(separator: ",")
        var backdrop = "none"
        if let current = session.document.backdrop, let layout = session.backdropLayout {
            backdrop = "\(current.fill) pad=\(current.padding) inset=\(current.inset) balanced=\(current.balanced) corners=\(current.cornerRadius) shadow=\(current.shadow) ratio=\(current.ratio.map { "\($0.width):\($0.height)" } ?? "auto") align=\(current.alignment.rawValue) output=\(NSStringFromRect(layout.output)) card=\(NSStringFromRect(layout.card)) matte=\(layout.matte != nil) bare=\(layout.isBare)"
        }
        return "backdrop=[\(backdrop)] marks=[\(kinds)] selected=\(session.selection.count) tool=\(session.tool.rawValue) canvas=\(NSStringFromRect(session.document.canvas)) undo=\(session.undoManager.canUndo ? session.undoManager.undoActionName : "-") redo=\(session.undoManager.canRedo ? session.undoManager.redoActionName : "-") unkept=\(session.hasUnkeptChanges) editing=\(content.canvas.isEditingText) suggestions=\(session.isFindingRedactions ? "finding" : session.couldNotFindRedactions ? "failed" : session.openRedactionSuggestions.map { "\($0.label)@\(NSStringFromRect($0.rect))" }.joined(separator: ";")) textlines=\(session.isFindingTextLines ? "finding" : session.couldNotFindTextLines ? "failed" : "\(session.textLines.count)")"
    }
    #endif

    // MARK: Window

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard closing == nil else { return false }
        content.canvas.commitPendingEdits()
        guard session.hasUnkeptChanges || pendingWork != nil else { return true }
        _ = startClosing()
        return false
    }

    public func closeBeforeQuitting() async -> Bool {
        if didClose { return true }
        return await startClosing().value
    }

    func waitForPendingWork() async {
        while let pendingWork { await pendingWork.value }
    }

    private func startClosing() -> Task<Bool, Never> {
        if let closing { return closing }
        let task = Task { () -> Bool in
            defer {
                closing = nil
                outputFailedDuringClose = false
            }
            await waitForPendingWork()
            if didClose { return true }
            guard !outputFailedDuringClose, let window, window.attachedSheet == nil else { return false }
            content.canvas.commitPendingEdits()
            if session.hasUnkeptChanges, !(await resolveEditsBeforeClosing(window)) { return false }
            // A new save may have started during a sheet or the final render.
            guard !outputFailedDuringClose, pendingWork == nil, window.attachedSheet == nil else { return false }
            window.close()
            return true
        }
        closing = task
        return task
    }

    private func resolveEditsBeforeClosing(_ window: NSWindow) async -> Bool {
        if confirmsSaveOnClose {
            switch await askSaveOnClose(for: window) {
            case .save: break
            case .dontSave: return true
            case .cancel: return false
            }
        }
        return await EditorCloseRecovery.mayClose(
            keep: keepEditsBeforeClosing,
            choose: { await self.chooseCloseRecovery(for: window) },
            saveProject: saveProjectBeforeClosing
        )
    }

    private func keepEditsBeforeClosing() async -> EditorCloseRecovery.KeepResult {
        content.canvas.commitPendingEdits()
        guard await exportAndKeep(session.document).value != nil else { return .failed }
        content.canvas.commitPendingEdits()
        return session.hasUnkeptChanges ? .changedWhileKeeping : .kept
    }

    private func saveProjectBeforeClosing() async -> Bool {
        content.canvas.commitPendingEdits()
        guard let saved = await saveProjectCopy(session.document) else { return false }
        content.canvas.endEditing()
        return session.document == saved
    }

    private func chooseCloseRecovery(for window: NSWindow) async -> EditorCloseRecovery.Choice {
        guard window.attachedSheet == nil else { return .keepEditing }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Your edits couldn’t be saved.", bundle: .module)
        alert.informativeText = String(localized: "Try again, save an editable project, or discard these edits.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Retry", bundle: .module))
        alert.addButton(withTitle: String(localized: "Save a Copy as Project…", bundle: .module))
        alert.addButton(withTitle: String(localized: "Discard Edits", bundle: .module)).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Keep Editing", bundle: .module)).keyEquivalent = "\u{1b}"
        AppActivation.bringForward(window)
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .retry
        case .alertSecondButtonReturn: return .saveProject
        case .alertThirdButtonReturn: return .discard
        default: return .keepEditing
        }
    }

    private func askSaveOnClose(for window: NSWindow) async -> CloseChoice {
        if let confirmSaveOnClose {
            return await withCheckedContinuation { continuation in
                confirmSaveOnClose(window.title) { choice in
                    continuation.resume(returning: choice)
                }
            }
        }
        guard window.attachedSheet == nil else { return .cancel }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Do you want to save the changes made to “\(window.title)”?", bundle: .module)
        alert.informativeText = String(localized: "Your changes will be lost if you don’t save them.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Save", bundle: .module))
        let cancelButton = alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        cancelButton.keyEquivalent = "\u{1b}"
        let dontSaveButton = alert.addButton(withTitle: String(localized: "Don’t Save", bundle: .module))
        dontSaveButton.hasDestructiveAction = true
        dontSaveButton.keyEquivalent = "d"
        dontSaveButton.keyEquivalentModifierMask = .command
        AppActivation.bringForward(window)
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return .save
        case .alertThirdButtonReturn: return .dontSave
        default: return .cancel
        }
    }

    /// Destinations are set up in Settings, so coming back from there brings the Upload entries up to date.
    public func windowDidBecomeKey(_ notification: Notification) {
        model.uploadMenu = actions.uploadMenu()
    }

    public func windowWillClose(_ notification: Notification) {
        didClose = true
        model.showsAdjustmentsPopover = false
        colorAdjustments.finish()
        colorAdjustments.cancelTasks()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        content.releaseColorPanel()
        model.cancelFlashes()
        windowLease?.end()
        windowLease = nil
        onClose?()
    }

    /// Keeps the edits at once, on this thread, before handing out a drag.
    public func keepNow() {
        content.canvas.commitPendingEdits()
        supersededKeepsThrough = keepSequence
        let document = session.document
        guard session.hasUnkeptChanges, let rendered = renderNow(document) else { return }
        _ = keep(rendered)
    }

    // MARK: Actions

    /// Says why something asked for was not done, where a beep alone looked like a button that does nothing: in words
    /// by the pointer where the app gives the way, else the beep, and the words to VoiceOver.
    private func sayCouldNot(_ sentence: String) {
        guard let tell = actions.tell else {
            NSSound.beep()
            VoiceOver.announce(sentence, from: content.canvas)
            return
        }
        tell(sentence)
    }

    /// Copies the picture as it is now; the toolbar and Return close only after a successful clipboard write.
    /// Command-C keeps the window open unless Settings close it. A picture that couldn't be copied leaves the window open and says so.
    @discardableResult
    func copy(thenClose: Bool = false) -> Task<Void, Never> {
        guard !content.canvas.isDragging else { return Task {} }
        content.canvas.commitPendingEdits()
        let document = session.document
        let copied = orderedKeep { [self] sequence in
            guard let rendered = await render(document) else {
                sayCouldNot(String(localized: "The picture couldn’t be copied.", bundle: .module))
                return false
            }
            let copied: Bool
            if let copy = actions.copy {
                copied = await copy(rendered.image, rendered.png, rendered.document.scale)
            } else {
                copied = PasteboardWriter.write(png: rendered.png, image: rendered.image)
            }
            guard copied else {
                sayCouldNot(String(localized: "The picture couldn’t be copied.", bundle: .module))
                return false
            }
            if !thenClose { model.flashCopied() }
            // When closing immediately, post from the app so tearing down the window does not cut off VoiceOver.
            VoiceOver.announce(String(localized: "Copied", bundle: .module), from: thenClose ? nil : content.canvas)
            if !confirmsSaveOnClose, keep(rendered, sequence: sequence) == nil, session.document == document {
                sayCouldNot(String(localized: "Your edits couldn’t be saved.", bundle: .module))
                return false
            }
            return true
        }
        return startOutput(thenClose: thenClose) { await copied.value }
    }

    fileprivate var combinesSaveAndCopy: Bool {
        !confirmsSaveOnClose && session.toolPreferences.replacesSavedCopy && actions.prepareSaveAndCopy != nil
    }

    private func copyFromCanvas() {
        if combinesSaveAndCopy { save() }
        else { copy(thenClose: session.toolPreferences.closesAfterCopyOrSave) }
    }

    func save() {
        if combinesSaveAndCopy, let prepare = actions.prepareSaveAndCopy {
            save(using: prepare())
        } else {
            save(using: actions.save)
        }
    }

    @discardableResult
    private func startOutput(thenClose: Bool = false, _ operation: @escaping @MainActor () async -> Bool) -> Task<Void, Never> {
        let id = UUID()
        closeAfterOutputRevision = thenClose ? session.documentRevision : nil
        let task = Task {
            let succeeded = await operation()
            pendingOutputs[id] = nil
            guard succeeded, !Task.isCancelled else {
                closeAfterOutputRevision = nil
                if closing != nil { outputFailedDuringClose = true }
                return
            }
            if pendingOutputs.isEmpty { closeAfterOutputIfNeeded() }
        }
        pendingOutputs[id] = task
        return task
    }

    /// Only the editor and revision that requested the output may close. A crop or drag in
    /// progress may not have changed the document yet. Leave it for the user to finish.
    private func closeAfterOutputIfNeeded() {
        guard let revision = closeAfterOutputRevision else { return }
        closeAfterOutputRevision = nil
        guard session.documentRevision == revision, !session.isInLiveChange, session.tool != .crop else { return }
        guard !content.canvas.isDragging, !content.canvas.isEditingText else { return }
        guard !didClose, closing == nil, pendingKeep == nil else { return }
        guard let window, window.attachedSheet == nil else { return }
        if let selected = window.tabGroup?.selectedWindow, selected !== window { return }
        window.performClose(nil)
    }

    private func save(using saveFile: @escaping (URL) async -> URL?, saveAs: Bool = false) {
        guard !content.canvas.isDragging else { return }
        content.canvas.commitPendingEdits()
        let kind: EditorSaveFeedback = confirmsSaveOnClose ? .image : .capture
        let document = session.document
        let write = confirmsSaveOnClose ? nil : exportAndKeep(document, forHandOver: true)
        model.clearSaveFeedback()
        startOutput(thenClose: session.toolPreferences.closesAfterCopyOrSave) { [self] in
            let picture: URL?
            if let write {
                picture = await write.value.flatMap { handOverHistory($0, for: document, matchingRevision: nil, applyFormat: false) }
            } else {
                picture = await prepareProjectSnapshot(document)
            }
            guard let picture else {
                sayCouldNot(String(localized: "The picture couldn’t be saved.", bundle: .module))
                return false
            }
            // A save that failed has said why already, and one that was cancelled (Escape in the name alert) did not mean
            // to save: neither is said again here.
            if kind == .image, let export = actions.exportProjectImage {
                guard await export(picture, Double(document.scale), saveAs) != nil else { return false }
            } else {
                guard await saveFile(picture) != nil else { return false }
            }
            acknowledge(kind, written: document)
            return true
        }
    }

    /// The in-place project write is explicit. The existing Save key continues to export an image.
    @objc public func saveCurrentProject(_ sender: Any?) {
        guard canSaveCurrentProject else { return }
        content.canvas.commitPendingEdits()
        guard session.hasUnkeptChanges else { return }
        let document = session.document
        model.clearSaveFeedback()
        model.isWritingProject = true
        let write = exportAndKeep(document)
        startOutput { [self] in
            defer { model.isWritingProject = false }
            guard await write.value != nil else {
                sayCouldNot(String(localized: "Your edits couldn’t be saved.", bundle: .module))
                return false
            }
            acknowledge(.project, written: document)
            return true
        }
    }

    fileprivate var canSaveCurrentProject: Bool {
        confirmsSaveOnClose && !model.isWritingProject && !didClose && closing == nil && window?.attachedSheet == nil
            && (session.hasUnkeptChanges || session.tool == .crop || content.canvas.isEditingText)
    }

    private func acknowledge(_ output: EditorSaveFeedback, written document: AnnotationDocument) {
        let message = model.flashSaved(output, current: session.document == document)
        VoiceOver.announce(message, from: content.canvas)
    }

    var offersSaveAs: Bool { actions.saveAs != nil }

    var offersPin: Bool { actions.pin != nil }

    var offersRecognizeText: Bool { actions.recognizeText != nil }

    /// Pins the picture as it looks now, its edits kept in the capture first, as Copy keeps them. The window stays open.
    @discardableResult
    func pin() -> Task<Void, Never> {
        guard !content.canvas.isDragging else { return Task {} }
        content.canvas.commitPendingEdits()
        let document = session.document
        return orderedKeep { [self] sequence in
            guard let pin = actions.pin else { return }
            guard let rendered = await render(document) else {
                return sayCouldNot(String(localized: "The picture couldn’t be pinned.", bundle: .module))
            }
            let kept = confirmsSaveOnClose ? false : keep(rendered, sequence: sequence) != nil
            pin(rendered.image, rendered.document.scale, kept)
        }
    }

    /// Uploads the capture with its edits kept in it, to the default destination (nil) or the one chosen, as a card's
    /// Upload does. Edits that can't be kept upload nothing, since the file would not show them.
    @discardableResult
    func upload(to destination: UUID? = nil) -> Task<Void, Never> {
        guard !content.canvas.isDragging else { return Task {} }
        content.canvas.commitPendingEdits()
        let revision = session.documentRevision
        let target = actions.uploadDestination?(destination)
        return Task { [self] in
            guard actions.uploadPrepared != nil || actions.upload != nil, !didClose, !Task.isCancelled else { return }
            guard !actions.isUploading() else {
                return sayCouldNot(String(localized: "This capture is already uploading.", bundle: .module))
            }
            guard canShare(revision),
                  let file = await prepareFileForHandOver(applyFormat: false, matchingRevision: revision),
                  !didClose, !Task.isCancelled, !actions.isUploading(),
                  canShare(revision) else {
                return sayCouldNot(String(localized: "The picture couldn’t be uploaded.", bundle: .module))
            }
            guard let upload = actions.uploadPrepared else {
                actions.upload?(file, destination)
                return
            }
            guard let target, destination == nil || target.id == destination,
                  let stamp = RegularFileStamp(file) else {
                return sayCouldNot(String(localized: "The picture couldn’t be uploaded.", bundle: .module))
            }
            let token = UploadSourceVersion.screenshot(UUID())
            let source: @MainActor () -> UploadSourceVersion = { [weak self] in
                guard let self, canShare(revision),
                      (confirmsSaveOnClose || historyFileIsCurrent),
                      RegularFileStamp(file) == stamp else { return .unavailable }
                return token
            }
            let valid: @MainActor () -> Bool = { [weak self] in
                source() == token && self?.actions.uploadDestination?(destination) == target
            }
            guard valid() else {
                return sayCouldNot(String(localized: "The picture couldn’t be uploaded.", bundle: .module))
            }
            upload(PreparedUpload(file: file, destinationID: target.id, sourceVersion: source, whileAuthorized: valid))
        }
    }

    /// Opens the OCR panel on the rendered capture.
    @discardableResult
    func recognizeText() -> Task<Void, Never> {
        content.canvas.commitPendingEdits()
        let document = session.document
        return Task {
            guard let recognizeAction = actions.recognizeText else { return }
            guard let image = await AnnotationRenderer.render(document, base: session.base) else {
                sayCouldNot(String(localized: "The picture’s text couldn’t be read.", bundle: .module))
                return
            }
            recognizeAction(image, document.scale, window?.title ?? "")
        }
    }

    /// Switches to Background mode and opens the Adjust popover scrolled/focused on Watermark.
    func showWatermark() {
        content.canvas.endEditing()
        content.showWatermarkAdjustments()
    }

    /// Offers the capture to the system's share menu, its edits kept, in the format Settings choose, as a card's
    /// Share… does. It comes down where the pointer is in the window, or from the middle.
    func share() {
        guard !content.canvas.isDragging else { return }
        content.canvas.commitPendingEdits()
        let revision = session.documentRevision
        Task {
            guard let file = await fileForSharing(matching: revision) else {
                return sayCouldNot(String(localized: "The picture couldn’t be shared.", bundle: .module))
            }
            guard let window, let view = window.contentView else { return }
            let pointer = view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            let anchor = view.bounds.contains(pointer) ? pointer : CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            NSSharingServicePicker(items: [file]).show(relativeTo: CGRect(origin: anchor, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }

    /// The file to share, with the edits kept in it first (or rendered to the preview file for external projects);
    /// nil when they could not be kept or rendered.
    func fileForSharing() async -> URL? {
        content.canvas.commitPendingEdits()
        return await fileForSharing(matching: session.documentRevision)
    }

    private func canShare(_ revision: UInt64) -> Bool {
        !didClose && !content.canvas.isDragging && !content.canvas.isEditingText
            && !session.isInLiveChange && session.documentRevision == revision
    }

    private func fileForSharing(matching revision: UInt64) async -> URL? {
        guard canShare(revision),
              let output = await prepareFileForHandOver(applyFormat: true, matchingRevision: revision),
              !Task.isCancelled, canShare(revision) else { return nil }
        return output
    }

    /// Asks where to save a copy of the picture as it looks now, and in what format and how, then saves it there. The
    /// marks are kept first, as Save keeps them.
    func saveAs() {
        guard let saveAs = actions.saveAs else { return }
        save(using: saveAs, saveAs: true)
    }

    /// Saves a copy of the capture as it was taken and every mark as a project file, which the editor
    /// opens again with the marks editable. The window goes on editing what it edited before.
    func saveProject() {
        content.canvas.commitPendingEdits()
        let document = session.document
        model.clearSaveFeedback()
        startOutput { [self] in await saveProjectCopy(document) != nil }
    }

    private func saveProjectCopy(_ document: AnnotationDocument) async -> AnnotationDocument? {
        guard let window, window.attachedSheet == nil else { return nil }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [AnnotationProject.contentType]
        panel.nameFieldStringValue = (window.title as NSString).appendingPathExtension(AnnotationProject.fileExtension) ?? window.title
        panel.message = document.redactedRects.isEmpty
            ? String(localized: "A project opens again with every mark still editable.", bundle: .module)
            : String(localized: "The project includes the original image. Export an image to share the redacted result.", bundle: .module)
        let project = AnnotationProject(capture: session.base, document: document)
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        do {
            try await Self.write(project, to: url)
            acknowledge(.projectCopy, written: project.document)
            return project.document
        } catch {
            _ = await NSAlert(error: error).beginSheetModal(for: window)
            return nil
        }
    }

    /// Prints the capture as it looks now, the print panel coming down from the window. The edits stay unkept,
    /// as they would were the window left open.
    @discardableResult
    func printCapture(
        fallback: @escaping @MainActor (CGImage, CGFloat, String, NSWindow?) -> Void = ImagePrinter.print
    ) -> Task<Void, Never> {
        content.canvas.commitPendingEdits()
        let document = session.document
        return Task {
            guard let image = await AnnotationRenderer.render(document, base: session.base) else {
                return sayCouldNot(String(localized: "The picture couldn’t be printed.", bundle: .module))
            }
            let printAction = actions.print ?? fallback
            printAction(image, document.scale, window?.title ?? "", window)
        }
    }

    /// Writes a project off the main actor: its capture is encoded as PNG.
    @concurrent
    private static func write(_ project: AnnotationProject, to url: URL) async throws {
        try project.write(to: url)
    }

    // MARK: Picture

    /// Asks for the size to scale the picture to, on a sheet on the window; scaling it, with its marks, is
    /// one undo step.
    private func presentImageSize() {
        guard let window, window.attachedSheet == nil else { return }
        let model = ImageSizeModel(document: content.canvas.documentForImageSize)
        let view = ImageSizeView(
            model: model,
            resize: { [weak self] in self?.finishImageSize(model, resizing: true) },
            cancel: { [weak self] in self?.finishImageSize(model, resizing: false) }
        )
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: hosting)
        sheet.title = String(localized: "Image Size", bundle: .module)
        sheet.styleMask = [.titled]
        imageSizeSheet = sheet
        window.beginSheet(sheet)
    }

    private func finishImageSize(_ model: ImageSizeModel, resizing: Bool) {
        guard let sheet = imageSizeSheet else { return }
        imageSizeSheet = nil
        window?.endSheet(sheet)
        if resizing, model.canResize { content.canvas.resizePicture(to: model.sizing.size) }
    }

    /// The file to drag out, with the edits kept in it first (or rendered to the preview file for external projects).
    func fileForDragging() -> URL? {
        guard !content.canvas.isDragging else { return nil }
        content.canvas.commitPendingEdits()
        if confirmsSaveOnClose {
            let document = session.document
            if !previewMatches(document) {
                guard let rendered = renderNow(document), writePreview(rendered) else { return nil }
            }
            return projectSnapshot().flatMap(actions.fileToHandOver)
        }
        supersededKeepsThrough = keepSequence
        let document = session.document
        let revision = session.documentRevision
        let protected = !document.redactedRects.isEmpty
        var picture: URL?
        if session.hasUnkeptChanges || protected {
            guard let rendered = renderNow(document), let file = keep(rendered) else { return nil }
            picture = protected ? snapshot(rendered.png, named: file) : file
        } else {
            picture = fileURL
        }
        guard let picture else { return nil }
        return handOverHistory(picture, for: document, matchingRevision: revision, applyFormat: true)
    }

    private func undoChanged() {
        let manager = content.canvas.activeUndoManager
        model.canUndo = manager.canUndo
        model.canRedo = manager.canRedo
        window?.isDocumentEdited = session.hasUnkeptChanges
    }

    fileprivate func updateWindowSubtitle() {
        if let message = model.saveMessage {
            window?.subtitle = message
            return
        }
        let output = (session.backdropLayout?.output ?? session.document.canvas.standardized).integral
        window?.subtitle = String(localized: "\(Int(output.width)) × \(Int(output.height)) px", bundle: .module)
    }

    /// Re-renders `DragOutHandle`'s thumbnail off the main actor after edits settle so toolbar and drag previews stay in sync.
    private func scheduleThumbnailRefresh() {
        let revision = session.documentRevision
        guard thumbnailRevision != revision else { return }
        thumbnailRevision = revision
        thumbnailTask?.cancel()
        thumbnailTask = nil
        let document = session.document
        if document.isEmpty {
            if model.thumbnail !== session.picture { model.thumbnail = session.picture }
            return
        }
        if !document.redactedRects.isEmpty { model.thumbnail = nil }
        let base = session.base
        thumbnailTask = Task { [weak self] in
            guard let thumb = await Self.renderThumbnail(document, base: base) else { return }
            guard !Task.isCancelled, let self, self.session.documentRevision == revision else { return }
            self.model.thumbnail = thumb
        }
    }

    @concurrent
    private static func renderThumbnail(_ document: AnnotationDocument, base: CGImage) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return AnnotationRenderer.flatten(document, base: base, maximumSide: 128)
    }

    private func prepareFileForHandOver(applyFormat: Bool, matchingRevision: UInt64) async -> URL? {
        guard session.documentRevision == matchingRevision else { return nil }
        let document = session.document
        if !confirmsSaveOnClose {
            guard let picture = await exportAndKeep(document, forHandOver: true, matchingRevision: matchingRevision).value,
                  let file = handOverHistory(picture, for: document, matchingRevision: matchingRevision, applyFormat: applyFormat) else { return nil }
            return file
        }
        let picture = await prepareProjectSnapshot(document, matchingRevision: matchingRevision)
        return handOver(picture, applyFormat: applyFormat)
    }

    /// Export writes the clicked picture even if editing continues. Share and Upload
    /// require that same revision to still be visible at the handoff.
    private func prepareProjectSnapshot(_ document: AnnotationDocument, matchingRevision: UInt64? = nil) async -> URL? {
        guard !didClose, !Task.isCancelled else { return nil }
        if !previewMatches(document) {
            guard let rendered = await render(document), !didClose, !Task.isCancelled else { return nil }
            if let matchingRevision, session.documentRevision != matchingRevision { return nil }
            if session.document != document {
                // A newer export may already own the preview.
                guard let fileURL else { return nil }
                return snapshot(rendered.png, named: fileURL, in: fileURL.deletingLastPathComponent())
            }
            guard writePreview(rendered) else { return nil }
        }
        return projectSnapshot()
    }

    private func handOver(_ file: URL?, applyFormat: Bool) -> URL? {
        guard let file else { return nil }
        return applyFormat ? actions.fileToHandOver(file) : file
    }

    private var historyFileIsCurrent: Bool {
        guard let fileURL else { return false }
        if let validate = actions.isCurrentHistoryFile { return validate(fileURL) }
        return RegularFileStamp(fileURL) == fileStamp
    }

    /// The queued keep may have been superseded by a later drag before its caller
    /// resumed. Check both the selected revision and the file around conversion.
    private func handOverHistory(
        _ picture: URL, for document: AnnotationDocument, matchingRevision: UInt64?, applyFormat: Bool
    ) -> URL? {
        func isCurrent() -> Bool {
            !didClose && !Task.isCancelled && session.keptDocument == document && historyFileIsCurrent
                && (matchingRevision == nil || session.documentRevision == matchingRevision)
        }
        let stamp = RegularFileStamp(picture)
        guard isCurrent(), let file = handOver(picture, applyFormat: applyFormat),
              isCurrent(), RegularFileStamp(picture) == stamp else { return nil }
        return file
    }

    private func updateZoomLabel() {
        let percent = Int((content.canvas.zoom * session.document.scale * 100).rounded())
        model.zoomLabel = "\(percent)%"
    }

    // MARK: Export

    /// The picture and the marks it was rendered from, which go together through the rendering and the copying: a
    /// mark made meanwhile is kept with a later picture, never as this one's marks.
    private struct RenderedCapture {
        let document: AnnotationDocument
        let image: CGImage
        let png: Data
    }

    private func previewMatches(_ document: AnnotationDocument) -> Bool {
        guard previewDocument == document, let fileURL, let fileStamp else { return false }
        return RegularFileStamp(fileURL) == fileStamp
    }

    private func writePreview(_ rendered: RenderedCapture) -> Bool {
        previewDocument = nil
        guard let fileURL, (try? rendered.png.write(to: fileURL, options: .atomic)) != nil,
              let stamp = RegularFileStamp(fileURL) else { return false }
        fileStamp = stamp
        previewDocument = rendered.document
        return true
    }

    private func projectSnapshot() -> URL? {
        guard let fileURL, let fileStamp, RegularFileStamp(fileURL) == fileStamp else { return nil }
        let directory = fileURL.deletingLastPathComponent().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let snapshot = directory.appending(path: fileURL.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try FileManager.default.copyItem(at: fileURL, to: snapshot)
            guard RegularFileStamp(fileURL) == fileStamp else { throw CocoaError(.fileReadUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        return snapshot
    }

    /// Even before an editor opens, the stored rendition and its editable marks can
    /// disagree. A redacted document leaves as freshly flattened pixels, in a unique
    /// folder covered by the usual exported-file cleanup and independent of later edits.
    private func snapshot(_ png: Data, named source: URL, in folder: URL? = nil) -> URL? {
        let directory = (folder ?? handoffFolder).appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = directory.appending(path: source.deletingPathExtension().lastPathComponent + ".png")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: file, options: .withoutOverwriting)
            return file
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    private func exportScale(_ document: AnnotationDocument) -> Double? {
        usesFallbackScale ? nil : Double(document.scale)
    }

    private func renderNow(_ document: AnnotationDocument) -> RenderedCapture? {
        guard let image = AnnotationRenderer.flatten(document, base: session.base),
              let png = try? ImageExporter.encoded(image, as: .png, pixelsPerPoint: exportScale(document)) else { return nil }
        return RenderedCapture(document: document, image: image, png: png)
    }

    private func render(_ document: AnnotationDocument) async -> RenderedCapture? {
        guard let image = await AnnotationRenderer.render(document, base: session.base),
              let png = try? await ImageExporter.encode(image, as: .png, pixelsPerPoint: exportScale(document)) else { return nil }
        return RenderedCapture(document: document, image: image, png: png)
    }

    /// Renders and keeps the current edits; the capture's file, unchanged when there was nothing to keep, or nil
    /// when they could not be kept.
    private func exportAndKeep(
        _ document: AnnotationDocument, forHandOver: Bool = false, matchingRevision: UInt64? = nil
    ) -> Task<URL?, Never> {
        orderedKeep { [self] sequence in
            if let matchingRevision, session.documentRevision != matchingRevision { return nil }
            let protected = forHandOver && !document.redactedRects.isEmpty
            if !protected, session.keptDocument == document {
                return confirmsSaveOnClose || historyFileIsCurrent ? fileURL : nil
            }
            guard let rendered = await render(document) else { return nil }
            if let matchingRevision, session.documentRevision != matchingRevision { return nil }
            guard let file = keep(rendered, sequence: sequence) else { return nil }
            return protected ? snapshot(rendered.png, named: file) : file
        }
    }

    private func orderedKeep<Value: Sendable>(_ operation: @escaping @MainActor (UInt64) async -> Value) -> Task<Value, Never> {
        let previous = pendingKeep
        keepSequence &+= 1
        let sequence = keepSequence
        let task = Task {
            await previous?.value
            defer { if keepSequence == sequence { pendingKeep = nil } }
            return await operation(sequence)
        }
        pendingKeep = Task { _ = await task.value }
        return task
    }

    private func keep(_ rendered: RenderedCapture, sequence: UInt64? = nil) -> URL? {
        guard !didClose else { return nil }
        if !confirmsSaveOnClose, fileURL != nil, !historyFileIsCurrent { return nil }
        guard session.keptDocument != rendered.document else { return fileURL }
        if let sequence, sequence <= supersededKeepsThrough { return nil }
        previewDocument = nil
        guard let url = actions.keep(rendered.document, rendered.png, rendered.image) else { return nil }
        fileURL = url
        fileStamp = RegularFileStamp(url)
        if confirmsSaveOnClose { previewDocument = rendered.document }
        session.markKept(rendered.document)
        return url
    }

    // MARK: File menu

    /// ⇧⌘P, as on a card.
    @objc public func pinToScreen(_ sender: Any?) {
        pin()
    }

    /// ⇧⌘U, as on a card: to the default destination.
    @objc public func uploadCapture(_ sender: Any?) {
        upload()
    }

    @objc public func shareCapture(_ sender: Any?) {
        share()
    }

    @objc public func showColorAdjustments(_ sender: Any?) {
        model.showsAdjustmentsPopover.toggle()
    }

    /// Forward menu actions to the canvas even when focus sits on the window or a toolbar/capsule button,
    /// while leaving inline text editors free to handle their own standard Edit commands.
    public override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if !(window?.firstResponder is NSText), content.canvas.responds(to: action) {
            return content.canvas
        }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

extension AnnotationEditorWindowController: NSMenuItemValidation {
    /// Pin to Screen while the editor offers it, and Upload once a destination is set up, as cards offer it, except while
    /// the capture is uploading.
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(saveCurrentProject(_:)): canSaveCurrentProject
        case #selector(shareCapture(_:)): !content.canvas.isDragging
        case #selector(pinToScreen(_:)): offersPin && !content.canvas.isDragging
        case #selector(uploadCapture(_:)): (actions.uploadPrepared != nil || actions.upload != nil)
            && actions.uploadMenu().hasDefault && !actions.isUploading() && !content.canvas.isDragging
        default: true
        }
    }
}

enum EditorSaveFeedback {
    case capture, image, project, projectCopy

    func message(current: Bool) -> String {
        switch self {
        case .capture: String(localized: "Saved", bundle: .module)
        case .image: current ? String(localized: "Image Exported", bundle: .module)
                             : String(localized: "Earlier Image Exported", bundle: .module)
        case .project: current ? String(localized: "Project Saved", bundle: .module)
                               : String(localized: "Earlier Project Version Saved", bundle: .module)
        case .projectCopy: String(localized: "Project Copy Saved", bundle: .module)
        }
    }
}

@MainActor
@Observable
final class EditorModel {
    var canUndo = false
    var canRedo = false
    var zoomLabel = "100%"
    var copied = false
    var isProject = false
    var isWritingProject = false
    private(set) var saved: EditorSaveFeedback?
    private(set) var saveMessage: String?
    /// Whether the canvas is locked, for the Picture menu's check.
    var locksCanvas = false
    /// Whether the document has edits that can be reverted back to the original capture.
    var canRevertToOriginal = false
    /// Whether the document has active color adjustments or an image filter.
    var hasColorAdjustments = false
    /// Whether the Color Adjustments & Image Filters popover is shown.
    var showsAdjustmentsPopover = false
    /// Whether any marks are selected, for the Arrange menu items.
    var hasSelection = false
    /// What Save Options offers for uploading.
    var uploadMenu: UploadMenu = .hidden
    /// The picture the drag-out handle shows.
    var thumbnail: CGImage?
    @ObservationIgnored weak var controller: AnnotationEditorWindowController?
    @ObservationIgnored private var copiedReset: Task<Void, Never>?
    @ObservationIgnored private var savedReset: Task<Void, Never>?

    func flashCopied() {
        copied = true
        copiedReset = resetFeedback(replacing: copiedReset) { [weak self] in self?.copied = false }
    }

    /// The checkmark describes the picture on screen. An earlier version still
    /// gets its own subtitle and announcement without marking newer edits saved.
    func flashSaved(_ output: EditorSaveFeedback, current: Bool) -> String {
        let message = output.message(current: current)
        saved = current ? output : nil
        saveMessage = message
        controller?.updateWindowSubtitle()
        savedReset = resetFeedback(replacing: savedReset) { [weak self] in self?.clearSaveFeedback() }
        return message
    }

    func clearSaveFeedback() {
        guard saveMessage != nil else { return }
        savedReset?.cancel()
        savedReset = nil
        saved = nil
        saveMessage = nil
        controller?.updateWindowSubtitle()
    }

    func cancelFlashes() {
        copiedReset?.cancel()
        copiedReset = nil
        savedReset?.cancel()
        savedReset = nil
    }
}

struct EditorView: View {
    @Bindable var model: EditorModel
    let content: EditorContentView
    let colorAdjustments: ColorAdjustmentsModel

    static var copyActionTitle: String { String(localized: "Copy & Close", bundle: .module) }
    /// Copy & Close's tag, naming the key that copies without closing as Settings › Shortcuts has it.
    static var copyActionHelp: String { copyActionHelp(copyKey: keyCopyingWithoutClosing()) }
    static var copyWithoutClosingTitle: String { copyWithoutClosingTitle(copyKey: keyCopyingWithoutClosing()) }
    static var saveActionHelp: String { saveActionHelp(saveKey: EditorShortcuts.shared.key(for: .save)) }

    static func exportActionHelp(saveKey: EditorKey?) -> String {
        saveKey.map { String(localized: "Export Image (\($0.displayString))", bundle: .module) }
            ?? String(localized: "Export Image", bundle: .module)
    }

    /// Copy's key while it leaves the window open; none once Settings have it close the window.
    static func keyCopyingWithoutClosing(_ preferences: EditorToolPreferences = .shared) -> EditorKey? {
        preferences.closesAfterCopyOrSave || preferences.replacesSavedCopy ? nil : EditorShortcuts.shared.key(for: .copy)
    }

    static func copyActionHelp(copyKey: EditorKey?) -> String {
        copyKey.map { String(localized: "Copy the edited capture and close this window (Return). Press \($0.displayString) to copy without closing.", bundle: .module) }
            ?? String(localized: "Copy the edited capture and close this window (Return).", bundle: .module)
    }

    static func copyWithoutClosingTitle(copyKey: EditorKey?) -> String {
        copyKey.map { String(localized: "Copy Without Closing (\($0.displayString))", bundle: .module) }
            ?? String(localized: "Copy Without Closing", bundle: .module)
    }

    static func saveActionHelp(saveKey: EditorKey?) -> String {
        saveKey.map { String(localized: "Save a Copy (\($0.displayString))", bundle: .module) }
            ?? String(localized: "Save a Copy", bundle: .module)
    }

    private var saveHelp: String {
        if model.isProject { return Self.exportActionHelp(saveKey: EditorShortcuts.shared.key(for: .save)) }
        if model.controller?.combinesSaveAndCopy == true {
            return String(localized: "Save & Copy", bundle: .module)
        }
        return Self.saveActionHelp
    }

    var body: some View {
        EditorArea(content: content)
            .background(.background.secondary)
            .toolbar { toolbar }
    }

    /// What the Picture and zoom menus act on, as the canvas's own keys and menu items do.
    private var canvas: AnnotationCanvasView { content.canvas }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                canvas.undo(nil)
            } label: {
                Label { Text("Undo", bundle: .module) } icon: { Image(systemName: "arrow.uturn.backward") }
            }
            .disabled(!model.canUndo)
            .help(Text("Undo (⌘Z)", bundle: .module))
            Button {
                canvas.redo(nil)
            } label: {
                Label { Text("Redo", bundle: .module) } icon: { Image(systemName: "arrow.uturn.forward") }
            }
            .disabled(!model.canRedo)
            .help(Text("Redo (⇧⌘Z)", bundle: .module))
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                model.showsAdjustmentsPopover.toggle()
            } label: {
                Label {
                    Text("Adjust", bundle: .module)
                } icon: {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(model.hasColorAdjustments ? Color.accentColor : Color.primary)
                }
            }
            .help(Text("Color adjustments and image filters", bundle: .module))
            .accessibilityValue(model.hasColorAdjustments ? Text("Adjusted", bundle: .module) : Text("Default", bundle: .module))
            .popover(isPresented: $model.showsAdjustmentsPopover, arrowEdge: .bottom) {
                ColorAdjustmentsPopoverView(model: colorAdjustments)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { canvas.showImageSize(nil) } label: { Text("Image Size… (⌥⌘I)", bundle: .module) }
                Button { model.showsAdjustmentsPopover = true } label: { Text("Color & Filters…", bundle: .module) }
                Button { model.controller?.showWatermark() } label: { Text("Watermark…", bundle: .module) }
                Divider()
                Button { canvas.rotateLeft(nil) } label: { Text("Rotate Left (⌘L)", bundle: .module) }
                Button { canvas.rotateRight(nil) } label: { Text("Rotate Right (⌘R)", bundle: .module) }
                Button { canvas.flipHorizontal(nil) } label: { Text("Flip Horizontal", bundle: .module) }
                Button { canvas.flipVertical(nil) } label: { Text("Flip Vertical", bundle: .module) }
                Divider()
                Toggle(isOn: Binding(get: { model.locksCanvas }, set: { _ in canvas.toggleCanvasLock(nil) })) {
                    Text("Lock Canvas", bundle: .module)
                }
                Divider()
                Menu {
                    Button { canvas.bringToFront(nil) } label: { Text("Bring to Front (⇧⌘])", bundle: .module) }
                    Button { canvas.bringForward(nil) } label: { Text("Bring Forward (⌘])", bundle: .module) }
                    Button { canvas.sendBackward(nil) } label: { Text("Send Backward (⌘[)", bundle: .module) }
                    Button { canvas.sendToBack(nil) } label: { Text("Send to Back (⇧⌘[)", bundle: .module) }
                } label: {
                    Text("Arrange", bundle: .module)
                }
                .disabled(!model.hasSelection)
                Divider()
                Button { canvas.revertToOriginal(nil) } label: { Text("Revert to Original", bundle: .module) }
                    .disabled(!model.canRevertToOriginal)
            } label: {
                // crop.rotate, not rotate.right: its frame sits on the glyph's center, where rotate.right's square
                // sits low and right of its corner arrow and so looks off-center beside the menu's arrow.
                Label { Text("Picture", bundle: .module) } icon: { Image(systemName: "crop.rotate") }
            }
            .help(Text("Resize, turn, or flip the picture", bundle: .module))
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { canvas.zoomToFit() } label: { Text("Zoom to Fit (⌘0)", bundle: .module) }
                Button { canvas.zoomToActualSize() } label: { Text("Actual Size (⌘1)", bundle: .module) }
                Divider()
                Button { canvas.zoomIn() } label: { Text("Zoom In (⌘+)", bundle: .module) }
                Button { canvas.zoomOut() } label: { Text("Zoom Out (⌘−)", bundle: .module) }
            } label: {
                Text(verbatim: model.zoomLabel).monospacedDigit()
            }
            .fixedSize()
            .help(Text("Zoom", bundle: .module))
            .accessibilityLabel(Text("Zoom, \(model.zoomLabel)", bundle: .module))
        }
        ToolbarItem(placement: .primaryAction) {
            let size = DragOutHandle.size(of: model.thumbnail)
            DragOutHandle(model: model)
                .frame(width: size.width, height: size.height)
                // Room on each side, so the picture clears the group's rounded end and Save's highlight.
                .padding(.horizontal, 6)
                .help(Text("Drag the capture into another app", bundle: .module))
                .accessibilityLabel(Text("Drag Capture", bundle: .module))
        }
        if model.isProject {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.controller?.saveCurrentProject(nil)
                } label: {
                    Label {
                        Text("Save Project", bundle: .module)
                    } icon: {
                        Image(systemName: model.saved == .project ? "checkmark" : "externaldrive")
                    }
                }
                .disabled(model.controller?.canSaveCurrentProject != true)
                .help(Text("Save Project", bundle: .module))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            let succeeded = model.saved == .capture || model.saved == .image
            Button {
                model.controller?.save()
            } label: {
                Label {
                    if model.isProject {
                        Text("Export Image", bundle: .module)
                    } else if succeeded {
                        Text("Saved", bundle: .module)
                    } else if model.controller?.combinesSaveAndCopy == true {
                        Text("Save & Copy", bundle: .module)
                    } else {
                        Text("Save", bundle: .module)
                    }
                } icon: {
                    Image(systemName: succeeded ? "checkmark" : "square.and.arrow.down")
                }
            }
            .help(Text(verbatim: saveHelp))
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if model.controller?.offersSaveAs == true {
                    Button {
                        model.controller?.saveAs()
                    } label: {
                        model.isProject ? Text("Export Image As… (⇧⌘S)", bundle: .module) : Text("Save As… (⇧⌘S)", bundle: .module)
                    }
                }
                Button {
                    model.controller?.saveProject()
                } label: {
                    Text("Save a Copy as Project… (⌥⇧⌘S)", bundle: .module)
                }
                Divider()
                Button {
                    model.controller?.copy(thenClose: false)
                } label: {
                    Text(verbatim: Self.copyWithoutClosingTitle)
                }
                Divider()
                if model.controller?.offersPin == true {
                    Button {
                        model.controller?.pin()
                    } label: {
                        Text("Pin to Screen (⇧⌘P)", bundle: .module)
                    }
                }
                if model.controller?.offersRecognizeText == true {
                    Button {
                        model.controller?.recognizeText()
                    } label: {
                        Text("Recognize Text…", bundle: .module)
                    }
                }
                Button {
                    model.controller?.share()
                } label: {
                    Text("Share…", bundle: .module)
                }
                // Upload, and Upload To with several destinations, as on a card; nothing before one is set up.
                switch model.uploadMenu {
                case .hidden:
                    EmptyView()
                case .upload:
                    Button {
                        model.controller?.upload()
                    } label: {
                        Text("Upload (⇧⌘U)", bundle: .module)
                    }
                case .uploadWithChoice(let targets):
                    if let target = model.uploadMenu.defaultTarget {
                        Button {
                            model.controller?.upload()
                        } label: {
                            Text("Upload to \(target.name) (⇧⌘U)", bundle: .module)
                        }
                    }
                    Menu {
                        ForEach(targets) { target in
                            Button { model.controller?.upload(to: target.id) } label: {
                                if target.isDefault { Label(target.name, systemImage: "checkmark") } else { Text(verbatim: target.name) }
                            }
                        }
                    } label: {
                        Text("Upload To", bundle: .module)
                    }
                }
                Divider()
                Button {
                    model.controller?.printCapture()
                } label: {
                    Text("Print… (⌘P)", bundle: .module)
                }
            } label: {
                Label {
                    Text("More Actions", bundle: .module)
                } icon: {
                    Image(systemName: "chevron.down")
                }
            }
            .menuIndicator(.hidden)
            .help(Text("More Actions", bundle: .module))
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                model.controller?.copy(thenClose: true)
            } label: {
                Label {
                    model.copied ? Text("Copied", bundle: .module) : Text(verbatim: Self.copyActionTitle)
                } icon: {
                    Image(systemName: model.copied ? "checkmark" : "doc.on.doc")
                }
                .labelStyle(.titleAndIcon)
            }
            .prominentGlassButtonStyle()
            .help(Text(verbatim: Self.copyActionHelp))
        }
    }
}

/// Hosts the AppKit working area in the SwiftUI window.
struct EditorArea: NSViewRepresentable {
    let content: EditorContentView

    func makeNSView(context: Context) -> EditorContentView { content }
    func updateNSView(_ nsView: EditorContentView, context: Context) {}
}

/// A small picture of the capture to drag into another app, as Quick Access cards are dragged.
struct DragOutHandle: NSViewRepresentable {
    let model: EditorModel

    /// The whole picture, at its own shape, fitted in 34 × 24 pt: a crop would hide the picture's edges.
    static func size(of picture: CGImage?) -> CGSize {
        let box = CGSize(width: 34, height: 24)
        guard let picture, picture.width > 0, picture.height > 0 else { return box }
        let scale = min(box.width / CGFloat(picture.width), box.height / CGFloat(picture.height))
        return CGSize(width: max(8, (CGFloat(picture.width) * scale).rounded()), height: max(8, (CGFloat(picture.height) * scale).rounded()))
    }

    func makeNSView(context: Context) -> DragOutView {
        let view = DragOutView()
        view.thumbnail = model.thumbnail
        view.prepare = { [weak model] in model?.controller?.fileForDragging() }
        return view
    }

    func updateNSView(_ nsView: DragOutView, context: Context) {
        if nsView.thumbnail !== model.thumbnail { nsView.thumbnail = model.thumbnail }
    }
}

final class DragOutView: NSView, NSDraggingSource, CaptureDragSource {
    var thumbnail: CGImage? {
        didSet { layer?.contents = thumbnail }
    }
    var prepare: (() -> URL?)?
    private var mouseDownPoint: CGPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = CGColor(gray: 0, alpha: 0.18)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    // The handle sits in the title bar, where a press on a see-through view drags the window instead of reaching it.
    override var mouseDownCanMoveWindow: Bool { false }

    // A press here starts a drag, even when the window is not yet key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
        // One try a press: a copy that can't be made is not made again, nor said again, at every move after it.
        mouseDownPoint = nil
        guard let url = prepare?() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
            ] as CFDictionary)
        }
        let image = preview.map { NSImage(cgImage: $0, size: bounds.size) } ?? NSImage()
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : []
    }
}

/// The editor's window: Escape closes it, as ⌘W does, once nothing in it has a use for the key.
private final class EditorWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard event.keyCode == 53, flags.isEmpty else { return super.keyDown(with: event) }
        guard !event.isARepeat, attachedSheet == nil, !(firstResponder is NSText),
              let canvas = (windowController as? AnnotationEditorWindowController)?.content.canvas else { return }
        // Tool and crop controls can have focus. Give the canvas its usual chance to cancel a draft
        // before performClose commits pending edits in the window delegate.
        if firstResponder !== canvas, canvas.handleKey(event) { return }
        guard !canvas.isDragging, !canvas.isEditingText, !canvas.session.isInLiveChange else { return }
        performClose(nil)
    }
}
