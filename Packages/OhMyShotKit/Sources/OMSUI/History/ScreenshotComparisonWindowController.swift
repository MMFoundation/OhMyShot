import AppKit
import OMSCore
import OMSDesign
import OSLog

/// Compares the visible revisions of exactly two history screenshots, in one pixel-aligned viewport.
public final class ScreenshotComparisonWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    let canvas = ScreenshotComparisonCanvas(frame: .zero)
    private let sides = NSSegmentedControl(labels: ["A", "B"], trackingMode: .selectOne, target: nil, action: nil)
    private let zoomLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: String(localized: "Hold Space to compare", bundle: .module))
    private let spinner = NSProgressIndicator()
    private var batch: HistoryImageBatch?
    private var watches: [FolderWatch] = []
    private var windowLease: ActiveResources.Lease?
    private(set) var loading: Task<Void, Never>?
    private(set) var readingDetails: Task<Void, Never>?
    private var previewOnly: Set<Int> = []
    private var release: (() -> Void)?
    private var onFailure: ((String) -> Void)?
    private var chosen = 0
    private(set) var peeking = false
    private(set) var swapped = false
    private var visibleSide: Int { peeking ? 1 - chosen : chosen }

    public init(batch: HistoryImageBatch, release: @escaping () -> Void, onFailure: @escaping (String) -> Void) {
        self.batch = batch
        self.release = release
        self.onFailure = onFailure
        let window = ComparisonWindow(
            contentRect: CGRect(x: 0, y: 0, width: 880, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true
        )
        window.title = String(localized: "Screenshot Comparison", bundle: .module)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 560, height: 340)
        super.init(window: window)
        window.delegate = self
        window.handleKey = { [weak self] in self?.handleKey($0) == true }
        canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
        buildContent(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func show() {
        guard batch != nil else { return }
        windowLease = ActiveResources.shared.acquire(.window)
        window?.center()
        showWindow(nil)
        window?.makeFirstResponder(canvas)
        AppActivation.bringForward(window)
        startLoading()
    }

    func startLoading() {
        guard let batch, loading == nil, canvas.pictures.isEmpty else { return }
        guard batch.items.count == 2 else { return fail(HistoryImageBatch.Failure.invalidSelection) }
        do {
            // Install before decoding, so a rename or write during a read cannot publish stale pixels.
            // FolderWatch uses O_EVTONLY and also works on a file. No timer runs while comparing.
            for index in batch.items.indices {
                let file = try batch.file(at: index)
                guard let watch = FolderWatch(folder: file, changed: { [weak self] _ in
                    MainActor.assumeIsolated { self?.fail(HistoryImageBatch.Failure.changed) }
                }) else { throw HistoryImageBatch.Failure.changed }
                watches.append(watch)
            }
        } catch {
            return fail(error)
        }
        spinner.startAnimation(nil)
        loading = Task { [weak self] in
            defer { self?.loading = nil }
            do {
                let pictures = try await ComparisonPicture.load(batch)
                try Task.checkCancellation()
                guard let self, self.batch != nil else { return }
                try batch.validate()
                spinner.stopAnimation(nil)
                canvas.show(pictures)
                sides.isEnabled = true
                updateSelection(announce: true)
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        }
    }

    /// Two image crops at the same view position. Pan/zoom cancels only the pending read. The bounded
    /// overview stays available, and A/B can be switched without waiting for another decode.
    private func viewportChanged() {
        let viewport = canvas.viewport
        let percentage = Double(viewport.zoom * 100).formatted(.number.precision(.fractionLength(0...1)))
        zoomLabel.stringValue = "\(percentage)%"
        if previewOnly.contains(canvas.displayedIndex) { updateHint() }
        readingDetails?.cancel()
        readingDetails = nil
        guard let batch else { return }
        let requests = canvas.pictures.map { viewport.detail(for: $0) }
        let missing = requests.indices.filter { index in
            guard !previewOnly.contains(index) else { return false }
            if requests[index] == nil { canvas.details[index] = nil }
            return requests[index] != canvas.details[index]?.request
        }
        guard !missing.isEmpty else { return }
        readingDetails = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                for index in missing {
                    guard let request = requests[index] else { continue }
                    let image: CGImage
                    do {
                        image = try await ComparisonPicture.detail(request, index: index, batch: batch)
                    } catch ComparisonPicture.DetailError.exceedsDecodeLimit {
                        // The original is unchanged. Keep its bounded overview and still decode the other side.
                        try Task.checkCancellation()
                        try batch.validate()
                        self?.previewOnly.insert(index)
                        self?.updateHint()
                        continue
                    }
                    try Task.checkCancellation()
                    try batch.validate()
                    self?.canvas.details[index] = .init(request: request, image: image)
                }
                self?.readingDetails = nil
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        }
    }

    private func validate() -> Bool {
        guard let batch else { return false }
        do { try batch.validate(); return true }
        catch { fail(error); return false }
    }

    private func fail(_ error: any Error) {
        guard batch != nil else { return }
        Log.history.error("Screenshot comparison stopped: \(Log.kind(of: error), privacy: .public)")
        let message = (error as? HistoryImageBatch.Failure)?.errorDescription
            ?? String(localized: "Couldn’t open both screenshots. Select two available screenshots and try again.", bundle: .module)
        let notify = onFailure
        close()
        notify?(message)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        _ = validate()
    }

    public func windowDidResignKey(_ notification: Notification) {
        if peeking { peeking = false; updateSelection(announce: false) }
    }

    public func windowWillClose(_ notification: Notification) { finish() }

    public override func close() {
        super.close()
        finish()
    }

    private func finish() {
        guard batch != nil else { return }
        batch = nil
        loading?.cancel()
        loading = nil
        readingDetails?.cancel()
        readingDetails = nil
        watches.forEach { $0.stop() }
        watches.removeAll()
        spinner.stopAnimation(nil)
        canvas.releasePictures()
        window?.animationBehavior = .none
        window?.contentView = nil
        window?.delegate = nil
        windowLease?.end()
        windowLease = nil
        onFailure = nil
        release?()
        release = nil
        onClose?()
        onClose = nil
    }

    isolated deinit {
        loading?.cancel()
        readingDetails?.cancel()
        release?()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard event.keyCode == 49, peeking else { return false }
            peeking = false
            if validate() { updateSelection(announce: true) }
            return true
        }
        guard event.type == .keyDown else { return false }
        if event.keyCode == 53 { close(); return true }
        guard canvas.pictures.count == 2 else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if modifiers == .command || modifiers == [.command, .shift] {
            switch event.charactersIgnoringModifiers {
            case "=", "+": zoomIn()
            case "-": zoomOut()
            case "0": fit()
            case "1": actualSize()
            default: return false
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 49:
            // Preserve Space activation for a focused control when using full keyboard access.
            if window?.firstResponder is NSControl { return false }
            guard !event.isARepeat, !peeking, validate() else { return true }
            peeking = true
            updateSelection(announce: true)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": select(0)
            case "b": select(1)
            case "x": if !event.isARepeat { swapPictures() }
            default: return false
            }
        }
        return true
    }

    @objc private func chooseSide() { select(sides.selectedSegment) }

    func select(_ index: Int) {
        guard canvas.pictures.indices.contains(index), validate() else { return }
        chosen = index
        peeking = false
        updateSelection(announce: true)
    }

    @objc func swapPictures() {
        guard canvas.pictures.count == 2, validate() else { return }
        swapped.toggle()
        peeking = false
        updateSelection(announce: true)
    }

    private func updateSelection(announce: Bool) {
        guard canvas.pictures.count == 2 else { return }
        for side in 0...1 {
            let index = swapped ? 1 - side : side
            sides.setLabel(canvas.pictures[index].dimensions(side: side == 0 ? "A" : "B"), forSegment: side)
            sides.setToolTip(batch?.items[index].fileName, forSegment: side)
        }
        sides.selectedSegment = visibleSide
        canvas.displayedIndex = swapped ? 1 - visibleSide : visibleSide
        let label = updateHint()
        if announce { VoiceOver.announce(label, from: canvas, priority: .medium) }
    }

    @discardableResult
    private func updateHint() -> String {
        let index = canvas.displayedIndex
        let limited = previewOnly.contains(index) && canvas.pictures.indices.contains(index)
            && canvas.viewport.zoom > canvas.pictures[index].previewScale
        let message = limited
            ? String(localized: "Reduced-resolution preview", bundle: .module)
            : String(localized: "Hold Space to compare", bundle: .module)
        if hint.stringValue != message { hint.stringValue = message }
        var label = sides.label(forSegment: visibleSide) ?? ""
        if limited { label += " · " + message }
        if canvas.accessibilityLabel() != label { canvas.setAccessibilityLabel(label) }
        return label
    }

    @objc private func fit() { canvas.fit() }
    @objc private func actualSize() { canvas.zoom(to: 1) }
    @objc private func zoomIn() { canvas.zoom(to: canvas.viewport.zoom * 1.5) }
    @objc private func zoomOut() { canvas.zoom(to: canvas.viewport.zoom / 1.5) }

    private func buildContent(in window: NSWindow) {
        guard let content = window.contentView else { return }
        func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage()
            let button = NSButton(image: image, target: self, action: action)
            button.bezelStyle = .rounded
            button.toolTip = title
            button.setAccessibilityLabel(title)
            return button
        }
        sides.target = self
        sides.action = #selector(chooseSide)
        sides.isEnabled = false
        sides.setAccessibilityLabel(String(localized: "Show screenshot A or B", bundle: .module))
        sides.setAccessibilityHelp(hint.stringValue)
        sides.setWidth(195, forSegment: 0)
        sides.setWidth(195, forSegment: 1)
        let swap = button("arrow.left.arrow.right", String(localized: "Swap screenshots (X)", bundle: .module), #selector(swapPictures))
        let top = NSStackView(views: [sides, swap])
        let minus = button("minus.magnifyingglass", String(localized: "Zoom out (⌘−)", bundle: .module), #selector(zoomOut))
        let plus = button("plus.magnifyingglass", String(localized: "Zoom in (⌘+)", bundle: .module), #selector(zoomIn))
        let fit = button("arrow.up.left.and.arrow.down.right", String(localized: "Fit both screenshots (⌘0)", bundle: .module), #selector(fit))
        let actual = button("1.magnifyingglass", String(localized: "Actual pixels (⌘1)", bundle: .module), #selector(actualSize))
        zoomLabel.alignment = .center
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        zoomLabel.widthAnchor.constraint(equalToConstant: 62).isActive = true
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let controls = NSStackView(views: [minus, zoomLabel, plus, actual, fit])
        for stack in [top, controls] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 6
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel(window.title)
        for view in [canvas, top, hint, controls, spinner] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            canvas.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hint.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -8),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: 10),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            spinner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
        ])
    }
}

private final class ComparisonWindow: NSWindow {
    var handleKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, handleKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { close() }
}
