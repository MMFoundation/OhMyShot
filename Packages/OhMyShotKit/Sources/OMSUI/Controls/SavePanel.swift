import AppKit
import OMSCore
import UniformTypeIdentifiers

/// The system's Save panel for a capture, shown from the run loop.
public enum SavePanel {
    /// Asks where to save a copy. The first of `types` is the file's default type; a name typed with another of them
    /// is kept, so a screenshot saved as HEIC can be saved as `.png` by naming it so.
    /// - Parameters:
    ///   - name: the file's name, without its extension.
    ///   - directory: where the panel opens.
    /// - Returns: the place chosen, or nil when the person cancelled.
    public static func ask(name: String, types: [UTType], directory: URL) async -> URL? {
        await onRunLoop { run(name: name, types: types, directory: directory) }
    }

    /// Asks where to save a screenshot and how: the panel holds the format, the quality, and what is done to the
    /// picture, starting from `output` (Settings'). A name typed with another format's extension saves in that format.
    /// - Parameter availableWatermark: when non-blank, offers a per-save Watermark checkbox even if `output.watermark` is nil.
    /// - Returns: the place chosen and how to write the picture there, or nil when the person cancelled.
    public static func askForPicture(
        name: String, output: ScreenshotOutput, directory: URL, availableWatermark: Watermark? = nil
    ) async -> (url: URL, output: ScreenshotOutput)? {
        await onRunLoop { runForPicture(name: name, output: output, directory: directory, availableWatermark: availableWatermark) }
    }

    /// Asks where to save a PDF of screenshots and how large its pages are, starting from `pageSize`.
    /// Searchable text is a per-export choice. Image-only stays the default even after a searchable export.
    public static func askForPDF(
        name: String, pageSize: PDFExport.PageSize, directory: URL
    ) async -> (url: URL, pageSize: PDFExport.PageSize, searchable: Bool)? {
        await onRunLoop { runForPDF(name: name, pageSize: pageSize, directory: directory) }
    }

    /// From the run loop, as a menu's action would run it: inside a task a modal panel would hold every other task on
    /// the main actor until it closed.
    private static func onRunLoop<T: Sendable>(_ body: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform {
                MainActor.assumeIsolated { continuation.resume(returning: body()) }
            }
        }
    }

    private static func run(name: String, types: [UTType], directory: URL) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = defaultFileName(name: name, type: types.first)
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private static func runForPicture(
        name: String, output: ScreenshotOutput, directory: URL, availableWatermark: Watermark? = nil
    ) -> (url: URL, output: ScreenshotOutput)? {
        let panel = NSSavePanel()
        let options = PictureSaveOptions(output: output, availableWatermark: availableWatermark)
        panel.allowedContentTypes = pictureTypes(preferring: output.format)
        panel.nameFieldStringValue = defaultFileName(name: name, type: output.format.type)
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        // A format picked in the panel renames the file to match, and is the type the panel adds when none is typed.
        options.formatChanged = { [weak panel] format in
            guard let panel else { return }
            panel.allowedContentTypes = pictureTypes(preferring: format)
            panel.nameFieldStringValue = renamed(panel.nameFieldStringValue, to: format)
        }
        let accessory = PictureSaveOptionsView(options: options)
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url, chosenOutput(for: url, options: options.output))
    }

    private static func runForPDF(
        name: String, pageSize: PDFExport.PageSize, directory: URL
    ) -> (url: URL, pageSize: PDFExport.PageSize, searchable: Bool)? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = defaultFileName(name: name, type: .pdf)
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        let accessory = PDFPageSizeView(pageSize: pageSize)
        accessory.setFrameSize(accessory.fittingSize)
        panel.accessoryView = accessory
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url, accessory.pageSize, accessory.searchable)
    }

    /// The name the panel starts with: `name` and the extension of `type`. A screenshot's is the one every other way of
    /// saving it uses ("jpg", where the system's preferred extension for JPEG is "jpeg"); another kind of file takes
    /// the system's.
    nonisolated static func defaultFileName(name: String, type: UTType?) -> String {
        let format = ImageExporter.Format.allCases.first { $0.type == type }
        guard let fileExtension = format?.fileExtension ?? type?.preferredFilenameExtension else { return name }
        return "\(name).\(fileExtension)"
    }

    /// A name in the panel given `format`'s extension in place of a picture format's it has: "Shot.png" becomes
    /// "Shot.jpg". A name with no such extension (the person hid extensions, or typed a dot of their own) gains one.
    nonisolated static func renamed(_ name: String, to format: ImageExporter.Format) -> String {
        let stem = ImageExporter.Format(fileExtension: (name as NSString).pathExtension) == nil ? name : (name as NSString).deletingPathExtension
        return "\(stem).\(format.fileExtension)"
    }

    /// How a screenshot saved at `url` is written: as the panel's options say, in the format its name says if it says
    /// one (a name typed as `.jpg` while PNG was picked).
    nonisolated static func chosenOutput(for url: URL, options: ScreenshotOutput) -> ScreenshotOutput {
        options.with(format: ImageExporter.Format(fileExtension: url.pathExtension) ?? options.format)
    }

    /// The types a screenshot may be saved as, the format Settings choose first.
    public static func pictureTypes(preferring format: ImageExporter.Format) -> [UTType] {
        [format.type] + ImageExporter.Format.allCases.filter { $0 != format }.map(\.type)
    }
}

/// What the Save panel's options hold while it is up.
@MainActor
final class PictureSaveOptions {
    var output: ScreenshotOutput {
        didSet { if output.format != oldValue.format { formatChanged?(output.format) } }
    }
    /// The watermark this save panel can toggle on or off; nil when no non-blank watermark is configured.
    let availableWatermark: Watermark?

    var formatChanged: ((ImageExporter.Format) -> Void)?

    init(output: ScreenshotOutput, availableWatermark: Watermark? = nil) {
        self.output = output
        let candidate = availableWatermark ?? output.watermark
        self.availableWatermark = candidate.flatMap { $0.isBlank ? nil : $0 }
    }
}

/// The Save panel's options for a screenshot: its format and quality, and what is done to the picture. The same
/// choices as Settings › Screenshots, for this file alone. AppKit controls, not SwiftUI: a SwiftUI picker in the
/// panel's accessory did not take a choice while the panel ran modally.
final class PictureSaveOptionsView: NSView {
    private let options: PictureSaveOptions
    private let format = NSPopUpButton()
    private let qualityLabel = NSTextField(labelWithString: String(localized: "Quality", bundle: .module))
    private let quality = NSSlider(value: ScreenshotOutput.standardQuality, minValue: ScreenshotOutput.qualities.lowerBound,
                                   maxValue: ScreenshotOutput.qualities.upperBound, target: nil, action: nil)
    private let qualityValue = NSTextField(labelWithString: "")
    private let lossless = NSTextField(labelWithString: String(localized: "Lossless", bundle: .module))
    private let retina = NSButton(checkboxWithTitle: String(localized: "Save Retina screenshots at 1×", bundle: .module), target: nil, action: nil)
    private let srgb = NSButton(checkboxWithTitle: String(localized: "Convert to sRGB", bundle: .module), target: nil, action: nil)
    private let border = NSButton(checkboxWithTitle: String(localized: "Add a 1 px border", bundle: .module), target: nil, action: nil)
    let watermark = NSButton(checkboxWithTitle: String(localized: "Watermark", bundle: .module), target: nil, action: nil)

    init(options: PictureSaveOptions) {
        self.options = options
        super.init(frame: .zero)

        for item in ImageExporter.Format.allCases {
            format.addItem(withTitle: item.title)
            format.lastItem?.representedObject = item.rawValue
        }
        format.setAccessibilityLabel(String(localized: "Format", bundle: .module))
        format.target = self
        format.action = #selector(formatChosen)
        quality.target = self
        quality.action = #selector(qualityMoved)
        quality.setAccessibilityLabel(String(localized: "Quality", bundle: .module))
        quality.widthAnchor.constraint(equalToConstant: 110).isActive = true
        qualityValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        qualityValue.alignment = .right
        qualityValue.widthAnchor.constraint(equalToConstant: 40).isActive = true
        for label in [qualityValue, lossless] { label.textColor = .secondaryLabelColor }
        for box in [retina, srgb, border, watermark] {
            box.target = self
            box.action = #selector(toggled)
        }
        watermark.isHidden = options.availableWatermark == nil
        watermark.toolTip = options.availableWatermark?.text

        // The slider's row and "Lossless" share a place, one hidden, so the panel keeps its size as the format changes.
        let slider = NSStackView(views: [qualityLabel, quality, qualityValue])
        slider.spacing = 8
        let place = NSView()
        for view in [slider, lossless] {
            view.translatesAutoresizingMaskIntoConstraints = false
            place.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: place.leadingAnchor),
                view.centerYAnchor.constraint(equalTo: place.centerYAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            place.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            place.heightAnchor.constraint(equalTo: slider.heightAnchor),
        ])
        let formatRow = NSStackView(views: [format, place])
        formatRow.spacing = 8
        var checkboxViews = [retina, srgb, border]
        if options.availableWatermark != nil { checkboxViews.append(watermark) }
        let boxes = NSStackView(views: checkboxViews)
        boxes.orientation = .vertical
        boxes.alignment = .leading
        boxes.spacing = 6

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Format:", bundle: .module)), formatRow],
            [NSTextField(labelWithString: String(localized: "Picture:", bundle: .module)), boxes],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.row(at: 1).yPlacement = .top
        grid.columnSpacing = 8
        grid.rowSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The controls as the options stand.
    private func show() {
        let output = options.output
        format.selectItem(at: ImageExporter.Format.allCases.firstIndex(of: output.format) ?? 0)
        quality.doubleValue = output.quality
        qualityValue.stringValue = output.quality.formatted(.percent.precision(.fractionLength(0)))
        quality.setAccessibilityValueDescription(qualityValue.stringValue)
        for view in [qualityLabel, quality, qualityValue] { view.isHidden = !output.isLossy }
        lossless.isHidden = output.isLossy
        retina.state = output.retinaAtOneX ? .on : .off
        srgb.state = output.convertsToSRGB ? .on : .off
        border.state = output.addsBorder ? .on : .off
        watermark.state = output.watermark != nil ? .on : .off
    }

    @objc private func formatChosen() {
        let chosen = (format.selectedItem?.representedObject as? String).flatMap(ImageExporter.Format.init(rawValue:))
        if let chosen { options.output.format = chosen }
        show()
    }

    /// In steps of 5 percent, as Settings' slider.
    @objc private func qualityMoved() {
        options.output.quality = (quality.doubleValue * 20).rounded() / 20
        show()
    }

    @objc private func toggled() {
        options.output.retinaAtOneX = retina.state == .on
        options.output.convertsToSRGB = srgb.state == .on
        options.output.addsBorder = border.state == .on
        options.output.watermark = watermark.state == .on ? options.availableWatermark : nil
        show()
    }
}

/// The Save panel's choice of page size for a PDF of screenshots. AppKit, as the picture options are.
final class PDFPageSizeView: NSView {
    private let popUp = NSPopUpButton()
    private let textOption = NSButton(checkboxWithTitle: String(localized: "Searchable text", bundle: .module), target: nil, action: nil)
    var searchable: Bool { textOption.state == .on }

    var pageSize: PDFExport.PageSize {
        (popUp.selectedItem?.representedObject as? String).flatMap(PDFExport.PageSize.init(rawValue:)) ?? .picture
    }

    init(pageSize: PDFExport.PageSize) {
        super.init(frame: .zero)
        for size in PDFExport.PageSize.allCases {
            popUp.addItem(withTitle: Self.title(of: size))
            popUp.lastItem?.representedObject = size.rawValue
        }
        popUp.selectItem(at: PDFExport.PageSize.allCases.firstIndex(of: pageSize) ?? 0)
        popUp.setAccessibilityLabel(String(localized: "Page Size", bundle: .module))
        textOption.state = .off
        textOption.setAccessibilityIdentifier("pdf.searchableText")
        textOption.toolTip = String(
            localized: "Recognize text on this Mac using the exported images. Lines that overlap redactions are omitted.",
            bundle: .module
        )
        textOption.setAccessibilityHelp(textOption.toolTip)
        let note = NSTextField(wrappingLabelWithString: String(
            localized: "One screenshot a page, in the order History shows them, written as Settings › Screenshots writes every copy.",
            bundle: .module
        ))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.preferredMaxLayoutWidth = 360
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Page Size:", bundle: .module)), popUp],
            [NSGridCell.emptyContentView, textOption],
            [NSGridCell.emptyContentView, note],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.rowAlignment = .firstBaseline
        grid.columnSpacing = 8
        grid.rowSpacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func title(of size: PDFExport.PageSize) -> String {
        switch size {
        case .picture: String(localized: "Same as Each Screenshot", bundle: .module)
        case .a4: String(localized: "A4", bundle: .module)
        case .letter: String(localized: "US Letter", bundle: .module)
        }
    }
}

/// Delayed so small image-only exports finish without flashing a second window.
public final class PDFExportProgress: NSObject, NSWindowDelegate {
    private let total: Int
    private let cancel: () -> Void
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton()
    private var presentation: Task<Void, Never>?

    public init(total: Int, cancel: @escaping () -> Void) {
        self.total = total
        self.cancel = cancel
        super.init()
        panel.title = String(localized: "Exporting PDF…", bundle: .module)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = Double(total)
        bar.setAccessibilityLabel(panel.title)
        button.title = String(localized: "Cancel", bundle: .module)
        button.bezelStyle = .rounded
        button.keyEquivalent = "\u{1b}"
        button.target = self
        button.action = #selector(cancelExport)
        update(completed: 0)
        let row = NSStackView(views: [label, NSView(), button])
        row.orientation = .horizontal
        let stack = NSStackView(views: [bar, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        bar.widthAnchor.constraint(equalToConstant: 320).isActive = true
        row.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.center()
        presentation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.panel.makeKeyAndOrderFront(nil)
        }
    }

    public func update(completed: Int) {
        bar.doubleValue = Double(completed)
        label.stringValue = String(localized: "Page \(min(completed + 1, total)) of \(total)", bundle: .module)
    }

    public func finish() {
        presentation?.cancel()
        panel.delegate = nil
        panel.close()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelExport()
        return false
    }

    @objc private func cancelExport() {
        guard button.isEnabled else { return }
        button.isEnabled = false
        cancel()
    }
}
