import AppKit
import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

/// Native `NSSearchField`-based shortcut recorder matching `KeyboardShortcuts.RecorderCocoa` visually while
/// supporting both standard key combinations (e.g. ⇧⌘4) and double-tapped modifier keys (⌘⌘, ⌥⌥, ⌃⌃, ⇧⇧), and,
/// for the annotation editor's keys, a single key on its own (A, [).
final class ShortcutRecorderField: NSSearchField, NSSearchFieldDelegate {
    private static weak var activeRecorder: ShortcutRecorderField?
    private static var previousKeyboardShortcutsEnabled = true
    private static let keyboardShortcutsDidChangeNotification = Notification.Name("KeyboardShortcuts_shortcutByNameDidChange")

    private enum StorageMode {
        case name
        case binding
        /// One of the annotation editor's keys, which works only while the editor has the keyboard: a single key as
        /// well as a combination, and never a double-tap.
        case editorKey
    }

    private let minimumWidth = 130.0
    private let storageMode: StorageMode
    private let defaults: UserDefaults
    private var onChange: ((AssignedShortcut?) -> Void)?
    private var bindingShortcut: AssignedShortcut?
    private var editorKey: EditorKey?
    private var onEditorKeyChange: ((EditorKey?) -> Void)?
    private var canBecomeKey = false
    private var isUpdatingDisplay = false
    private var isRecording = false
    private var pendingModifier: ModifierDoubleTap?
    private var pendingResetTask: Task<Void, Never>?
    private var detector = ModifierDoubleTapDetector()
    private var eventMonitor: AnyObject?
    private var shortcutsNameChangeObserver: NSObjectProtocol?
    private var doubleTapChangeObserver: NSObjectProtocol?
    private var windowDidResignKeyObserver: NSObjectProtocol?
    private var windowDidBecomeKeyObserver: NSObjectProtocol?
    private var cancelButton: NSButtonCell?
    var capsuleRecordingChanged: ((Bool) -> Void)?
    private(set) var usesCapsule = false

    /// Injectable for deterministic tests so real input activity during test runs does not interfere.
    var activityProvider: () -> ModifierDoubleTapDetector.ActivitySnapshot = { .current() }

    var conflictPolicy = KeyboardShortcuts.ConflictPolicy(menuItem: .warn, systemShortcut: .warn)
    var acceptsShortcut: ((AssignedShortcut) -> Bool)?
    /// Whether an editor key recorded is kept; one this refuses leaves the key as it was.
    var acceptsEditorKey: ((EditorKey) -> Bool)?
    /// The editor key's own default, recorded again without the warning another of the menu bar's keys gets: Copy's
    /// ⌘C, Save's ⌘S.
    var editorDefaultKey: EditorKey?

    var locale: Locale = .current {
        didSet {
            guard locale != oldValue else { return }
            updatePlaceholder()
            updateAccessibilityValue()
            invalidateIntrinsicContentSize()
        }
    }

    var shortcutName: KeyboardShortcuts.Name {
        didSet {
            guard storageMode == .name, shortcutName != oldValue else { return }
            updateDisplay()
        }
    }

    var shortcut: AssignedShortcut? {
        get { currentShortcut }
        set {
            guard newValue != currentShortcut else { return }
            storeShortcut(newValue)
            updateDisplay()
        }
    }

    var recordedEditorKey: EditorKey? {
        get { editorKey }
        set {
            guard newValue != editorKey else { return }
            editorKey = newValue
            updateDisplay()
        }
    }

    override var canBecomeKeyView: Bool { canBecomeKey }

    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        if usesCapsule {
            let label = stringValue.isEmpty ? (placeholderAttributedString?.string ?? placeholderString ?? "") : stringValue
            let face = font ?? NSFont.systemFont(ofSize: 11)
            return CGSize(width: max(42, ceil((label as NSString).size(withAttributes: attributes).width) + 20), height: ceil(face.ascender - face.descender))
        }
        let placeholderWidth = [localized("Record Shortcut"), localized("Press Shortcut")]
            .map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        size.width = max(minimumWidth, ceil(placeholderWidth) + 24)
        return size
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        if let host = superview as? ShortcutCapsuleHost { host.invalidateIntrinsicContentSize() }
    }

    /// Mirrors `RecorderCocoa`'s macOS 27 centering fix: center text across the full field width rather than
    /// only the region left of the cancel button.
    override func layout() {
        super.layout()
        guard !usesCapsule, #available(macOS 27, *) else { return }
        for subview in subviews {
            let className = NSStringFromClass(type(of: subview))
            guard className.contains("ClipView") || className.contains("SimpleLabel") else { continue }
            let rightInset = bounds.width - subview.frame.maxX
            guard rightInset > subview.frame.minX else { continue }
            subview.frame = NSRect(
                x: rightInset,
                y: subview.frame.minY,
                width: bounds.width - rightInset * 2,
                height: subview.frame.height
            )
        }
    }

    private var showsCancelButton: Bool {
        get { (cell as? NSSearchFieldCell)?.cancelButtonCell != nil }
        set {
            (cell as? NSSearchFieldCell)?.cancelButtonCell = newValue ? cancelButton : nil
        }
    }

    init(
        for name: KeyboardShortcuts.Name,
        defaults: UserDefaults = .standard,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.shortcutName = name
        self.defaults = defaults
        self.onChange = onChange
        self.storageMode = .name
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        configureView()
        updateDisplay()
        setUpObservers()
    }

    init(
        shortcut: AssignedShortcut?,
        defaults: UserDefaults = .standard,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.shortcutName = KeyboardShortcuts.Name("")
        self.defaults = defaults
        self.onChange = onChange
        self.storageMode = .binding
        self.bindingShortcut = shortcut
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        configureView()
        updateDisplay()
    }

    /// A recorder for one of the annotation editor's keys.
    init(editorKey: EditorKey?, onChange: ((EditorKey?) -> Void)? = nil) {
        self.shortcutName = KeyboardShortcuts.Name("")
        self.defaults = .standard
        self.storageMode = .editorKey
        self.editorKey = editorKey
        self.onEditorKeyChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        configureView()
        updateDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        removeObserver(&shortcutsNameChangeObserver)
        removeObserver(&doubleTapChangeObserver)
        removeObserver(&windowDidResignKeyObserver)
        removeObserver(&windowDidBecomeKeyObserver)
        endRecording()
    }

    func setOnChange(_ handler: ((AssignedShortcut?) -> Void)?) {
        onChange = handler
    }

    func useCapsule() {
        usesCapsule = true
        isBezeled = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 11, weight: .medium)
        textColor = .secondaryLabelColor
        updateDisplay()
    }

    private func configureView() {
        delegate = self
        alignment = .center
        (cell as? NSSearchFieldCell)?.searchButtonCell = nil
        wantsLayer = true
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        cancelButton = (cell as? NSSearchFieldCell)?.cancelButtonCell
        updatePlaceholder()
    }

    private var currentShortcut: AssignedShortcut? {
        switch storageMode {
        case .name:
            HotkeyCenter.assignedShortcut(for: shortcutName, in: defaults)
        case .binding:
            bindingShortcut
        case .editorKey:
            nil
        }
    }

    private func storeShortcut(_ shortcut: AssignedShortcut?) {
        switch storageMode {
        case .name:
            HotkeyCenter.setAssignedShortcut(shortcut, for: shortcutName, in: defaults)
        case .binding:
            bindingShortcut = shortcut
        case .editorKey:
            break
        }
    }

    /// The keys the field shows; nil with none.
    private var displayedKeys: String? {
        storageMode == .editorKey ? editorKey?.displayString : currentShortcut?.displayString
    }

    private func updateDisplay() {
        isUpdatingDisplay = true
        defer { isUpdatingDisplay = false }
        if usesCapsule {
            stringValue = isRecording ? "" : (displayedKeys ?? "")
            updatePlaceholder()
            showsCancelButton = false
            invalidateIntrinsicContentSize()
            updateAccessibilityValue()
            return
        }
        if let pendingModifier {
            stringValue = ""
            placeholderString = "\(pendingModifier.singleSymbol)…"
            showsCancelButton = false
        } else {
            stringValue = displayedKeys ?? ""
            updatePlaceholder()
            showsCancelButton = !stringValue.isEmpty
        }
        updateAccessibilityValue()
    }

    private func updatePlaceholder() {
        if usesCapsule {
            let label = pendingModifier.map { "\($0.singleSymbol)…" }
                ?? (isRecording ? localized("Press keys…") : "+ " + localized("Set Shortcut"))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            placeholderAttributedString = NSAttributedString(string: label, attributes: [
                .foregroundColor: NSColor.controlAccentColor, .font: font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .paragraphStyle: paragraph,
            ])
            return
        }
        guard pendingModifier == nil else { return }
        let key: String.LocalizationValue = isRecording ? "Press Shortcut" : "Record Shortcut"
        placeholderString = localized(key)
    }

    override func accessibilityValue() -> String? {
        if let pendingModifier {
            return "\(pendingModifier.singleSymbol)…"
        }
        if usesCapsule, isRecording { return localized("Press keys…") }
        if case .doubleTap(let tap) = currentShortcut {
            return tap.accessibilityDescription(locale: locale)
        }
        if usesCapsule { return displayedKeys ?? localized("Not set") }
        return super.accessibilityValue()
    }

    private func updateAccessibilityValue() {
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func setUpObservers() {
        guard storageMode == .name else { return }

        shortcutsNameChangeObserver = NotificationCenter.default.addObserver(
            forName: Self.keyboardShortcutsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let changedName = notification.userInfo?["name"] as? KeyboardShortcuts.Name
            Task { @MainActor [weak self] in
                guard let self else { return }
                if changedName == nil || changedName == self.shortcutName {
                    self.updateDisplay()
                }
            }
        }

        doubleTapChangeObserver = NotificationCenter.default.addObserver(
            forName: .modifierDoubleTapShortcutsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let changedName = notification.userInfo?["name"] as? KeyboardShortcuts.Name
            Task { @MainActor [weak self] in
                guard let self else { return }
                if changedName == nil || changedName == self.shortcutName {
                    self.updateDisplay()
                }
            }
        }
    }

    private func removeObserver(_ observer: inout NSObjectProtocol?) {
        guard let existing = observer else { return }
        NotificationCenter.default.removeObserver(existing)
        observer = nil
    }

    private func preventBecomingKey() {
        canBecomeKey = false
        Task { @MainActor [weak self] in
            self?.canBecomeKey = true
        }
    }

    override func viewDidMoveToWindow() {
        guard let window else {
            removeObserver(&windowDidResignKeyObserver)
            removeObserver(&windowDidBecomeKeyObserver)
            endRecording()
            return
        }

        removeObserver(&windowDidResignKeyObserver)
        removeObserver(&windowDidBecomeKeyObserver)

        windowDidResignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                self.endRecording()
                window.makeFirstResponder(nil)
            }
        }

        windowDidBecomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.preventBecomingKey()
            }
        }

        preventBecomingKey()
    }

    override func becomeFirstResponder() -> Bool {
        guard window != nil else { return false }
        let became = super.becomeFirstResponder()
        guard became else { return false }

        beginRecording()
        return true
    }

    private func beginRecording() {
        if Self.activeRecorder == nil {
            Self.previousKeyboardShortcutsEnabled = KeyboardShortcuts.isEnabled
        }
        Self.activeRecorder = self
        KeyboardShortcuts.isEnabled = false
        ModifierDoubleTapMonitor.isPausedForRecording = true

        isRecording = true
        capsuleRecordingChanged?(true)
        pendingModifier = nil
        pendingResetTask?.cancel()
        pendingResetTask = nil
        detector.reset()

        updateDisplay()
        hideCaret()

        stopEventMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseUp, .rightMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.processRecordingEvent(event)
        } as AnyObject?
    }

    func endRecording() {
        stopEventMonitor()
        pendingResetTask?.cancel()
        pendingResetTask = nil
        pendingModifier = nil
        detector.reset()
        let wasRecording = isRecording
        isRecording = false
        if wasRecording { capsuleRecordingChanged?(false) }
        updateDisplay()
        restoreCaret()

        guard Self.activeRecorder === self else { return }
        Self.activeRecorder = nil
        KeyboardShortcuts.isEnabled = Self.previousKeyboardShortcutsEnabled
        ModifierDoubleTapMonitor.isPausedForRecording = false
    }

    private func stopEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    /// Handles one event while recording; exposed internally so unit tests can drive the recorder directly.
    func processRecordingEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseUp || event.type == .rightMouseUp {
            let target: NSView = (superview as? ShortcutCapsuleHost) ?? self
            let clickPoint = target.convert(event.locationInWindow, from: nil)
            let clickMargin = 3.0
            if !target.isMousePoint(clickPoint, in: target.bounds.insetBy(dx: -clickMargin, dy: -clickMargin)) {
                endRecording()
                blur()
            }
            return event
        }

        if event.type == .flagsChanged {
            guard storageMode != .editorKey else { return event }
            let outcome = detector.handleFlagsChanged(
                flags: event.modifierFlags,
                keyCode: event.keyCode,
                timestamp: event.timestamp,
                activity: activityProvider()
            )
            switch outcome {
            case .none:
                return event
            case .pending(let modifier):
                showPendingDoubleTap(modifier)
                return event
            case .cancelled:
                clearPendingDoubleTap()
                return event
            case .triggered(let modifier):
                clearPendingDoubleTap(updateUI: false)
                commitRecordedShortcut(.doubleTap(modifier))
                return nil
            }
        }

        guard event.type == .keyDown else { return event }

        // Any regular key press aborts an in-progress modifier double-tap.
        detector.cancelForInterveningEvent()
        if pendingModifier != nil {
            clearPendingDoubleTap()
        }

        let modifiers = normalizedModifiers(from: event.modifierFlags)
        if modifiers.isEmpty {
            switch event.specialKey {
            case .tab:
                endRecording()
                blur()
                return event
            case .delete, .deleteForward, .backspace:
                clearRecordedShortcut()
                return nil
            default:
                break
            }
            if event.keyCode == UInt16(kVK_Escape) {
                endRecording()
                blur()
                return nil
            }
        }

        if storageMode == .editorKey {
            return recordEditorKey(event)
        }

        // Shift alone is disallowed without another modifier or a function key (matching RecorderCocoa).
        guard !modifiers.subtracting([.shift, .function]).isEmpty || isFunctionKey(event.specialKey),
              let regular = KeyboardShortcuts.Shortcut(event: event) else {
            NSSound.beep()
            return nil
        }

        if let menuItem = mainMenuItemMatching(regular) {
            let title = localizedFormat(
                "This shortcut cannot be used because it is already used by the menu item “%@”.",
                menuItem.title
            )
            guard handleConflict(conflictPolicy.menuItem, title: title) else { return nil }
        }

        if regular.isTakenBySystem {
            let title = localized("This shortcut cannot be used because it is already used by a system-wide keyboard shortcut.")
            let message = localized("Most system-wide keyboard shortcuts can be changed in System Settings › Keyboard › Keyboard Shortcuts.")
            guard handleConflict(conflictPolicy.systemShortcut, title: title, message: message) else { return nil }
        }

        commitRecordedShortcut(.keys(regular))
        return nil
    }

    private func showPendingDoubleTap(_ modifier: ModifierDoubleTap) {
        pendingResetTask?.cancel()
        pendingModifier = modifier
        updateDisplay()
        hideCaret()

        let timeout = detector.maxDoubleTapInterval
        pendingResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.pendingModifier == modifier else { return }
            self.detector.reset()
            self.clearPendingDoubleTap()
        }
    }

    private func clearPendingDoubleTap(updateUI: Bool = true) {
        pendingResetTask?.cancel()
        pendingResetTask = nil
        guard pendingModifier != nil else { return }
        pendingModifier = nil
        if updateUI {
            updateDisplay()
            hideCaret()
        }
    }

    /// Records one of the editor's keys: any key that types something, on its own as well as with modifiers. A
    /// combination the menu bar or the system has is warned of, as a global shortcut's is.
    private func recordEditorKey(_ event: NSEvent) -> NSEvent? {
        guard let key = EditorKey(event: event) else {
            NSSound.beep()
            return nil
        }
        if !key.modifiers.isEmpty {
            if key != editorKey, key != editorDefaultKey, let mainMenu = NSApp?.mainMenu, let menuItem = Self.findMenuItem(matching: key, in: mainMenu) {
                let title = localizedFormat(
                    "This shortcut cannot be used because it is already used by the menu item “%@”.",
                    menuItem.title
                )
                guard handleConflict(conflictPolicy.menuItem, title: title) else { return nil }
            }
            if KeyboardShortcuts.Shortcut(event: event)?.isTakenBySystem == true {
                let title = localized("This shortcut cannot be used because it is already used by a system-wide keyboard shortcut.")
                let message = localized("Most system-wide keyboard shortcuts can be changed in System Settings › Keyboard › Keyboard Shortcuts.")
                guard handleConflict(conflictPolicy.systemShortcut, title: title, message: message) else { return nil }
            }
        }
        if acceptsEditorKey?(key) != false { saveEditorKey(key) }
        endRecording()
        blur()
        return nil
    }

    private func commitRecordedShortcut(_ assigned: AssignedShortcut) {
        if acceptsShortcut?(assigned) != false { saveShortcut(assigned) }
        endRecording()
        blur()
    }

    private func clearRecordedShortcut() {
        clearPendingDoubleTap(updateUI: false)
        clearKeys()
        updateDisplay()
        focus()
        hideCaret()
    }

    private func saveShortcut(_ assigned: AssignedShortcut?) {
        storeShortcut(assigned)
        onChange?(assigned)
    }

    private func saveEditorKey(_ key: EditorKey?) {
        editorKey = key
        onEditorKeyChange?(key)
    }

    private func clearKeys() {
        if storageMode == .editorKey {
            saveEditorKey(nil)
        } else {
            saveShortcut(nil)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard usesCapsule else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.addItem(withTitle: localized("Record Shortcut"), action: #selector(recordFromMenu), keyEquivalent: "").target = self
        if displayedKeys != nil {
            menu.addItem(withTitle: localized("Clear Shortcut"), action: #selector(clearFromMenu), keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func recordFromMenu() { focus() }

    @objc private func clearFromMenu() {
        clearKeys()
        endRecording()
        blur()
    }

    // MARK: - NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingDisplay else { return }
        if stringValue.isEmpty {
            clearPendingDoubleTap(updateUI: false)
            detector.reset()
            clearKeys()
            showsCancelButton = false
            updatePlaceholder()
            updateAccessibilityValue()
            focus()
            hideCaret()
        } else {
            showsCancelButton = true
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        restoreCaret()
        // AppKit (macOS 26/27) may briefly end and restart field editing when placeholderString changes.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let editor = currentEditor(), window?.firstResponder === editor {
                hideCaret()
                return
            }
            endRecording()
        }
    }

    // MARK: - Conflict Handling

    private func mainMenuItemMatching(_ shortcut: KeyboardShortcuts.Shortcut) -> NSMenuItem? {
        guard shortcut != currentShortcut?.regularShortcut,
              let mainMenu = NSApp?.mainMenu else {
            return nil
        }
        return Self.findMenuItem(matching: shortcut, in: mainMenu)
    }

    private static func findMenuItem(matching shortcut: KeyboardShortcuts.Shortcut, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            var keyEquivalent = item.keyEquivalent
            var modifierMask = item.keyEquivalentModifierMask
            if shortcut.modifiers.contains(.shift), keyEquivalent.lowercased() != keyEquivalent {
                keyEquivalent = keyEquivalent.lowercased()
                modifierMask.insert(.shift)
            }
            if shortcut.nsMenuItemKeyEquivalent == keyEquivalent, shortcut.modifiers == modifierMask {
                return item
            }
            if let submenu = item.submenu, let match = findMenuItem(matching: shortcut, in: submenu) {
                return match
            }
        }
        return nil
    }

    private static func findMenuItem(matching key: EditorKey, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            var keyEquivalent = item.keyEquivalent
            var modifierMask = item.keyEquivalentModifierMask
            if keyEquivalent.lowercased() != keyEquivalent {
                keyEquivalent = keyEquivalent.lowercased()
                modifierMask.insert(.shift)
            }
            if !keyEquivalent.isEmpty, EditorKey(keyEquivalent, modifiers: modifierMask) == key {
                return item
            }
            if let submenu = item.submenu, let match = findMenuItem(matching: key, in: submenu) {
                return match
            }
        }
        return nil
    }

    private func handleConflict(
        _ behavior: KeyboardShortcuts.ConflictBehavior,
        title: String,
        message: String? = nil
    ) -> Bool {
        switch behavior {
        case .block:
            showConflictAlert(title: title, message: message, buttonTitles: [localized("OK")])
            return false
        case .warn:
            let response = showConflictAlert(
                title: title,
                message: message,
                buttonTitles: [localized("OK"), localized("Use Anyway")]
            )
            return response == .alertSecondButtonReturn
        case .allow:
            return true
        }
    }

    @discardableResult
    private func showConflictAlert(
        title: String,
        message: String?,
        buttonTitles: [String]
    ) -> NSApplication.ModalResponse {
        let hostWindow = window
        endRecording()
        blur()

        let alert = NSAlert()
        alert.messageText = title
        alert.alertStyle = .warning
        if let message { alert.informativeText = message }
        for buttonTitle in buttonTitles {
            alert.addButton(withTitle: buttonTitle)
        }

        let response: NSApplication.ModalResponse
        if let hostWindow {
            alert.beginSheetModal(for: hostWindow) { returnCode in
                NSApp.stopModal(withCode: returnCode)
            }
            response = NSApp.runModal(for: hostWindow)
        } else {
            response = alert.runModal()
        }

        focus()
        return response
    }

    // MARK: - Helpers

    private func normalizedModifiers(from flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])
    }

    private func isFunctionKey(_ key: NSEvent.SpecialKey?) -> Bool {
        guard let key else { return false }
        return Self.functionKeys.contains(key)
    }

    private static let functionKeys: Set<NSEvent.SpecialKey> = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
        .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
        .f21, .f22, .f23, .f24, .f25, .f26, .f27, .f28, .f29, .f30,
        .f31, .f32, .f33, .f34, .f35,
    ]

    private func hideCaret() {
        (currentEditor() as? NSTextView)?.insertionPointColor = .clear
    }

    private func restoreCaret() {
        (currentEditor() as? NSTextView)?.insertionPointColor = .labelColor
    }

    private func focus() {
        window?.makeFirstResponder(self)
    }

    private func blur() {
        window?.makeFirstResponder(nil)
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }

    private func localizedFormat(_ key: String.LocalizationValue, _ arg: String) -> String {
        String(format: localized(key), locale: locale, arg)
    }
}

private final class ShortcutCapsuleHost: NSView {
    let field: ShortcutRecorderField

    init(field: ShortcutRecorderField) {
        self.field = field
        super.init(frame: .zero)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: field.intrinsicContentSize.width, height: 22) }

    override func layout() {
        super.layout()
        let height = min(field.intrinsicContentSize.height, bounds.height)
        field.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    override func menu(for event: NSEvent) -> NSMenu? { field.menu(for: event) }
}

/// SwiftUI shortcut recorder supporting both standard `KeyboardShortcuts` combos and double-tap modifiers, and the
/// annotation editor's keys.
struct ShortcutRecorder: NSViewRepresentable {
    private enum Source {
        case name(KeyboardShortcuts.Name)
        case binding(Binding<AssignedShortcut?>)
        case editorKey(Binding<EditorKey?>, defaultKey: EditorKey?)
    }

    private let source: Source
    private var acceptsShortcut: ((AssignedShortcut) -> Bool)?
    private var acceptsEditorKey: ((EditorKey) -> Bool)?
    private var capsuleRecordingChanged: ((Bool) -> Void)?
    private let onChange: ((AssignedShortcut?) -> Void)?

    init(
        for name: KeyboardShortcuts.Name,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.source = .name(name)
        self.onChange = onChange
    }

    init(
        shortcut: Binding<AssignedShortcut?>,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.source = .binding(shortcut)
        self.onChange = onChange
    }

    /// A recorder for one of the annotation editor's keys, a single key as well as a combination. `defaultKey`, the
    /// action's own, is recorded again without the warning another of the menu bar's keys gets.
    init(editorKey: Binding<EditorKey?>, defaultKey: EditorKey? = nil) {
        self.source = .editorKey(editorKey, defaultKey: defaultKey)
        self.onChange = nil
    }

    func validating(_ accepts: @escaping (AssignedShortcut) -> Bool) -> Self {
        var copy = self
        copy.acceptsShortcut = accepts
        return copy
    }

    func validating(_ accepts: @escaping (EditorKey) -> Bool) -> Self {
        var copy = self
        copy.acceptsEditorKey = accepts
        return copy
    }

    func capsule(recordingChanged: @escaping (Bool) -> Void) -> Self {
        var copy = self
        copy.capsuleRecordingChanged = recordingChanged
        return copy
    }

    final class Coordinator {
        var binding: Binding<AssignedShortcut?>?
        var editorKey: Binding<EditorKey?>?
        var onChange: ((AssignedShortcut?) -> Void)?
        weak var field: ShortcutRecorderField?

        init(binding: Binding<AssignedShortcut?>?, editorKey: Binding<EditorKey?>?, onChange: ((AssignedShortcut?) -> Void)?) {
            self.binding = binding
            self.editorKey = editorKey
            self.onChange = onChange
        }

        func handleChange(_ shortcut: AssignedShortcut?) {
            binding?.wrappedValue = shortcut
            onChange?(shortcut)
        }

        func handleEditorKeyChange(_ key: EditorKey?) {
            editorKey?.wrappedValue = key
        }
    }

    func makeCoordinator() -> Coordinator {
        let binding: Binding<AssignedShortcut?>? = if case .binding(let value) = source { value } else { nil }
        let editorKey: Binding<EditorKey?>? = if case .editorKey(let value, _) = source { value } else { nil }
        return Coordinator(binding: binding, editorKey: editorKey, onChange: onChange)
    }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let field: ShortcutRecorderField
        switch source {
        case .name(let name):
            field = ShortcutRecorderField(for: name) { coordinator.handleChange($0) }
        case .binding(let binding):
            field = ShortcutRecorderField(shortcut: binding.wrappedValue) { coordinator.handleChange($0) }
        case .editorKey(let binding, let defaultKey):
            field = ShortcutRecorderField(editorKey: binding.wrappedValue) { coordinator.handleEditorKeyChange($0) }
            field.editorDefaultKey = defaultKey
        }
        coordinator.field = field
        field.locale = context.environment.locale
        field.acceptsShortcut = acceptsShortcut
        field.acceptsEditorKey = acceptsEditorKey
        if let capsuleRecordingChanged {
            field.capsuleRecordingChanged = capsuleRecordingChanged
            field.useCapsule()
            return ShortcutCapsuleHost(field: field)
        }
        return field
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard let nsView = coordinator.field else { return }
        coordinator.onChange = onChange
        nsView.locale = context.environment.locale
        nsView.acceptsShortcut = acceptsShortcut
        nsView.acceptsEditorKey = acceptsEditorKey
        nsView.capsuleRecordingChanged = capsuleRecordingChanged

        switch source {
        case .name(let name):
            nsView.shortcutName = name
        case .binding(let binding):
            coordinator.binding = binding
            if nsView.shortcut != binding.wrappedValue {
                nsView.shortcut = binding.wrappedValue
            }
        case .editorKey(let binding, let defaultKey):
            coordinator.editorKey = binding
            nsView.editorDefaultKey = defaultKey
            nsView.recordedEditorKey = binding.wrappedValue
        }
    }
}
