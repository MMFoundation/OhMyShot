import AppKit
import CoreImage
import ScreenCaptureKit
import OMSCore
import OMSDesign

// MARK: - All-In-One window pixels

@MainActor
final class OverlayWindowSnapshotSession {
    struct SetupCaptureContext {
        let area: CGRect
        let display: DisplayInfo
    }

    @MainActor
    struct TransientPregrabContext {
        let scene: WindowCatalog.CaptureScene?
        let layout: DisplayLayout
        let settings: OverlayController.WindowSnapshotOptions?
        let pointer: CGPoint
        let display: DisplayInfo
        let capturesFallbackDisplays: Bool
        let isCurrent: () -> Bool
        let currentLayout: () -> DisplayLayout
        let overlayWindowIDs: () -> Set<CGWindowID>
        let captureDisplay: (DisplayInfo) async throws -> CapturedFrame
        let didFinish: () -> Void
    }

    let snapshotScheduler = WindowSnapshotScheduler()
    var snapshotStore: WindowSnapshotStore?
    var cursorSnapshotStore: WindowSnapshotStore?
    var refreshSnapshotCatalog: (() async throws -> Void)?
    var loadSnapshotChoices: ((Bool) async throws -> [WindowCatalog.Choice])?
    private var startupSnapshotTask: Task<Void, Never>?
    private var hoverSnapshotTask: Task<Void, Never>?
    private var hoverSnapshotTarget: WindowTarget?
    private var previewBlurJobs: [CGWindowID: Task<Void, Never>] = [:]
    private var previewBlurImages: [CGWindowID: (source: ObjectIdentifier, image: CGImage?)] = [:]
    private var selectionSnapshotTask: Task<Void, Never>?
    var setupSnapshots: [WindowSnapshot]?
    var deferredCapture: AllInOneChoice?
    private var frozenWindowDisplays: [CGDirectDisplayID: (frame: CapturedFrame, targets: [WindowTarget], capturedAt: Date)] = [:]
    private var transientWindowSnapshots: [CGWindowID: WindowSnapshot] = [:]
    private var transientWindowTask: Task<Void, Never>?
    private var confirmedPickerSnapshot: WindowSnapshot?
    private var pickerHandoff: [WindowSnapshot] = []
    private var frozenWindowSnapshots: [CGWindowID: WindowSnapshot] = [:]

    var hasSelectionTask: Bool { selectionSnapshotTask != nil }
    var hasTransientWindowTask: Bool { transientWindowTask != nil }
    var hasNativeWindowSnapshot: Bool { transientWindowSnapshots.values.contains { !$0.isFrozenDisplayCrop } }

    func beginOverlaySession() -> [WindowSnapshot] {
        frozenWindowDisplays = [:]
        let handoff = pickerHandoff
        pickerHandoff = []
        transientWindowSnapshots = Dictionary(uniqueKeysWithValues: handoff.map { ($0.target.id, $0) })
        confirmedPickerSnapshot = nil
        frozenWindowSnapshots = [:]
        return handoff
    }

    func clearOverlaySessionData() {
        frozenWindowDisplays = [:]
        transientWindowSnapshots = [:]
        confirmedPickerSnapshot = nil
        frozenWindowSnapshots = [:]
    }

    func preservePickerHandoff(_ snapshots: [WindowSnapshot]) {
        pickerHandoff = snapshots
    }

    func confirmPickerSnapshot(_ snapshot: WindowSnapshot) {
        confirmedPickerSnapshot = snapshot
    }

    func injectPregrabbedWindow(_ snapshot: WindowSnapshot) {
        transientWindowSnapshots[snapshot.target.id] = snapshot
    }

    func transientSnapshot(for target: WindowTarget) -> WindowSnapshot? {
        transientWindowSnapshots[target.id]
    }

    func waitForTransientWindowPregrab() async {
        await transientWindowTask?.value
    }

    func cancelTransientWindowPregrab() {
        transientWindowTask?.cancel()
        transientWindowTask = nil
    }

    func configure(
        controller: OverlayController, capturer: ScreenCapturer, in layout: DisplayLayout,
        options: OverlayController.WindowSnapshotOptions?
    ) {
        guard let options else { return }
        let sessionID = UUID()
        let source = capturer.windowSnapshotSource(
            sessionID: sessionID, layout: layout, shadow: options.shadow,
            showsCursor: !controller.isAllInOne && options.showsCursor
        )
        if controller.isAllInOne, options.showsCursor {
            cursorSnapshotStore = WindowSnapshotStore(
                sessionID: sessionID, scheduler: snapshotScheduler
            ) { target in
                PopupWindowPixels.processingNativeSnapshot(try await source.capture(target, showsCursor: true))
            }
        }
        snapshotStore = WindowSnapshotStore(sessionID: sessionID, scheduler: snapshotScheduler) { [weak self] target in
            try await Self.captureSelectionSnapshot(
                target, sessionID: sessionID, native: { try await source.capture($0) },
                pregrab: { self?.pregrabbedWindow(for: target) },
                fallback: { self?.frozenWindowSnapshot(for: target) }
            )
        }
        refreshSnapshotCatalog = { try await source.refreshWindowCatalog() }
        loadSnapshotChoices = { [weak self, weak controller] refreshing in
            guard let self, let controller else { return [] }
            return try await self.loadCatalogChoices(
                from: source, controller: controller, refreshing: refreshing
            )
        }
    }

    private func loadCatalogChoices(
        from source: ScreenCapturer.WindowSnapshotSource, controller: OverlayController, refreshing: Bool
    ) async throws -> [WindowCatalog.Choice] {
        let visible = controller.visibleWindowSnapshotChoices(refreshing: refreshing)
        do {
            let choices = try await source.availableWindows(refreshing: refreshing)
            return WindowCatalog.mergingVisible(visible, with: choices)
        } catch {
            try Task.checkCancellation()
            guard !visible.isEmpty else { throw error }
            return WindowCatalog.mergingVisible(visible, with: [])
        }
    }

    func close() {
        cancelTransientWindowPregrab()
        cancelHoverSnapshot()
        cancelStartupSnapshots()
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = nil
        for job in previewBlurJobs.values { job.cancel() }
        previewBlurJobs.removeAll()
        previewBlurImages.removeAll()
        setupSnapshots = nil
        deferredCapture = nil
        snapshotStore?.close()
        snapshotStore = nil
        cursorSnapshotStore?.close()
        cursorSnapshotStore = nil
        refreshSnapshotCatalog = nil
        loadSnapshotChoices = nil
    }

    func startTransientWindowPregrab(_ context: TransientPregrabContext) {
        let pending = context.scene?.targets.filter { pregrabbedWindow(for: $0) == nil } ?? []
        let targets = Self.transientPregrabTargets(pending, near: context.pointer, on: context.display)
        guard !targets.isEmpty else { return }
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: context.layout, shadow: context.settings?.shadow ?? false, showsCursor: false,
            loadWindows: { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).windows }
        )
        let fallbackDisplays = transientFallbackDisplays(for: targets, context: context)
        transientWindowTask = Task { [weak self] in
            await self?.captureTransientPregrabs(
                targets, source: source, fallbackDisplays: fallbackDisplays, context: context
            )
        }
    }

    private func transientFallbackDisplays(
        for targets: [WindowTarget], context: TransientPregrabContext
    ) -> [DisplayInfo] {
        guard context.capturesFallbackDisplays, let scene = context.scene else { return [] }
        let fallbackIDs = Set(scene.unobscured.compactMap { target in
            context.layout.displays.first { $0.frame.contains(target.frame) }?.id
        })
        return context.layout.displays.filter { candidate in
            fallbackIDs.contains(candidate.id) && targets.contains { candidate.frame.contains($0.frame) }
        }
    }

    private func captureTransientPregrabs(
        _ targets: [WindowTarget], source: ScreenCapturer.WindowSnapshotSource,
        fallbackDisplays: [DisplayInfo], context: TransientPregrabContext
    ) async {
        let captures = transientWindowCaptureTasks(targets, source: source, context: context)
            + transientDisplayCaptureTasks(fallbackDisplays, context: context)
        await Self.beforeTakingFocus {
            for capture in captures { await capture.value }
        }
        captures.forEach { $0.cancel() }
        guard !Task.isCancelled, context.isCurrent() else { return }
        context.didFinish()
    }

    private func transientWindowCaptureTasks(
        _ targets: [WindowTarget], source: ScreenCapturer.WindowSnapshotSource, context: TransientPregrabContext
    ) -> [Task<Void, Never>] {
        targets.map { target in
            Task { [weak self] in
                guard let self else { return }
                let showsCursor = context.settings?.showsCursor == true && target.frame.contains(context.pointer)
                guard let raw = await transientWindowSnapshot(target, source: source, showsCursor: showsCursor) else { return }
                guard !Task.isCancelled, context.isCurrent() else { return }
                guard Self.matchesWindowFrame(raw.frame.frame, target.frame) else { return }
                transientWindowSnapshots[target.id] = PopupWindowPixels.processingNativeSnapshot(raw)
            }
        }
    }

    private func transientWindowSnapshot(
        _ target: WindowTarget, source: ScreenCapturer.WindowSnapshotSource, showsCursor: Bool
    ) async -> WindowSnapshot? {
        let initial = try? await source.capture(target, showsCursor: showsCursor)
        if let initial { return initial }
        guard !Task.isCancelled else { return nil }
        guard WindowCatalog.owner(of: target.id) == target.pid else { return nil }
        // A just-opened menu can reach WindowServer before it is shareable. Give it one more turn while focused.
        try? await Task.sleep(for: .milliseconds(45))
        return try? await source.capture(target, showsCursor: showsCursor, refreshing: true)
    }

    private func transientDisplayCaptureTasks(
        _ displays: [DisplayInfo], context: TransientPregrabContext
    ) -> [Task<Void, Never>] {
        displays.map { display in
            Task { [weak self] in
                guard let self else { return }
                guard let frame = try? await context.captureDisplay(display) else { return }
                guard !Task.isCancelled, context.isCurrent() else { return }
                retainFrozenWindowDisplay(
                    frame, scene: context.scene, layout: context.currentLayout(),
                    overlayWindowIDs: context.overlayWindowIDs()
                )
            }
        }
    }

    func retainFrozenWindowDisplay(
        _ frame: CapturedFrame, scene: WindowCatalog.CaptureScene?, layout: DisplayLayout,
        overlayWindowIDs: Set<CGWindowID>
    ) {
        guard let scene, frozenWindowDisplays[frame.displayID] == nil,
              let display = layout.display(id: frame.displayID), frame.frame == display.frame,
              abs(CGFloat(frame.image.height) - frame.frame.height * frame.pixelsPerPoint) <= 1 else { return }
        let candidates = scene.unobscured.filter { frame.frame.contains($0.frame) }
        guard !candidates.isEmpty else { return }
        // Compare before and after the capture. The visible scene must still have the same window
        // bounds and no foreground intersection. The overlay panels are excluded from the pixels.
        let current = WindowCatalog.captureScene(layout: layout, excludingOccluders: overlayWindowIDs)
        let verified = candidates.filter { current.unobscured.contains($0) }
        guard !verified.isEmpty else { return }
        frozenWindowDisplays[frame.displayID] = (frame, verified, Date())
    }

    func pregrabbedWindow(for target: WindowTarget) -> WindowSnapshot? {
        if let confirmedPickerSnapshot, confirmedPickerSnapshot.target == target { return confirmedPickerSnapshot }
        guard target.isFocusSensitive, let snapshot = transientWindowSnapshots[target.id],
              snapshot.target.pid == target.pid,
              snapshot.target.frame == target.frame || snapshot.frame.frame == target.frame else { return nil }
        return snapshot
    }

    func frozenWindowSnapshot(for target: WindowTarget) -> WindowSnapshot? {
        if let snapshot = frozenWindowSnapshots[target.id], snapshot.target == target { return snapshot }
        guard let display = frozenWindowDisplays.values.first(where: { $0.targets.contains(target) }),
              let crop = display.frame.cropped(to: target.frame) else { return nil }
        let snapshot = WindowSnapshot(
            sessionID: UUID(), target: target, frame: crop, pictureFrame: crop.frame,
            pixelsPerPoint: display.frame.pixelsPerPoint, capturedAt: display.capturedAt, isFrozenDisplayCrop: true
        )
        frozenWindowSnapshots[target.id] = snapshot
        return snapshot
    }

    static func transientPregrabTargets(
        _ targets: [WindowTarget], near pointer: CGPoint, on display: DisplayInfo
    ) -> [WindowTarget] {
        let candidates = targets.filter { $0.isFocusSensitive && !$0.isElevatedDisplayCovering }
        let underPointer = candidates.filter { $0.frame.contains(pointer) }
        let nearby = candidates.filter { !$0.frame.contains(pointer) && $0.frame.intersects(display.frame) }
        let elsewhere = candidates.filter { !$0.frame.intersects(display.frame) && !$0.frame.contains(pointer) }
        return Array((underPointer + nearby + elsewhere).prefix(3))
    }

    private static func matchesWindowFrame(_ captured: CGRect, _ expected: CGRect) -> Bool {
        abs(captured.minX - expected.minX) <= 1 && abs(captured.minY - expected.minY) <= 1
            && abs(captured.maxX - expected.maxX) <= 1 && abs(captured.maxY - expected.maxY) <= 1
    }

    static func captureSelectionSnapshot(
        _ target: WindowTarget, sessionID: UUID, native: (WindowTarget) async throws -> WindowSnapshot,
        pregrab: () -> WindowSnapshot?, fallback: () -> WindowSnapshot?
    ) async throws -> WindowSnapshot {
        let selected: WindowSnapshot
        if let snapshot = pregrab() ?? (target.isFocusSensitive ? fallback() : nil) {
            selected = snapshot
        } else {
            do {
                return PopupWindowPixels.processingNativeSnapshot(try await native(target))
            } catch {
                try Task.checkCancellation()
                guard let snapshot = pregrab() ?? fallback() else { throw error }
                selected = snapshot
            }
        }
        return WindowSnapshot(
            sessionID: sessionID, target: target, frame: selected.frame, pictureFrame: selected.pictureFrame,
            pixelsPerPoint: selected.pixelsPerPoint, capturedAt: selected.capturedAt,
            isFrozenDisplayCrop: selected.isFrozenDisplayCrop
        )
    }

    static func beforeTakingFocus(
        timeout: Duration = .milliseconds(400), capture: @escaping @MainActor () async -> Void
    ) async {
        let (completion, signal) = AsyncStream<Void>.makeStream()
        let work = Task {
            await capture()
            signal.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            signal.finish()
        }
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
        work.cancel()
        deadline.cancel()
    }

    /// Bounds are a conservative overlap estimate for startup priority only. All candidates remain selectable.
    static func startupWindowTargets(
        _ windows: [WindowTarget], on display: DisplayInfo, near pointer: CGPoint, shadow: Bool
    ) -> [WindowTarget] {
        let visible = windows.map { $0.frame.intersection(display.frame) }
        let clear = windows.indices.filter { index in
            let part = visible[index]
            return !part.isEmpty && !part.isNull
                && !visible[..<index].contains { !$0.intersection(part).isEmpty }
        }
        let underPointer = clear.first { visible[$0].contains(pointer) }
        let order = underPointer.map { [$0] + clear.filter { $0 != underPointer } } ?? clear
        let allowance: CGFloat = shadow ? 128 : 0
        var remainingPixels: CGFloat = 12_000_000
        var targets: [WindowTarget] = []
        for index in order {
            let target = windows[index]
            let width = ceil((target.frame.width + allowance) * display.pixelsPerPoint)
            let height = ceil((target.frame.height + allowance) * display.pixelsPerPoint)
            let pixels = width * height
            guard pixels.isFinite, pixels > 0, pixels <= remainingPixels else { continue }
            targets.append(target)
            remainingPixels -= pixels
            if targets.count == 3 { break }
        }
        return targets
    }

    func startWindowPrefetch(
        controller: OverlayController, _ windows: [WindowTarget], on display: DisplayInfo, near pointer: CGPoint
    ) {
        guard !controller.allInOneAreaOnly, controller.allInOneMode == nil, !controller.hasActiveDrag,
              controller.allInOneSetup == nil, controller.windowPicker == nil,
              let store = snapshotStore else { return }
        let targets = Self.startupWindowTargets(
            windows, on: display, near: pointer,
            shadow: controller.options.allInOne?.windowSnapshots?.shadow ?? false
        )
        guard !targets.isEmpty else { return }
        cancelStartupSnapshots()
        startupSnapshotTask = Task { [weak self] in
            let probe = LatencyProbe("overlay.window-startup-prefetch")
            defer { probe.end() }
            guard let self else { return }
            for target in targets {
                guard !Task.isCancelled else { return }
                await self.prefetchStartupSnapshot(target, from: store)
            }
        }
    }

    private func prefetchStartupSnapshot(_ target: WindowTarget, from store: WindowSnapshotStore) async {
        guard !Task.isCancelled else { return }
        guard let snapshot = try? await store.snapshot(for: target, priority: .prefetch) else { return }
        guard !Task.isCancelled else { return }
        store.retainStartupSnapshot(snapshot)
    }

    func cancelStartupSnapshots() {
        startupSnapshotTask?.cancel()
        startupSnapshotTask = nil
    }

    func cancelHoverSnapshot() {
        hoverSnapshotTask?.cancel()
        hoverSnapshotTask = nil
        hoverSnapshotTarget = nil
    }

    func prepareAllInOneSetupSnapshots(
        controller: OverlayController, _ setup: AllInOneSetupView, targets: [WindowTarget]
    ) {
        cancelHoverSnapshot()
        clearSelectionSnapshots(controller: controller, retaining: controller.holdsStill ? targets : [])
        if !controller.holdsStill { snapshotStore?.discardUnpinned() }
        if !targets.isEmpty { prepareSetupSnapshots(controller: controller, setup, targets: targets) }
    }

    func clearAllInOneSetupSnapshots(controller: OverlayController) {
        clearSelectionSnapshots(controller: controller)
    }

    func updateHoverSnapshot(controller: OverlayController, for target: WindowTarget?) {
        renderWindowPreviews(controller: controller, hovering: target)
        guard hoverSnapshotTarget != target else { return }
        cancelHoverSnapshot()
        guard let target, let snapshotStore else { return }
        hoverSnapshotTarget = target
        guard snapshotStore.cached(target) == nil else { return }
        let controller = controller
        hoverSnapshotTask = Task { [weak self, weak controller] in
            let probe = LatencyProbe("overlay.window-hover-ready")
            do {
                try await Task.sleep(for: .milliseconds(120))
                _ = try await snapshotStore.snapshot(for: target, priority: .prefetch)
                try Task.checkCancellation()
                guard let self, let controller, self.hoverSnapshotTarget == target,
                      controller.windowPicker == nil, controller.allInOneSetup == nil else { return }
                self.renderWindowPreviews(controller: controller, hovering: target)
                probe.end()
            } catch {
                // An explicit selection retries unavailable hover frames at selection priority.
            }
        }
    }

    private func renderWindowPreviews(controller: OverlayController, hovering target: WindowTarget?) {
        guard controller.allInOneSetup == nil else { return }
        var selected = controller.allInOneSelectedWindows
        if let target, !selected.contains(target) { selected.append(target) }
        let targets = selected.count > 1 ? orderedForComposition(controller: controller, selected) : selected
        let catalog = controller.hoverWindows.isEmpty ? controller.windows : controller.hoverWindows
        let snapshots = targets.compactMap { snapshotStore?.cached($0) ?? controller.pregrabbedWindow(for: $0) }
        let renderedIDs = Set(snapshots.map(\.target.id))
        let occlusion = Dictionary(uniqueKeysWithValues: snapshots.compactMap { snapshot -> (CGWindowID, [CGRect])? in
            guard let index = catalog.firstIndex(where: { $0.id == snapshot.target.id }) else { return nil }
            let picture = snapshot.selectionPictureFrame(in: controller.currentLayout)
            let overlaps = catalog[..<index].compactMap { front -> CGRect? in
                // Display-sized overlays may be transparent across almost all their bounds.
                guard !front.isElevatedDisplayCovering, !renderedIDs.contains(front.id) else { return nil }
                let overlap = front.frame.intersection(picture)
                return overlap.isEmpty ? nil : overlap
            }
            return overlaps.isEmpty ? nil : (snapshot.target.id, overlaps)
        })
        let activeIDs = Set(occlusion.keys)
        for id in Array(previewBlurJobs.keys) where !activeIDs.contains(id) {
            previewBlurJobs.removeValue(forKey: id)?.cancel()
        }
        previewBlurImages = previewBlurImages.filter { activeIDs.contains($0.key) }
        for snapshot in snapshots where activeIDs.contains(snapshot.target.id) {
            prepareOccludedPreview(controller: controller, for: snapshot)
        }
        let blurred = previewBlurImages.compactMapValues(\.image)
        for entry in controller.entries.values {
            entry.view.showWindowPreviews(snapshots, occlusion: occlusion, blurred: blurred)
        }
    }

    private func prepareOccludedPreview(controller: OverlayController, for snapshot: WindowSnapshot) {
        let id = snapshot.target.id
        let image = snapshot.frame.image
        let key = ObjectIdentifier(image)
        guard previewBlurImages[id]?.source != key, previewBlurJobs[id] == nil else { return }
        previewBlurImages[id] = nil
        let controller = controller
        previewBlurJobs[id] = Task { [weak self, weak controller] in
            let blurred = await Task.detached(priority: .userInitiated) {
                Self.blurOccludedPreview(image, pixelsPerPoint: snapshot.pixelsPerPoint)
            }.value
            guard let self, !Task.isCancelled else { return }
            previewBlurJobs[id] = nil
            previewBlurImages[id] = (key, blurred)
            guard let controller else { return }
            self.renderWindowPreviews(controller: controller, hovering: self.hoverSnapshotTarget)
        }
    }

    nonisolated static func blurOccludedPreview(_ image: CGImage, pixelsPerPoint: CGFloat) -> CGImage? {
        let scale = min(1, 640 / CGFloat(max(image.width, image.height)))
        let reduced = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = reduced.clampedToExtent()
            .applyingGaussianBlur(sigma: max(1, 9 * pixelsPerPoint * scale))
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(blurred, from: reduced.extent.integral)
    }

    func clearSelectionSnapshots(controller: OverlayController, retaining targets: [WindowTarget] = []) {
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = nil
        setupSnapshots = nil
        deferredCapture = nil
        cursorSnapshotStore?.discardUnpinned()
        for job in previewBlurJobs.values { job.cancel() }
        previewBlurJobs.removeAll()
        previewBlurImages.removeAll()
        snapshotStore?.retainPins(for: targets)
        for entry in controller.entries.values { entry.view.showWindowPreviews([]) }
    }

    func acquireShiftSelectionSnapshots(controller: OverlayController, _ targets: [WindowTarget]) {
        clearSelectionSnapshots(controller: controller, retaining: targets)
        guard let store = snapshotStore, !targets.isEmpty else { return }
        let controller = controller
        selectionSnapshotTask = Task { [weak self, weak controller] in
            do {
                for target in targets {
                    let snapshot = try await store.snapshot(for: target, priority: .selection)
                    try Task.checkCancellation()
                    try store.pin(snapshot)
                }
            } catch {
                guard !Task.isCancelled else { return }
                controller?.onWindowSnapshotError?(targets[0].frame)
            }
            guard !Task.isCancelled else { return }
            guard let self, let controller else { return }
            self.selectionSnapshotTask = nil
            self.renderWindowPreviews(controller: controller, hovering: self.hoverSnapshotTarget)
        }
    }

    /// Drawing order for the selected windows. The selection itself keeps the user's order for attribution.
    func orderedForComposition(controller: OverlayController, _ targets: [WindowTarget]) -> [WindowTarget] {
        let catalog = controller.hoverWindows.isEmpty ? controller.windows : controller.hoverWindows
        let order = (catalog.isEmpty ? controller.windowSelectionTargets(in: controller.currentLayout) : catalog).map(\.id)
        return targets.sorted {
            (order.firstIndex(of: $0.id) ?? Int.max) > (order.firstIndex(of: $1.id) ?? Int.max)
        }
    }

    /// Use the topmost selected window under the pointer for the one cursor-bearing capture.
    static func cursorSnapshotTarget(in backToFront: [WindowTarget], at point: CGPoint) -> WindowTarget? {
        backToFront.last { $0.frame.contains(point) }
    }

    static func refreshSnapshotCatalogBestEffort(_ refresh: (() async throws -> Void)?) async throws {
        guard let refresh else { return }
        do {
            try await refresh()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
    }

    func prepareSetupSnapshots(
        controller: OverlayController, _ setup: AllInOneSetupView, targets: [WindowTarget], retrying: Bool = false
    ) {
        guard let store = snapshotStore, !targets.isEmpty else { return }
        let ordered = orderedForComposition(controller: controller, targets)
        let cursorTarget = Self.cursorSnapshotTarget(in: ordered, at: controller.pointer ?? NSEvent.mouseLocation)
        let cursorStore = cursorSnapshotStore
        let refreshCatalog = retrying ? refreshSnapshotCatalog : nil
        setup.setWindowSnapshotStatus(String(localized: "Loading preview…", bundle: .module))
        let controller = controller
        selectionSnapshotTask = Task { [weak self, weak setup, weak controller] in
            do {
                try await Self.refreshSnapshotCatalogBestEffort(refreshCatalog)
                let snapshots = try await Self.loadSetupSnapshots(ordered, store: store, cursorStore: cursorStore, cursorTarget: cursorTarget)
                guard let self, let setup, let controller,
                      controller.setup === setup, store === self.snapshotStore else { return }
                try await self.showReadySetupSnapshots(controller: controller, snapshots, in: setup)
            } catch {
                guard let self, let setup, let controller, controller.setup === setup,
                      store === self.snapshotStore, !Task.isCancelled else { return }
                self.showSetupSnapshotFailure(controller: controller, error, in: setup)
            }
        }
    }

    private static func loadSetupSnapshots(
        _ ordered: [WindowTarget], store: WindowSnapshotStore, cursorStore: WindowSnapshotStore?, cursorTarget: WindowTarget?
    ) async throws -> [WindowSnapshot] {
        var withCursor: WindowSnapshot?
        if let cursorStore, let cursorTarget, !cursorTarget.isFocusSensitive {
            withCursor = try? await cursorStore.snapshot(for: cursorTarget, priority: .selection)
            try Task.checkCancellation()
        }
        if let withCursor {
            store.retainPins(for: ordered.filter { $0 != withCursor.target })
        }

        var snapshots: [WindowSnapshot] = []
        for target in ordered {
            if let withCursor, withCursor.target == target {
                snapshots.append(withCursor)
                continue
            }
            let snapshot = try await store.snapshot(for: target, priority: .selection)
            try Task.checkCancellation()
            try store.pin(snapshot)
            snapshots.append(snapshot)
        }
        return snapshots
    }

    private func showReadySetupSnapshots(
        controller: OverlayController, _ snapshots: [WindowSnapshot], in setup: AllInOneSetupView
    ) async throws {
        let layout = controller.currentLayout
        guard WindowSnapshot.fitsCompositeCanvas(snapshots, in: layout) else {
            throw WindowSnapshotStore.StoreError.budgetExceeded
        }
        let frames = snapshots.map { $0.selectionFrame(in: layout) }
        let outputPixelSize = WindowSnapshot.capturePixelSize(snapshots, in: layout)
        controller.allInOneCaptureWindows = selectionTargets(from: snapshots, preserving: controller.allInOneCaptureWindows)
        try await rehostSetupIfNeeded(
            controller: controller, setup: setup, frames: frames, outputPixelSize: outputPixelSize
        )
        finishSetupSnapshots(snapshots, frames: frames, setup: setup, controller: controller)
    }

    private func selectionTargets(
        from snapshots: [WindowSnapshot], preserving originalTargets: [WindowTarget]
    ) -> [WindowTarget] {
        let selectionOrder = Dictionary(
            uniqueKeysWithValues: originalTargets.enumerated().map { ($1.id, $0) }
        )
        return snapshots.map { snapshot in
            let original = snapshot.target
            var target = WindowTarget(
                id: original.id, frame: snapshot.frame.frame, ownerName: original.ownerName,
                title: original.title, pid: original.pid
            )
            target.isPopupMenu = original.isPopupMenu
            target.hasPaddedPopupBounds = original.hasPaddedPopupBounds
            target.isFocusSensitive = original.isFocusSensitive
            target.isElevatedDisplayCovering = original.isElevatedDisplayCovering
            return target
        }.sorted {
            (selectionOrder[$0.id] ?? Int.max) < (selectionOrder[$1.id] ?? Int.max)
        }
    }

    private func rehostSetupIfNeeded(
        controller: OverlayController, setup: AllInOneSetupView, frames: [CGRect], outputPixelSize: CGSize?
    ) async throws {
        guard !setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) else { return }
        let display = try bestSetupDisplay(
            for: frames, in: controller.currentLayout, excluding: setup.display.id
        )
        let entry = try await setupEntryForRehost(controller: controller, setup: setup, on: display)
        setup.removeFromSuperview()
        controller.keepOnly(entry, windowFrames: frames)
        if controller.presentsPanels {
            entry.panel.orderFrontRegardless()
            entry.panel.makeKey()
        }
        setup.move(to: display)
        controller.configureReturnToSelection(for: setup, on: display)
        controller.configureSelectionAction(for: setup, on: display, sizing: false)
        controller.host(setup, in: entry, begins: false)
        guard setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) else {
            throw CaptureError.emptyResult
        }
    }

    private func setupEntryForRehost(
        controller: OverlayController, setup: AllInOneSetupView, on display: DisplayInfo
    ) async throws -> OverlayController.Entry {
        let session = controller.session
        if controller.entries[display.id]?.view.frame()?.frame != display.frame {
            await controller.loadFrames(
                for: [display], session: session, probe: LatencyProbe("overlay.setup-rehost"),
                cancelsOnFirstFailure: false, preFocusDisplays: [display.id]
            ) {}
        }
        try Task.checkCancellation()
        guard controller.isActive, session == controller.session, controller.setup === setup,
              let entry = controller.entries[display.id], entry.view.frame()?.frame == display.frame else {
            throw CaptureError.emptyResult
        }
        return entry
    }

    private func bestSetupDisplay(
        for frames: [CGRect], in layout: DisplayLayout, excluding setupDisplayID: CGDirectDisplayID
    ) throws -> DisplayInfo {
        func overlap(_ display: DisplayInfo) -> CGFloat {
            frames.reduce(0) { total, frame in
                let intersection = frame.intersection(display.frame)
                return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
            }
        }
        guard let display = layout.displays.max(by: { overlap($0) < overlap($1) }),
              overlap(display) > 0, display.id != setupDisplayID else {
            throw CaptureError.emptyResult
        }
        return display
    }

    private func finishSetupSnapshots(
        _ snapshots: [WindowSnapshot], frames: [CGRect], setup: AllInOneSetupView,
        controller: OverlayController
    ) {
        selectionSnapshotTask = nil
        setupSnapshots = snapshots
        controller.updateSecondaryWindowOutlines(frames, excluding: setup.display.id)
        for entry in controller.entries.values { entry.view.showWindowPreviews(snapshots) }
        setup.setWindowSnapshotStatus(nil)
        if let choice = deferredCapture {
            endWithSetupSnapshots(
                controller: controller, snapshots, choice: choice,
                context: SetupCaptureContext(area: setup.area, display: setup.display)
            )
        }
    }

    private func showSetupSnapshotFailure(
        controller: OverlayController, _ error: any Error, in setup: AllInOneSetupView
    ) {
        clearSelectionSnapshots(controller: controller)
        snapshotStore?.discardUnpinned()
        let message = (error as? WindowSnapshotStore.StoreError) == .budgetExceeded
            ? String(localized: "Window capture exceeds the memory budget. Choose fewer or smaller windows.", bundle: .module)
            : String(localized: "Window capture unavailable. Confirm to try again.", bundle: .module)
        setup.setWindowSnapshotStatus(message)
        VoiceOver.announce(message, from: setup)
    }

    func compositeWindowTextFrame(controller: OverlayController, from snapshots: [WindowSnapshot]) -> CapturedFrame? {
        let layout = controller.currentLayout
        let contentBounds = snapshots.reduce(CGRect.null) { $0.union($1.selectionFrame(in: layout)) }
        let pictureBounds = WindowSnapshot.outputPictureFrame(snapshots, in: layout)
        guard let composite = WindowSnapshot.composite(snapshots, in: layout) else { return nil }
        if contentBounds == pictureBounds { return composite }
        return composite.cropped(
            to: contentBounds, mappedFrom: pictureBounds, pixelsPerPoint: WindowSnapshot.outputScale(snapshots)
        )
    }

    func captureAllInOneTextWithFocusSensitiveTargets(
        controller: OverlayController, _ selectedTargets: [WindowTarget], area: CGRect, display: DisplayInfo
    ) {
        let ordered = orderedForComposition(controller: controller, selectedTargets)
        guard let cachedSnapshotsByID = isolatedTextPregrabs(controller: controller, for: selectedTargets) else {
            failAllInOneTextSnapshot(controller: controller, at: area)
            return
        }

        let missing = ordered.filter { cachedSnapshotsByID[$0.id] == nil }
        guard !missing.isEmpty else {
            guard let frame = compositeWindowTextFrame(
                controller: controller, from: ordered.compactMap { cachedSnapshotsByID[$0.id] }
            ) else {
                failAllInOneTextSnapshot(controller: controller, at: area)
                return
            }
            controller.end(.allInOneWindows(.text, selectedTargets, area, display: display, frozen: frame))
            return
        }
        guard let store = snapshotStore else {
            failAllInOneTextSnapshot(controller: controller, at: area)
            return
        }

        let session = controller.session
        let controller = controller
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = Task { [weak self, weak controller] in
            do {
                let snapshots = try await Self.loadSetupSnapshots(
                    missing, store: store, cursorStore: nil, cursorTarget: nil
                )
                try Task.checkCancellation()
                guard let self, let controller, controller.isActive,
                      controller.session == session, store === self.snapshotStore else { return }
                var resolvedSnapshotsByID = cachedSnapshotsByID
                for snapshot in snapshots { resolvedSnapshotsByID[snapshot.target.id] = snapshot }
                let orderedSnapshots = ordered.compactMap { resolvedSnapshotsByID[$0.id] }
                guard orderedSnapshots.count == ordered.count,
                      let frame = self.compositeWindowTextFrame(controller: controller, from: orderedSnapshots) else {
                    self.failAllInOneTextSnapshot(controller: controller, at: area)
                    return
                }
                controller.end(.allInOneWindows(.text, selectedTargets, area, display: display, frozen: frame))
            } catch {
                guard let self, let controller, controller.isActive,
                      controller.session == session, !Task.isCancelled else { return }
                self.failAllInOneTextSnapshot(controller: controller, at: area)
            }
        }
    }

    private func isolatedTextPregrabs(
        controller: OverlayController, for targets: [WindowTarget]
    ) -> [CGWindowID: WindowSnapshot]? {
        var snapshotsByID: [CGWindowID: WindowSnapshot] = [:]
        for target in targets {
            guard let snapshot = isolatedTextPregrab(controller: controller, for: target) else {
                guard !requiresIsolatedTextPregrab(target) else { return nil }
                continue
            }
            snapshotsByID[target.id] = snapshot
        }
        return snapshotsByID
    }

    private func isolatedTextPregrab(
        controller: OverlayController, for target: WindowTarget
    ) -> WindowSnapshot? {
        let setupSnapshot = setupSnapshots?.first {
            $0.target.id == target.id && $0.target.pid == target.pid
                && ($0.target.frame == target.frame || $0.frame.frame == target.frame)
                && !$0.isFrozenDisplayCrop
        }
        guard let snapshot = setupSnapshot ?? controller.pregrabbedWindow(for: target),
              !snapshot.isFrozenDisplayCrop else { return nil }
        return snapshot
    }

    private func requiresIsolatedTextPregrab(_ target: WindowTarget) -> Bool {
        target.isPopupMenu || target.isFocusSensitive
    }

    private func failAllInOneTextSnapshot(controller: OverlayController, at area: CGRect) {
        if let onWindowSnapshotError = controller.onWindowSnapshotError { onWindowSnapshotError(area) }
        else { controller.end(.cancelled) }
    }

    func endWithSetupSnapshots(
        controller: OverlayController, _ snapshots: [WindowSnapshot], choice: AllInOneChoice,
        context: SetupCaptureContext
    ) {
        switch choice {
        case .screenshot(let action):
            endWithScreenshotSnapshots(
                controller: controller, snapshots, action: action, context: context
            )
        case .text:
            endWithTextSnapshots(controller: controller, snapshots, context: context)
        case .scroll, .record:
            break
        }
    }

    private func endWithScreenshotSnapshots(
        controller: OverlayController, _ snapshots: [WindowSnapshot], action: CaptureAction?,
        context: SetupCaptureContext
    ) {
        guard let attribution = controller.allInOneCaptureWindows.first else { return }
        controller.end(.allInOneWindowSnapshots(
            snapshots, action: action, area: context.area, display: context.display,
            attribution: attribution, modifiers: []
        ))
    }

    private func endWithTextSnapshots(
        controller: OverlayController, _ snapshots: [WindowSnapshot], context: SetupCaptureContext
    ) {
        let hasUnsafeFallback = snapshots.contains {
            $0.isFrozenDisplayCrop && ($0.target.isPopupMenu || $0.target.isFocusSensitive)
        }
        guard !hasUnsafeFallback,
              let frame = compositeWindowTextFrame(controller: controller, from: snapshots) else {
            if let setup = controller.allInOneSetup {
                showSetupSnapshotFailure(controller: controller, CaptureError.emptyResult, in: setup)
            }
            controller.onWindowSnapshotError?(context.area)
            return
        }
        controller.end(.allInOneWindows(
            .text, controller.allInOneCaptureWindows, context.area, display: context.display, frozen: frame
        ))
    }

    private func capturePointedWindowSnapshot(
        controller: OverlayController, _ target: WindowTarget, modifiers: NSEvent.ModifierFlags
    ) {
        guard let store = snapshotStore else { return }
        cancelHoverSnapshot()
        clearSelectionSnapshots(controller: controller, retaining: controller.holdsStill ? [target] : [])
        if !controller.holdsStill { store.discardUnpinned() }
        let point = controller.pointer ?? NSEvent.mouseLocation
        let cursorStore = !target.isFocusSensitive && target.frame.contains(point) ? cursorSnapshotStore : nil
        let controller = controller
        selectionSnapshotTask = Task { [weak self, weak controller] in
            do {
                let withCursor = try? await cursorStore?.snapshot(for: target, priority: .selection)
                let snapshot: WindowSnapshot
                if let withCursor {
                    snapshot = withCursor
                } else {
                    snapshot = try await store.snapshot(for: target, priority: .selection)
                }
                try Task.checkCancellation()
                guard let self, let controller, store === self.snapshotStore else { return }
                controller.end(.allInOneWindowSnapshots(
                    [snapshot], action: nil, area: nil, display: nil, attribution: target, modifiers: modifiers
                ))
            } catch {
                guard let self, let controller, store === self.snapshotStore, !Task.isCancelled else { return }
                self.selectionSnapshotTask = nil
                controller.onWindowSnapshotError?(target.frame)
            }
        }
    }
}
