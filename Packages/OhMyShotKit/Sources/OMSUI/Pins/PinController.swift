import AppKit
import CryptoKit
import ImageIO
import OMSCore
import OMSDesign

/// Pins: things kept above every app's windows, for reference while working — a capture, a picture from
/// the clipboard or a file, or the clipboard's text or color. Each is its own small window: dragged to move, scrolled or pinched to
/// zoom, Option-scrolled to fade, moved with the arrows, closed with Escape, its close button, or a
/// middle click; its menu holds the rest. A locked pin lets every click through and is unlocked from the
/// menu bar. A pin keeps its own copy of the picture, so it outlives the capture's place in the history.
/// A picture's text can be selected in place with Live Text, as in Preview. While Settings brings pins back after a
/// relaunch, the pins open are kept on disk as they change (`PinArchive`) and open again at the next launch; a pin
/// left on no display when the displays change, or when it comes back, moves onto the nearest one.
public final class PinController {
    /// What is pinned and where it came from.
    public struct Pin {
        public let id: UUID
        public let content: Content
        public let origin: Origin
        /// When it was pinned: a capture whose file changed since holds a picture other than the pin's.
        public let pinnedAt: Date
        /// Its capture as the history kept it, a PNG: the pin's picture on the background the capture was put on, for a pin
        /// laid over the area it was taken from, which shows the capture without it. What the pin hands over in place of
        /// its capture's file. Nil for a pin that shows all of its picture.
        public let onBackground: Data?
        /// Whether handing the capture over requires its background, even when the saved background is missing.
        public let requiresBackground: Bool
        /// Identifies these pixels across relaunches and drag exports.
        public let imageRevision: UInt64
        /// Only for a file pin. Computed from the very bytes decoded for the window, and dropped on pixel edits.
        let sourceDigest: Data?
        /// Optional custom capture shortcut output profile captured at pin time.
        public let output: ScreenshotOutput?
        /// Optional custom capture shortcut clipboard format captured at pin time.
        public let clipboardFormat: ClipboardFormat?

        /// A failed manifest commit can roll the pin back after an export. Never reuse a sequential cache key
        /// for a different edit of those same starting pixels.
        static func newImageRevision(replacing previous: UInt64? = nil) -> UInt64 {
            var revision: UInt64
            repeat { revision = .random(in: (1 << 63)...UInt64.max) } while revision == previous
            return revision
        }

        init(
            id: UUID, content: Content, origin: Origin, pinnedAt: Date = .now, onBackground: Data? = nil, requiresBackground: Bool? = nil,
            imageRevision: UInt64 = 0, sourceDigest: Data? = nil, output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
        ) {
            self.id = id
            self.content = content
            self.origin = origin
            self.pinnedAt = pinnedAt
            self.onBackground = onBackground
            self.requiresBackground = requiresBackground ?? (onBackground != nil)
            self.imageRevision = imageRevision
            self.sourceDigest = sourceDigest
            self.output = output
            self.clipboardFormat = clipboardFormat
        }

        /// Whether a capture's file last written at `date` still holds the pin's picture: it was not written since.
        public func shows(fileChangedAt date: Date) -> Bool {
            date <= pinnedAt
        }

        public nonisolated static func pictureForHandOver(
            _ image: CGImage, onBackground: Data?, requiresBackground: Bool
        ) throws -> CGImage {
            guard let onBackground else {
                guard !requiresBackground else { throw ImageExporter.ExportError.cannotRead }
                return image
            }
            guard let source = CGImageSourceCreateWithData(onBackground as CFData, nil),
                  let read = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw ImageExporter.ExportError.cannotRead }
            return read
        }

        /// Read once so a replacement while the picture is decoding cannot become the version the pin trusts.
        @concurrent public nonisolated static func loadFile(
            at url: URL, fallbackScale: CGFloat
        ) async -> (picture: ImageLoader.Loaded, digest: Data)? {
            guard let bytes = try? Data(contentsOf: url), let picture = ImageLoader.load(data: bytes, fallbackScale: fallbackScale) else { return nil }
            return (picture, Data(SHA256.hash(data: bytes)))
        }

        /// Preserve an untouched file's format only when the independent copy actually contains the pinned bytes.
        /// A path can be replaced before the drop, even by a file of the same size and date.
        public func ownFile(in folder: URL = ExportedFiles.standardFolder) -> URL? {
            guard case .image(let image, let scale) = content else { return nil }
            let directory = folder.appending(path: "Pins", directoryHint: .isDirectory)
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if case .file(let url) = origin, let sourceDigest, pinnedAt != .distantPast,
                   (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   let bytes = try? Data(contentsOf: url), Data(SHA256.hash(data: bytes)) == sourceDigest {
                    let copy = directory.appending(path: url.lastPathComponent)
                    try ImageExporter.write(bytes, to: copy)
                    return copy
                }
                let copy = directory.appending(path: "OhMyShot Pin \(id.uuidString).png")
                try ImageExporter.write(ImageExporter.encoded(image, as: .png, pixelsPerPoint: Double(scale)), to: copy)
                return copy
            } catch {
                try? FileManager.default.removeItem(at: directory)
                return nil
            }
        }
    }

    public enum Content {
        /// A picture, at `scale` pixels per point.
        case image(CGImage, scale: CGFloat)
        case text(String)
        case color(PinColor)
    }

    public nonisolated enum Origin: Equatable, Codable, Sendable {
        /// A capture in the history.
        case capture(UUID)
        case file(URL)
        case clipboard
    }

    /// What a picture pin's menu does beyond the window itself; the composition root has the history,
    /// the editor, and the OCR panel. Text and color pins copy their own text and values.
    public struct Actions {
        /// Legacy notification with no completion; only `copyAsync` confirms a clipboard write.
        public var copy: (Pin) -> Void
        public var copyAsync: ((Pin) async -> Bool)?
        public var save: (Pin) -> Void
        public var saveAs: (Pin) -> Void
        public var annotate: (Pin) -> Void
        public var recognizeText: (Pin) -> Void
        public var translate: ((Pin) -> Void)?
        /// The file a picture pin hands over when Option-dragged into another app; nil when it could not be made, which
        /// the app says, and then nothing goes. Left out, the pin's own picture goes (`Pin.ownFile()`).
        public var fileForDrag: ((Pin) -> URL?)?

        public init(
            copy: @escaping (Pin) -> Void,
            save: @escaping (Pin) -> Void,
            saveAs: @escaping (Pin) -> Void,
            annotate: @escaping (Pin) -> Void,
            recognizeText: @escaping (Pin) -> Void,
            translate: ((Pin) -> Void)? = nil,
            fileForDrag: ((Pin) -> URL?)? = nil,
            copyAsync: ((Pin) async -> Bool)? = nil
        ) {
            self.copy = copy
            self.copyAsync = copyAsync
            self.save = save
            self.saveAs = saveAs
            self.annotate = annotate
            self.recognizeText = recognizeText
            self.translate = translate
            self.fileForDrag = fileForDrag
        }
    }

    /// Snapshot of a recently closed pin for bounded undo restoration.
    struct ClosedSnapshot {
        let record: PinArchive.Record
        let onBackground: Data?
        var png: Data?
        var encoding: Task<Data?, Never>?

        var byteCount: Int {
            let textBytes = if case .text(let text) = record.content { text.utf8.count } else { 0 }
            return textBytes + (png?.count ?? 0) + (onBackground?.count ?? 0)
        }
    }

    static let maxClosedPins = 5
    static let closedByteLimit = 24 * 1024 * 1024

    /// Pins opened, closed, hidden, shown, locked, or unlocked: what captures include and the menu bar's
    /// entries follow.
    public var onChange: (() -> Void)?
    /// Optional direct image translation hook for picture pins (fallback when `Actions.translate` is nil).
    public var onTranslate: ((CGImage) -> Void)?

    private let settings: SettingsStore
    private let actions: Actions
    /// Back to front, as they are stacked: a pin opened or clicked goes last.
    private var windows: [PinWindow] = []
    private var closedPins: [ClosedSnapshot] = []
    private(set) var pendingRestores: [UUID: Task<Void, Never>] = [:]
    var closedBytes: Int { closedPins.reduce(0) { $0 + $1.byteCount } }
    private let textReader = PinTextReader()
    private var windowLease: ActiveResources.Lease?
    public private(set) var areHidden = false
    private(set) var groups: [PinGroup] = []
    private let archive: PinArchive
    private var restoreRequest: UUID?
    let groupMenuTarget = StatusItemMenuTarget()
    /// Whether the pins are kept for the next launch, as Settings says; asked again when Settings changes.
    private var isKeeping: Bool
    /// The next write of what is kept, a moment after a change, so a whole drag or zoom writes once.
    private var pendingSave: Task<Void, Never>?

    public convenience init(settings: SettingsStore, actions: Actions) {
        self.init(settings: settings, actions: actions, archive: PinArchive())
    }

    init(settings: SettingsStore, actions: Actions, archive: PinArchive) {
        self.settings = settings
        self.actions = actions
        self.archive = archive
        isKeeping = settings.pinsComeBack
    }

    public var isEmpty: Bool { windows.isEmpty }
    public var count: Int { windows.count }
    public var hasLockedPins: Bool { windows.contains { $0.isLocked } }
    public var canRestoreClosedPin: Bool { !closedPins.isEmpty }

    /// The pins' windows, for captures to include as they are on screen: none while they are hidden or
    /// when Settings leaves pins out of captures.
    public var capturedWindowIDs: Set<CGWindowID> {
        guard settings.pinsAppearInCaptures, !areHidden else { return [] }
        return Set(windows.filter { !isHidden($0) }.map { CGWindowID($0.windowNumber) })
    }

    private var appearance: PinAppearance {
        PinAppearance(cornerRadius: CGFloat(settings.pinCornerRadius), shadow: settings.pinShadow, border: settings.pinBorder)
    }

    /// Pins `image`: over `area` (global points) at its own size when it came from there, else centered
    /// on the pointer's display. A scale below 1 is kept, for a picture resized to fewer pixels than points; one that is
    /// no scale at all is taken as 1. `onBackground` is its capture as kept, for a pin over the area without its background
    /// (`Pin.onBackground`).
    @discardableResult
    public func pin(
        _ image: CGImage, scale: CGFloat, origin: Origin, over area: CGRect? = nil, onBackground: Data? = nil,
        sourceDigest: Data? = nil, output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
    ) -> UUID {
        open(.image(image, scale: PinGeometry.pictureScale(scale, for: image)), origin: origin, over: area, onBackground: onBackground,
             sourceDigest: sourceDigest, output: output, clipboardFormat: clipboardFormat)
    }

    /// Pins text on a card, centered on the pointer's display.
    @discardableResult
    public func pin(text: String) -> UUID {
        open(.text(text), origin: .clipboard, over: nil)
    }

    /// Pins a color as a swatch with its value, centered on the pointer's display.
    @discardableResult
    public func pin(color: PinColor) -> UUID {
        open(.color(color), origin: .clipboard, over: nil)
    }

    private func open(
        _ content: Content, origin: Origin, over area: CGRect?, onBackground: Data? = nil,
        sourceDigest: Data? = nil, output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
    ) -> UUID {
        if areHidden { setHidden(false) }
        let size = PinWindow.baseSize(of: content)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var placed = PinGeometry.initialFrame(size: size, requested: area, visible: visible)
        // Pins from elsewhere step aside from one already in their place, staying inside the screen.
        if area == nil {
            placed.frame = PinGeometry.cascaded(placed.frame, avoiding: windows.map(\.frame), in: visible)
        }
        let pin = Pin(id: UUID(), content: content, origin: origin, onBackground: onBackground,
                      sourceDigest: sourceDigest, output: output, clipboardFormat: clipboardFormat)
        let window = add(pin, frame: placed.frame, zoom: placed.zoom)
        window.show()
        if isKeeping, case .image(let image, _) = content { archive.keepPicture(image, onBackground: onBackground, id: pin.id) }
        VoiceOver.announce(String(localized: "Pinned.", bundle: .module), from: window, priority: .medium)
        changed()
        return pin.id
    }

    /// A pin's window, not yet shown, in front of the others once it is.
    private func add(_ pin: Pin, frame: CGRect, zoom: CGFloat, opacity: CGFloat = 1, groupID: UUID? = nil) -> PinWindow {
        let window = PinWindow(pin: pin, frame: frame, zoom: zoom, opacity: opacity, appearance: appearance, actions: actions, textReader: textReader)
        window.groupController = self
        if let groupID, group(id: groupID) != nil { window.groupID = groupID }
        window.onClose = { [weak self] in self?.requestClose([$0], all: false) }
        window.onCloseAll = { [weak self] in self?.requestCloseAll() }
        window.onChange = { [weak self] in self?.changed() }
        window.onAdjust = { [weak self] in self?.scheduleSave() }
        window.onImageUpdated = { [weak self] updated in
            guard let self else { return }
            if self.isKeeping, case .image(let image, _) = updated.pin.content {
                self.archive.keepPicture(image, onBackground: updated.pin.onBackground, id: updated.pin.id, revision: updated.pin.imageRevision)
                self.scheduleSave()
            }
        }
        window.onRaise = { [weak self] in self?.raise($0) }
        window.onTranslateImage = { [weak self] image in self?.onTranslate?(image) }
        window.hasTranslateImageHandler = { [weak self] in self?.onTranslate != nil }
        windows.append(window)
        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        return window
    }

    /// Restores the most recently closed pin (LIFO, up to the last 5 closed pins) with its previous
    /// frame, opacity, rotation/flip state, and per-pin shadow/border overrides.
    @discardableResult
    public func restoreLastClosedPin() -> Bool {
        guard let snapshot = closedPins.popLast() else { return false }
        if let encoding = snapshot.encoding {
            let id = snapshot.record.id
            pendingRestores[id] = Task { [weak self] in
                let png = await withTaskCancellationHandler { await encoding.value } onCancel: { encoding.cancel() }
                guard let self, !Task.isCancelled else { return }
                pendingRestores[id] = nil
                if let png { _ = restore(snapshot, png: png) }
                else { NSSound.beep() }
            }
            return true
        }
        return restore(snapshot, png: snapshot.png)
    }

    private func restore(_ snapshot: ClosedSnapshot, png: Data?) -> Bool {
        let record = snapshot.record
        let picture = png.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        guard let pin = record.pin(picture: picture, onBackground: snapshot.onBackground) else { return false }
        if areHidden { setHidden(false) }
        let restoredFrame = PinGeometry.recovered(record.frame, on: Self.screens) ?? record.frame
        let window = add(pin, frame: restoredFrame, zoom: record.zoom, opacity: record.opacity, groupID: record.groupID)
        window.restoreArchiveOverrides(from: record)
        if record.locked { window.setLocked(true) }
        window.setWindowHidden(isHidden(window))
        if isKeeping, let picture {
            archive.keepPicture(picture, onBackground: snapshot.onBackground, id: pin.id, revision: pin.imageRevision)
        }
        VoiceOver.announce(String(localized: "Restored closed pin.", bundle: .module), from: window, priority: .medium)
        changed()
        return true
    }

    /// Opens the pins that were open when the app last quit, where they were (on the nearest display when theirs is
    /// gone) and hidden if they were. While Settings doesn't keep pins, removes what an earlier launch kept instead.
    public func restore() {
        guard isKeeping, settings.pinsComeBack else {
            restoreRequest = nil
            return archive.removeAll()
        }
        let request = UUID()
        restoreRequest = request
        archive.load { [weak self] manifest, pictures, onBackground in
            guard let self, restoreRequest == request, isKeeping, settings.pinsComeBack else { return }
            reopen(manifest, pictures: pictures, onBackground: onBackground)
            if restoreRequest == request { restoreRequest = nil }
        }
    }

    private func reopen(_ manifest: PinArchive.Manifest, pictures: [UUID: CGImage], onBackground: [UUID: Data]) {
        // A pin opened while these were read keeps the pins shown or hidden as they are now.
        if windows.isEmpty { areHidden = manifest.hidden }
        for group in manifest.groups ?? [] where !groups.contains(where: { $0.id == group.id }) {
            groups.append(group)
        }
        let screens = Self.screens
        for record in manifest.pins where !windows.contains(where: { $0.pin.id == record.id }) {
            guard let pin = record.pin(picture: pictures[record.id], onBackground: onBackground[record.id]) else { continue }
            let zoom = PinGeometry.keptZoom(record.zoom)
            let base = PinWindow.baseSize(of: pin.content)
            // Its size from its own size and zoom, its top left corner where it was.
            let kept = CGRect(x: record.frame.minX, y: record.frame.maxY - base.height * zoom, width: base.width * zoom, height: base.height * zoom)
            let frame = PinGeometry.recovered(kept, on: screens) ?? kept
            let window = add(pin, frame: frame, zoom: zoom, opacity: record.opacity, groupID: record.groupID)
            window.restoreArchiveOverrides(from: record)
            if record.locked { window.setLocked(true) }
            if !isHidden(window) { window.setWindowHidden(false) }
        }
        guard !windows.isEmpty else { return }
        changed()
    }

    /// Settings turned keeping pins for the next launch on or off: what is open is written at once, or all that was
    /// kept goes.
    public func keepingChanged() {
        guard settings.pinsComeBack != isKeeping else { return }
        restoreRequest = nil
        isKeeping = settings.pinsComeBack
        guard isKeeping else {
            pendingSave?.cancel()
            pendingSave = nil
            return archive.removeAll()
        }
        for window in windows {
            if case .image(let image, _) = window.pin.content {
                archive.keepPicture(image, onBackground: window.pin.onBackground, id: window.pin.id, revision: window.pin.imageRevision)
            }
        }
        saveNow()
    }

    /// The app is quitting: what changed and isn't written yet is, and every write asked for is finished first.
    public func finishKeeping() {
        keepingChanged()
        if pendingSave != nil { saveNow(waits: true) } else { archive.finish() }
    }

    /// The displays changed: a pin no longer on any of them moves onto the nearest, inside its visible frame.
    public func displaysChanged() {
        displaysChanged(to: Self.screens)
    }

    func displaysChanged(to screens: [(frame: CGRect, visible: CGRect)]) {
        for window in windows {
            guard let moved = PinGeometry.recovered(window.frame, on: screens) else { continue }
            window.move(by: CGVector(dx: moved.minX - window.frame.minX, dy: moved.minY - window.frame.minY))
        }
    }

    private static var screens: [(frame: CGRect, visible: CGRect)] {
        NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
    }

    /// Hides every pin, or shows them again where they were.
    public func setHidden(_ hidden: Bool) {
        guard hidden != areHidden, !windows.isEmpty || !hidden else { return }
        areHidden = hidden
        applyVisibility()
    }

    // MARK: Groups

    func group(id: UUID) -> PinGroup? {
        groups.first { $0.id == id }
    }

    private func isHidden(_ window: PinWindow) -> Bool {
        areHidden || window.groupID.flatMap { group(id: $0) }?.isHidden == true
    }

    /// Apply the global mask without changing any group. Order from back to front so revealing a group
    /// restores its original position among the other windows, including locked pins and their badges.
    private func applyVisibility() {
        for window in windows { window.setWindowHidden(isHidden(window)) }
        changed()
    }

    private func groupName(_ proposed: String, excluding id: UUID? = nil) -> String? {
        let name = proposed.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.localizedCaseInsensitiveCompare(PinGroup.ungrouped) != .orderedSame,
              !groups.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    @discardableResult
    func createGroup(named proposed: String, moving pinID: UUID? = nil) -> UUID? {
        guard let name = groupName(proposed) else { return nil }
        let member = pinID.flatMap { window(for: $0) }
        guard pinID == nil || member != nil else { return nil }
        let group = PinGroup(name: name)
        groups.append(group)
        member?.groupID = group.id
        if member != nil { applyVisibility() } else { changed() }
        return group.id
    }

    @discardableResult
    func renameGroup(_ id: UUID, to proposed: String) -> Bool {
        guard let index = groups.firstIndex(where: { $0.id == id }), let name = groupName(proposed, excluding: id) else { return false }
        groups[index].name = name
        for window in windows where window.groupID == id { window.updateAccessibilityValue() }
        changed()
        return true
    }

    func movePin(_ pinID: UUID, to groupID: UUID?) {
        guard let window = window(for: pinID), window.groupID != groupID else { return }
        if let groupID, group(id: groupID) == nil { return }
        window.groupID = groupID
        applyVisibility()
    }

    func setGroupHidden(_ hidden: Bool, id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }), groups[index].isHidden != hidden else { return }
        groups[index].isHidden = hidden
        applyVisibility()
    }

    func deleteGroup(_ id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups.remove(at: index)
        for window in windows where window.groupID == id { window.groupID = nil }
        applyVisibility()
    }

    public func unlockAll() {
        for window in windows { window.setLocked(false) }
    }

    enum CloseChoice { case hide, cancel, discard }
    var confirmPinLoss: (Int) -> CloseChoice = { count in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1
            ? String(localized: "This pin can’t be restored after closing.", bundle: .module)
            : String(localized: "Some pins can’t be restored after closing.", bundle: .module)
        alert.informativeText = String(localized: "Pins to close, including hidden pins: \(count). Hide all pins to keep their contents and positions.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Hide All Pins", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        alert.addButton(withTitle: count == 1 ? String(localized: "Close", bundle: .module)
                                          : String(localized: "Close All Pins", bundle: .module)).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .hide
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }
    private(set) var pendingCloses: Set<UUID> = []

    /// Check the actual encoded data before closing. Raw bitmap size is not a reliable PNG estimate.
    /// Hidden and locked groups count too. No change to the archive is made until the check finishes.
    public func requestCloseAll() { requestClose(windows, all: true) }

    private func requestClose(_ candidates: [PinWindow], all: Bool) {
        let ids = Set(candidates.map { $0.pin.id })
        guard !ids.isEmpty, pendingCloses.isDisjoint(with: ids) else { return }
        let revisions = candidates.map { $0.pin.imageRevision }
        func stillCurrent() -> Bool {
            (!all || Set(windows.map { $0.pin.id }) == ids)
                && zip(candidates, revisions).allSatisfy { window, revision in
                    windows.contains(where: { $0 === window }) && window.pin.imageRevision == revision
                }
        }
        func finish(_ prepared: [UUID: Data]?) {
            defer { pendingCloses.subtract(ids) }
            guard stillCurrent() else { return }
            if let prepared, !all || pendingRestores.isEmpty {
                let snapshots = candidates.compactMap { window -> ClosedSnapshot? in
                    guard var result = window.closedSnapshot() else { return nil }
                    result.png = prepared[window.pin.id]
                    if window.isPicture && result.png == nil { return nil }
                    return result
                }
                if snapshots.count == candidates.count, snapshots.count <= Self.maxClosedPins,
                   snapshots.reduce(0, { $0 + $1.byteCount }) <= Self.closedByteLimit {
                    closedPins.append(contentsOf: snapshots)
                    trimClosedPins()
                    for window in candidates {
                        window.tearDown()
                        if isKeeping { archive.forget(window.pin.id) }
                    }
                    windows.removeAll { ids.contains($0.pin.id) }
                    finishClosing()
                    return
                }
            }
            let choice = confirmPinLoss(ids.count)
            guard stillCurrent() else { return }
            switch choice {
            case .hide: setHidden(true)
            case .cancel: break
            case .discard:
                if all { closeAll() } else { close(candidates[0]) }
            }
        }
        pendingCloses.formUnion(ids)
        guard candidates.count <= Self.maxClosedPins else { finish(nil); return }
        guard candidates.contains(where: \.isPicture) else { finish([:]); return }
        Task {
            var prepared: [UUID: Data] = [:], remaining = Self.closedByteLimit
            for window in candidates {
                guard stillCurrent(), let cost = window.closedSnapshot()?.byteCount, cost <= remaining else {
                    finish(nil)
                    return
                }
                remaining -= cost
                if case .image(let image, _) = window.pin.content {
                    guard let png = try? await ImageExporter.encode(image, as: .png), png.count <= remaining else {
                        finish(nil)
                        return
                    }
                    remaining -= png.count
                    prepared[window.pin.id] = png
                }
            }
            finish(prepared)
        }
    }

    public func closeAll() {
        for restore in pendingRestores.values { restore.cancel() }
        pendingRestores.removeAll()
        guard !windows.isEmpty else { return }
        for window in windows {
            recordClosed(window)
            window.tearDown()
            if isKeeping { archive.forget(window.pin.id) }
        }
        windows.removeAll()
        finishClosing()
    }

    /// Whether an open picture pin is backed by `captureID`.
    public func contains(captureID: UUID) -> Bool {
        windows.contains { $0.pin.origin == .capture(captureID) && $0.isPicture }
    }

    /// Refreshes any open picture pin backed by `captureID` when the underlying capture is edited.
    public func update(captureID: UUID, image: CGImage, scale: CGFloat) {
        for window in windows where window.pin.origin == .capture(captureID) && window.isPicture {
            window.updateImage(image, scale: scale)
        }
    }

    /// Refreshes a specific open picture pin by its own ID after editing, detaching stale file/capture origin for drag.
    public func update(pinID: UUID, image: CGImage, scale: CGFloat) {
        for window in windows where window.pin.id == pinID && window.isPicture {
            window.updateImage(image, scale: scale, options: .init(detachOrigin: true))
        }
    }

    /// Settings changed how pins look.
    public func appearanceChanged() {
        let appearance = appearance
        for window in windows { window.apply(appearance) }
    }

    private func recordClosed(_ window: PinWindow) {
        guard var snapshot = window.closedSnapshot(), snapshot.byteCount <= Self.closedByteLimit else { return }
        if case .image(let image, _) = window.pin.content {
            let id = snapshot.record.id
            let encoding = Task {
                guard !Task.isCancelled else { return nil as Data? }
                return try? await ImageExporter.encode(image, as: .png)
            }
            snapshot.encoding = encoding
            Task { [weak self] in
                let bytes = await encoding.value
                guard let self, let index = closedPins.firstIndex(where: { $0.record.id == id }),
                      closedPins[index].encoding == encoding else { return }
                closedPins[index].encoding = nil
                if let bytes, closedPins[index].byteCount + bytes.count <= Self.closedByteLimit {
                    closedPins[index].png = bytes
                } else {
                    closedPins.remove(at: index)
                }
                trimClosedPins()
                onChange?()
            }
        }
        closedPins.append(snapshot)
        trimClosedPins()
    }

    private func trimClosedPins() {
        while closedPins.count > Self.maxClosedPins || closedBytes > Self.closedByteLimit {
            closedPins.removeFirst().encoding?.cancel()
        }
    }

    /// Closes a specific open pin by id (used by tests and programmatic callers).
    @discardableResult
    func close(id: UUID) -> Bool {
        guard let window = windows.first(where: { $0.pin.id == id }) else { return false }
        close(window)
        return true
    }

    /// The open pin window for `id`, for internal unit test verification.
    func window(for id: UUID) -> PinWindow? {
        windows.first { $0.pin.id == id }
    }

    /// The most recently added pin window, for internal unit test verification.
    var newestWindow: PinWindow? { windows.last }

    /// A pin clicked is in front of the others, and is kept so.
    private func raise(_ window: PinWindow) {
        guard windows.last !== window, let index = windows.firstIndex(where: { $0 === window }) else { return }
        windows.append(windows.remove(at: index))
        scheduleSave()
    }

    private func close(_ window: PinWindow) {
        recordClosed(window)
        window.tearDown()
        windows.removeAll { $0 === window }
        if isKeeping { archive.forget(window.pin.id) }
        finishClosing()
    }

    private func finishClosing() {
        if windows.isEmpty {
            windowLease = nil
            areHidden = false
            textReader.release()
            MemoryRelief.returnFreedPages()
        }
        onChange?()
        // With the last pin gone, what was kept goes at once.
        if windows.isEmpty { saveNow() } else { scheduleSave() }
    }

    /// Pins opened, closed, hidden, shown, locked, or unlocked: captures and the menu bar follow, and what is kept.
    private func changed() {
        onChange?()
        scheduleSave()
    }

    /// Writes what is kept a moment after a change, once for a whole drag or zoom.
    private func scheduleSave() {
        guard isKeeping, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes what is kept now, or with no pin open removes it; `waits` until that is on disk.
    private func saveNow(waits: Bool = false) {
        pendingSave?.cancel()
        pendingSave = nil
        guard isKeeping else { return }
        var pictures: [UUID: CGImage] = [:], onBackground: [UUID: Data] = [:]
        for window in windows {
            if case .image(let image, _) = window.pin.content { pictures[window.pin.id] = image }
            onBackground[window.pin.id] = window.pin.onBackground
        }
        archive.save(
            PinArchive.Manifest(hidden: areHidden, pins: windows.compactMap(\.record), groups: groups.isEmpty ? nil : groups),
            pictures: pictures, onBackground: onBackground, waits: waits
        )
    }

    #if DEBUG
    public var debugSummary: String {
        windows.map { "\(NSStringFromRect($0.frame)) zoom=\(String(format: "%.2f", $0.zoom)) opacity=\(String(format: "%.2f", $0.opacity)) locked=\($0.isLocked) key=\($0.isKeyWindow) id=\($0.windowNumber)" }
            .joined(separator: "; ")
    }

    /// The newest pin's window frame, for scripted checks.
    public var newestFrame: CGRect? { windows.last?.frame }

    /// Opens a pin of `content` at `zoom` behind the desktop picture of the main display, in the light or
    /// dark appearance and without its shadow, with Close and More showing as on hover when `controls`, for
    /// a scripted capture of how pins draw: the window server captures only windows on a display, and there
    /// nothing shows. It is no pin of the controller's; the caller orders it out.
    public func debugHiddenPin(_ content: Content, zoom: CGFloat, dark: Bool, controls: Bool = false) -> NSWindow {
        let base = PinWindow.baseSize(of: content)
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let window = PinWindow(
            pin: Pin(id: UUID(), content: content, origin: .clipboard),
            frame: CGRect(x: visible.minX + 40, y: visible.minY + 40, width: base.width * zoom, height: base.height * zoom),
            zoom: zoom, appearance: appearance, actions: actions, textReader: textReader
        )
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.hasShadow = false
        window.orderFrontRegardless()
        if controls { window.debugShowControls() }
        window.displayIfNeeded()
        return window
    }

    /// Reads the text of a picture pin from `debugHiddenPin` and waits for it, selecting all of it when
    /// `selectAll`: how many characters Live Text found, 0 for none.
    public func debugReadText(in window: NSWindow, selectAll: Bool) async -> Int {
        guard let pin = window as? PinWindow else { return 0 }
        return await pin.debugReadText(selectAll: selectAll)
    }

    /// Selects part of a text card's text, for scripted renders of a selection.
    public func debugSelectText(in window: NSWindow, range: NSRange) {
        (window as? PinWindow)?.debugSelectText(range)
    }

    /// Lets the text reader go, as closing the last pin does.
    public func debugReleaseTextReader() {
        textReader.release()
    }

    /// Acts on the newest pin as its controls would, for scripted checks.
    public func debugAct(zoom: CGFloat? = nil, opacity: CGFloat? = nil, locked: Bool? = nil, move: CGVector? = nil) {
        guard let window = windows.last else { return }
        if let zoom { window.setZoom(zoom) }
        if let opacity { window.setOpacity(opacity) }
        if let locked { window.setLocked(locked) }
        if let move { window.move(by: move) }
    }
    #endif
}
