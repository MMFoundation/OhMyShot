import AppKit
import OMSCore
import OMSDesign
import SwiftUI

enum GuidesLayoutPopoverPlacement {
    /// Clearance for the popover arrow and the display edge when clamping to a tight screen.
    private static let verticalMargin: CGFloat = 28

    static func preferredEdge(anchorFrame: CGRect, visibleFrame: CGRect) -> NSRectEdge {
        let spaceBelow = max(0, anchorFrame.minY - visibleFrame.minY)
        let spaceAbove = max(0, visibleFrame.maxY - anchorFrame.maxY)
        return spaceBelow >= spaceAbove ? .minY : .maxY
    }

    static func availableHeight(anchorFrame: CGRect, visibleFrame: CGRect) -> CGFloat {
        let spaceBelow = max(0, anchorFrame.minY - visibleFrame.minY)
        let spaceAbove = max(0, visibleFrame.maxY - anchorFrame.maxY)
        return max(0, max(spaceBelow, spaceAbove) - verticalMargin)
    }

    @MainActor
    private static func placement(for anchor: NSView) -> (edge: NSRectEdge, maxHeight: CGFloat?) {
        guard let window = anchor.window, let screen = window.screen else {
            return (.minY, nil)
        }
        let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visibleFrame = screen.visibleFrame
        return (
            preferredEdge(anchorFrame: anchorFrame, visibleFrame: visibleFrame),
            availableHeight(anchorFrame: anchorFrame, visibleFrame: visibleFrame)
        )
    }

    @MainActor
    private static func fitContentSize(
        of contentView: NSView,
        model: LayoutPopoverModel?,
        availableHeight: CGFloat?
    ) -> CGSize? {
        if model?.maxHeight != nil {
            model?.maxHeight = nil
            contentView.invalidateIntrinsicContentSize()
        }
        contentView.layoutSubtreeIfNeeded()
        var contentSize = contentView.fittingSize
        if let availableHeight, availableHeight >= 240,
           contentSize.height.isFinite, contentSize.height > availableHeight {
            let clamped = floor(availableHeight)
            if let model {
                model.maxHeight = clamped
                contentView.invalidateIntrinsicContentSize()
                contentView.layoutSubtreeIfNeeded()
                contentSize = contentView.fittingSize
            }
            contentSize.height = min(contentSize.height, clamped)
        }
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0 else { return nil }
        return contentSize
    }

    @MainActor
    static func show(_ popover: NSPopover, relativeTo anchor: NSView, model: LayoutPopoverModel? = nil) {
        let (edge, maxHeight) = placement(for: anchor)
        if let contentView = popover.contentViewController?.view,
           let contentSize = fitContentSize(of: contentView, model: model, availableHeight: maxHeight) {
            popover.contentSize = contentSize
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }

    @MainActor
    static func resize(_ popover: NSPopover, relativeTo anchor: NSView, model: LayoutPopoverModel? = nil) {
        guard popover.isShown, let contentView = popover.contentViewController?.view else { return }
        let (edge, maxHeight) = placement(for: anchor)
        contentView.invalidateIntrinsicContentSize()
        guard let contentSize = fitContentSize(of: contentView, model: model, availableHeight: maxHeight) else { return }
        guard abs(contentSize.width - popover.contentSize.width) >= 0.5
            || abs(contentSize.height - popover.contentSize.height) >= 0.5 else { return }
        popover.contentSize = contentSize
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }
}

/// The floating toolbar panel for Guides & Layout: borderless, clear, over the canvases, on every Space and
/// over full-screen apps, never key so the canvas keeps the keyboard, and draggable by its background.
@MainActor
final class GuidesToolbar: ScreenCanvasToolbarPanel {
    private let bar: GuidesToolbarView
    private var popover: NSPopover?
    private var popoverModel: LayoutPopoverModel?
    private weak var popoverAnchor: NSView?

    init(
        controller: ScreenGuidesController,
        makePopoverContent: @escaping (LayoutPopoverModel) -> NSViewController = {
            NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: $0))
        }
    ) {
        bar = GuidesToolbarView(controller: controller)
        super.init(bar: bar)
        bar.onOpenLayoutPopover = { [weak self, weak controller] anchor in
            guard let self, let controller else { return }
            self.toggleLayoutPopover(relativeTo: anchor, controller: controller, makeContent: makePopoverContent)
        }
    }

    var isPopoverShown: Bool { popover?.isShown == true }

    func refresh() {
        bar.refresh()
        syncNote()
        if let popoverModel, let controller = bar.controller {
            if popoverModel.unit != controller.unit { popoverModel.unit = controller.unit }
            if popoverModel.config != controller.layout {
                let kindChanged = popoverModel.config.kind != controller.layout.kind
                popoverModel.config = controller.layout
                if kindChanged { scheduleLayoutPopoverResize() }
            }
        }
    }

    func refreshAndResize() {
        refresh()
        resize(toFit: bar)
    }

    func dismissPopover() {
        popover?.performClose(nil)
        popover = nil
        popoverModel = nil
        popoverAnchor = nil
        bar.isLayoutPopoverShown = false
        bar.refresh()
        syncNote()
    }

    /// With Click Through on, the note says where clicks and keys go and how to edit again, unless the Layout popover
    /// stands where it would; the chips' hover tags stand clear of it.
    private func syncNote() {
        showNote(bar.controller?.clicksThrough == true && !isPopoverShown ? ScreenGuidesController.clickThroughNote : nil, for: bar)
    }

    private func scheduleLayoutPopoverResize() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let popover = self.popover, let anchor = self.popoverAnchor else { return }
            GuidesLayoutPopoverPlacement.resize(popover, relativeTo: anchor, model: self.popoverModel)
        }
    }

    private func toggleLayoutPopover(
        relativeTo anchor: NSView, controller: ScreenGuidesController,
        makeContent: (LayoutPopoverModel) -> NSViewController
    ) {
        if let popover, popover.isShown {
            dismissPopover()
            return
        }
        let model = LayoutPopoverModel(config: controller.layout)
        model.unit = controller.unit
        model.backingScale = anchor.window?.backingScaleFactor ?? 2
        model.onChange = { [weak self, weak controller] config, recordUndo in
            let previousKind = controller?.layout.kind
            controller?.updateLayout(config, recordUndo: recordUndo)
            if previousKind != config.kind {
                self?.scheduleLayoutPopoverResize()
            }
        }
        model.onApplyPreset = { [weak self, weak controller] preset in
            controller?.applyLayoutPreset(preset)
            self?.scheduleLayoutPopoverResize()
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = makeContent(model)
        popover.delegate = self
        GuidesLayoutPopoverPlacement.show(popover, relativeTo: anchor, model: model)
        self.popoverModel = model
        self.popover = popover
        self.popoverAnchor = anchor
        bar.isLayoutPopoverShown = true
        bar.refresh()
        syncNote()
    }
}

extension GuidesToolbar: NSPopoverDelegate {
    /// Closed by Escape, a click elsewhere, or its chip: the canvas takes back the keys the popover's fields took, so
    /// G, L, the arrows, and Escape answer without a click that would place a guide, and the note its place.
    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === popover {
            popover = nil
            popoverModel = nil
            popoverAnchor = nil
            bar.isLayoutPopoverShown = false
            bar.refresh()
        }
        bar.controller?.restoreCanvasKeyboardIfNeeded()
        syncNote()
    }
}

/// The glass capsule toolbar for Guides & Layout: placement tools, guide colors, dash & line width,
/// layout grid toggle & configurator, labels, snap, guide sets, undo/redo/clear, click-through, capture, and Done.
@MainActor
final class GuidesToolbarView: ScreenCanvasToolbarView, NSMenuItemValidation {
    enum Action {
        case dashed, lineWidth, layoutToggle, layoutOptions, labels, snap, sets, undo, redo, clear, clickThrough, capture, done
    }

    weak var controller: ScreenGuidesController?
    var onOpenLayoutPopover: ((NSView) -> Void)?
    var isLayoutPopoverShown = false

    private var toolChips: [ScreenGuidesController.Tool: RailChip] = [:]
    private var actionChips: [Action: RailChip] = [:]

    init(controller: ScreenGuidesController) {
        self.controller = controller
        super.init(frame: .zero)
        for (index, tool) in ScreenGuidesController.Tool.allCases.enumerated() {
            let chip = makeToolChip(tool, key: "\(index + 1)")
            chip.setButtonType(.onOff)
            toolChips[tool] = chip
            stack.addArrangedSubview(chip)
        }
        stack.addCapsuleDivider()
        addInks(ScreenGuidesController.colors, action: #selector(clicked(_:)))
        stack.addCapsuleDivider()
        let dashedChip = makeChip(
            image: Self.dashIcon(dashed: controller.dashed),
            name: String(localized: "Line Style", bundle: .module),
            help: String(localized: "Solid or Dashed (D)", bundle: .module), action: #selector(clicked(_:))
        )
        dashedChip.setButtonType(.onOff)
        actionChips[.dashed] = dashedChip
        stack.addArrangedSubview(dashedChip)

        let widthChip = makeLineWidthChip(
            name: controller.lineWidth.name, diameter: controller.lineWidth.dotDiameter, action: #selector(clicked(_:))
        )
        actionChips[.lineWidth] = widthChip
        stack.addArrangedSubview(widthChip)
        stack.addCapsuleDivider()

        let layoutName = String(localized: "Layout Overlay", bundle: .module)
        add(.layoutToggle, symbol: "grid", name: layoutName, help: "\(layoutName) (G)", toggle: true)
        add(.layoutOptions, symbol: "slider.horizontal.3", name: String(localized: "Configure Layout", bundle: .module), help: String(localized: "Configure Layout & Grid…", bundle: .module))
        let labelsName = String(localized: "Labels & Spacing", bundle: .module)
        add(.labels, symbol: "ruler", name: labelsName, help: "\(labelsName) (L)", toggle: true)
        let snapName = String(localized: "Snap to Grid", bundle: .module)
        add(.snap, symbol: "scope", name: snapName, help: "\(snapName) (S)", toggle: true)
        add(.sets, symbol: "bookmark", name: String(localized: "Guide Sets", bundle: .module), help: String(localized: "Guide Sets, Presets & Units", bundle: .module))
        stack.addCapsuleDivider()

        add(.undo, symbol: "arrow.uturn.backward", name: String(localized: "Undo", bundle: .module), help: String(localized: "Undo (⌘Z)", bundle: .module))
        add(.redo, symbol: "arrow.uturn.forward", name: String(localized: "Redo", bundle: .module), help: String(localized: "Redo (⇧⌘Z)", bundle: .module))
        let clear = String(localized: "Clear Guides", bundle: .module)
        add(.clear, symbol: "trash", name: clear, help: "\(clear) (⌘⌫)")
        stack.addCapsuleDivider()

        add(.clickThrough, symbol: "cursorarrow.click.2", name: String(localized: "Click Through", bundle: .module), help: ScreenCanvasToolbarNote.clickThroughHelp, toggle: true)
        add(.capture, symbol: "camera", name: String(localized: "Capture", bundle: .module), help: String(localized: "Capture screen with guides", bundle: .module))
        actionChips[.capture]?.isHidden = controller.onCapture == nil
        let done = String(localized: "Done", bundle: .module)
        add(.done, symbol: "xmark", name: done, help: "\(done) (Esc)")

        finishSetup(label: String(localized: "Guides & Layout", bundle: .module))
    }

    override func refreshChips(fills: Palette) {
        guard let controller else { return }
        for (tool, chip) in toolChips {
            paint(chip, fills: fills, on: tool == controller.tool && !controller.clicksThrough)
        }
        paintInks(ScreenGuidesController.colors, selected: controller.color)
        if let dashedChip = actionChips[.dashed] {
            dashedChip.image = Self.dashIcon(dashed: controller.dashed)
            let stateName = controller.dashed ? String(localized: "Dashed", bundle: .module) : String(localized: "Solid", bundle: .module)
            dashedChip.toolTip = "\(stateName) (D)"
            dashedChip.setAccessibilityValue(stateName)
            paint(dashedChip, fills: fills, on: controller.dashed)
        }
        if let widthChip = actionChips[.lineWidth] {
            widthChip.image = StyleCapsule.sizeDot(diameter: controller.lineWidth.dotDiameter)
            widthChip.toolTip = "\(controller.lineWidth.name) ([ / ])"
            widthChip.setAccessibilityValue(controller.lineWidth.name)
            widthChip.menu = makeLineWidthMenu(
                choices: GuideLineWidth.allCases.map { ($0.name, $0.rawValue) },
                selected: controller.lineWidth.rawValue, action: #selector(lineWidthChosen(_:))
            )
            paint(widthChip, fills: fills)
        }
        paint(actionChips[.layoutToggle], fills: fills, on: controller.layout.isEnabled)
        actionChips[.layoutToggle]?.setAccessibilityValue(controller.layout.isEnabled ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.layoutOptions], fills: fills, on: isLayoutPopoverShown)
        paint(actionChips[.labels], fills: fills, on: controller.showsLabels)
        actionChips[.labels]?.setAccessibilityValue(controller.showsLabels ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.snap], fills: fills, on: controller.snapsToGrid)
        actionChips[.snap]?.setAccessibilityValue(controller.snapsToGrid ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.sets], fills: fills)
        paint(actionChips[.undo], fills: fills, enabled: controller.canUndo)
        paint(actionChips[.redo], fills: fills, enabled: controller.canRedo)
        paint(actionChips[.clear], fills: fills, enabled: controller.hasGuides)

        paintClickThrough(
            actionChips[.clickThrough], fills: fills, on: controller.clicksThrough,
            resumeHelp: String(localized: "Click here to resume editing guides", bundle: .module)
        )
        if let captureChip = actionChips[.capture] {
            captureChip.isHidden = controller.onCapture == nil
            paint(captureChip, fills: fills)
        }
        paint(actionChips[.done], fills: fills)
    }

    private func add(_ action: Action, symbol: String, name: String, help: String, toggle: Bool = false) {
        let chip = makeChip(symbol: symbol, name: name, help: help, action: #selector(clicked(_:)))
        chip.setButtonType(toggle ? .onOff : .momentaryChange)
        actionChips[action] = chip
        stack.addArrangedSubview(chip)
    }

    private func makeToolChip(_ tool: ScreenGuidesController.Tool, key: String) -> RailChip {
        let image: NSImage = switch tool {
        case .select:
            NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: tool.name)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) ?? NSImage()
        case .horizontal:
            Self.guideIcon(vertical: false)
        case .vertical:
            Self.guideIcon(vertical: true)
        case .crosshair:
            Self.crosshairGuideIcon()
        }
        return makeChip(image: image, name: tool.name, help: "\(tool.name) (\(key))", action: #selector(clicked(_:)))
    }

    func makeSetsMenu() -> NSMenu? {
        guard let controller else { return nil }
        let menu = NSMenu()

        let saveItem = NSMenuItem(title: String(localized: "Save Current Set…", bundle: .module), action: #selector(saveSetClicked), keyEquivalent: "")
        saveItem.target = self
        saveItem.isEnabled = canSaveCurrentSet
        menu.addItem(saveItem)

        if !controller.sets.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem.sectionHeader(title: String(localized: "Saved Sets", bundle: .module))
            menu.addItem(header)
            for set in controller.sets {
                let item = NSMenuItem(title: set.name, action: #selector(loadSetClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = set.id
                let sub = NSMenu()
                func addSetAction(_ title: String, _ action: Selector) {
                    let actionItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
                    actionItem.target = self
                    actionItem.representedObject = set.id
                    sub.addItem(actionItem)
                }
                addSetAction(String(localized: "Apply Set", bundle: .module), #selector(loadSetClicked(_:)))
                addSetAction(String(localized: "Overwrite with Current", bundle: .module), #selector(updateSetClicked(_:)))
                addSetAction(String(localized: "Rename…", bundle: .module), #selector(renameSetClicked(_:)))
                sub.addItem(.separator())
                addSetAction(String(localized: "Delete Set", bundle: .module), #selector(deleteSetClicked(_:)))
                item.submenu = sub
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let quickHeader = NSMenuItem.sectionHeader(title: String(localized: "Quick Guides", bundle: .module))
        menu.addItem(quickHeader)
        let centerItem = NSMenuItem(title: String(localized: "Add Center Guides", bundle: .module), action: #selector(addCenterGuidesClicked), keyEquivalent: "")
        centerItem.target = self
        menu.addItem(centerItem)
        let thirdsItem = NSMenuItem(title: String(localized: "Add Rule of Thirds", bundle: .module), action: #selector(addRuleOfThirdsClicked), keyEquivalent: "")
        thirdsItem.target = self
        menu.addItem(thirdsItem)

        menu.addItem(.separator())
        let unitsHeader = NSMenuItem.sectionHeader(title: String(localized: "Units", bundle: .module))
        menu.addItem(unitsHeader)
        let pointsItem = NSMenuItem(title: String(localized: "Points (pt)", bundle: .module), action: #selector(setPointsUnit), keyEquivalent: "")
        pointsItem.target = self
        pointsItem.state = controller.unit == .points ? .on : .off
        menu.addItem(pointsItem)
        let pixelsItem = NSMenuItem(title: String(localized: "Pixels (px)", bundle: .module), action: #selector(setPixelsUnit), keyEquivalent: "")
        pixelsItem.target = self
        pixelsItem.state = controller.unit == .pixels ? .on : .off
        menu.addItem(pixelsItem)

        return menu
    }

    @objc private func lineWidthChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let width = GuideLineWidth(rawValue: raw) else { return }
        controller?.choose(width)
    }

    private var canSaveCurrentSet: Bool {
        guard let controller else { return false }
        return controller.hasGuides || controller.layout.isEnabled
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(saveSetClicked) || canSaveCurrentSet
    }

    @objc private func saveSetClicked() {
        guard canSaveCurrentSet else { return }
        controller?.promptSaveCurrentSet()
    }

    @objc private func loadSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.applySet(id: id)
    }

    @objc private func updateSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.overwriteSet(id: id)
    }

    @objc private func renameSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.promptRenameSet(id: id)
    }

    @objc private func deleteSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.deleteSet(id: id)
    }

    @objc private func addCenterGuidesClicked() {
        controller?.addCenterGuidesOnActiveDisplay()
    }

    @objc private func addRuleOfThirdsClicked() {
        controller?.addRuleOfThirdsOnActiveDisplay()
    }

    @objc private func setPointsUnit() {
        controller?.setUnit(.points)
    }

    @objc private func setPixelsUnit() {
        controller?.setUnit(.pixels)
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let controller else { return }
        if let tool = toolChips.first(where: { $0.value === sender })?.key {
            controller.choose(tool)
        } else if let index = inkChips.firstIndex(where: { $0 === sender }) {
            controller.choose(ScreenGuidesController.colors[index])
        } else if let action = actionChips.first(where: { $0.value === sender })?.key {
            switch action {
            case .dashed: controller.toggleDashed()
            case .lineWidth: controller.cycleLineWidth()
            case .layoutToggle: controller.toggleLayout()
            case .layoutOptions: onOpenLayoutPopover?(sender)
            case .labels: controller.toggleLabels()
            case .snap: controller.toggleSnapToGrid()
            case .sets:
                makeSetsMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 6), in: sender)
            case .undo: controller.undo()
            case .redo: controller.redo()
            case .clear: controller.clearGuides()
            case .clickThrough: controller.setClicksThrough(!controller.clicksThrough)
            case .capture: controller.capture()
            case .done: controller.stop()
            }
        }
        refresh()
    }

    // MARK: Custom Crisp Template Icons

    private static func guideIcon(vertical: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.6
            line.lineCapStyle = .round
            func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
            }
            line.move(to: point(2, 9))
            line.line(to: point(16, 9))
            // Small end ticks so it reads immediately as an alignment guide.
            for end: CGFloat in [2.5, 15.5] {
                line.move(to: point(end, 6.5))
                line.line(to: point(end, 11.5))
            }
            line.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func crosshairGuideIcon() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.5
            line.lineCapStyle = .round
            line.move(to: CGPoint(x: 2.5, y: 9))
            line.line(to: CGPoint(x: 15.5, y: 9))
            line.move(to: CGPoint(x: 9, y: 2.5))
            line.line(to: CGPoint(x: 9, y: 15.5))
            line.stroke()
            let dot = NSBezierPath(ovalIn: CGRect(x: 7.25, y: 7.25, width: 3.5, height: 3.5))
            NSColor.black.setFill()
            dot.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func dashIcon(dashed: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.8
            path.lineCapStyle = .round
            if dashed {
                path.setLineDash([3, 3], count: 2, phase: 0)
            }
            path.move(to: CGPoint(x: 2.5, y: 9))
            path.line(to: CGPoint(x: 15.5, y: 9))
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    #if DEBUG
    var debugLook: (
        toolsOn: [ScreenGuidesController.Tool],
        layoutOn: Bool,
        labelsOn: Bool,
        snapOn: Bool,
        dashedOn: Bool,
        undo: Bool,
        redo: Bool,
        clear: Bool,
        clicksThrough: Bool
    ) {
        (
            ScreenGuidesController.Tool.allCases.filter { toolChips[$0]?.state == .on },
            actionChips[.layoutToggle]?.state == .on,
            actionChips[.labels]?.state == .on,
            actionChips[.snap]?.state == .on,
            actionChips[.dashed]?.state == .on,
            actionChips[.undo]?.isEnabled == true,
            actionChips[.redo]?.isEnabled == true,
            actionChips[.clear]?.isEnabled == true,
            actionChips[.clickThrough]?.state == .on
        )
    }

    var debugHasCaptureChip: Bool {
        !(actionChips[.capture]?.isHidden ?? true)
    }

    var debugClickThroughTooltip: String? {
        actionChips[.clickThrough]?.toolTip
    }
    #endif
}

extension GuideLineWidth {
    var name: String {
        switch self {
        case .hairline: String(localized: "Hairline (1 px)", bundle: .module)
        case .thin: String(localized: "Thin (1 pt)", bundle: .module)
        case .medium: String(localized: "Medium (2 pt)", bundle: .module)
        }
    }
}
