import AppKit
import CoreImage
import OMSCore
import OMSDesign

// MARK: - All-In-One window pixels

extension OverlayController {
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

    func startWindowPrefetch(_ windows: [WindowTarget], on display: DisplayInfo, near pointer: CGPoint) {
        guard !allInOneAreaOnly, allInOneMode == nil, !hasActiveDrag, allInOneSetup == nil, windowPicker == nil,
              let store = snapshotStore else { return }
        let targets = Self.startupWindowTargets(windows, on: display, near: pointer, shadow: options.allInOne?.windowSnapshots?.shadow ?? false)
        guard !targets.isEmpty else { return }
        cancelStartupSnapshots()
        startupSnapshotTask = Task {
            let probe = LatencyProbe("overlay.window-startup-prefetch")
            defer { probe.end() }
            for target in targets { await prefetchStartupSnapshot(target, from: store) }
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

    func prepareAllInOneSetupSnapshots(_ setup: AllInOneSetupView, targets: [WindowTarget]) {
        cancelHoverSnapshot()
        clearSelectionSnapshots(retaining: holdsStill ? targets : [])
        if !holdsStill { snapshotStore?.discardUnpinned() }
        if !targets.isEmpty { prepareSetupSnapshots(setup, targets: targets) }
    }

    func clearAllInOneSetupSnapshots() {
        clearSelectionSnapshots()
    }

    func updateHoverSnapshot(for target: WindowTarget?) {
        renderWindowPreviews(hovering: target)
        guard hoverSnapshotTarget != target else { return }
        cancelHoverSnapshot()
        guard let target, let snapshotStore else { return }
        hoverSnapshotTarget = target
        guard snapshotStore.cached(target) == nil else { return }
        hoverSnapshotTask = Task {
            let probe = LatencyProbe("overlay.window-hover-ready")
            do {
                try await Task.sleep(for: .milliseconds(120))
                _ = try await snapshotStore.snapshot(for: target, priority: .prefetch)
                try Task.checkCancellation()
                guard hoverSnapshotTarget == target, windowPicker == nil, allInOneSetup == nil else { return }
                renderWindowPreviews(hovering: target)
                probe.end()
            } catch {
                // An explicit selection retries unavailable hover frames at selection priority.
            }
        }
    }

    private func renderWindowPreviews(hovering target: WindowTarget?) {
        guard allInOneSetup == nil else { return }
        var selected = allInOneSelectedWindows
        if let target, !selected.contains(target) { selected.append(target) }
        let targets = selected.count > 1 ? orderedForComposition(selected) : selected
        let catalog = hoverWindows.isEmpty ? windows : hoverWindows
        let snapshots = targets.compactMap { snapshotStore?.cached($0) ?? pregrabbedWindow(for: $0) }
        let renderedIDs = Set(snapshots.map(\.target.id))
        let occlusion = Dictionary(uniqueKeysWithValues: snapshots.compactMap { snapshot -> (CGWindowID, [CGRect])? in
            guard let index = catalog.firstIndex(where: { $0.id == snapshot.target.id }) else { return nil }
            let picture = snapshot.selectionPictureFrame(in: currentLayout)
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
            prepareOccludedPreview(for: snapshot)
        }
        let blurred = previewBlurImages.compactMapValues(\.image)
        for entry in entries.values {
            entry.view.showWindowPreviews(snapshots, occlusion: occlusion, blurred: blurred)
        }
    }

    private func prepareOccludedPreview(for snapshot: WindowSnapshot) {
        let id = snapshot.target.id
        let image = snapshot.frame.image
        let key = ObjectIdentifier(image)
        guard previewBlurImages[id]?.source != key, previewBlurJobs[id] == nil else { return }
        previewBlurImages[id] = nil
        previewBlurJobs[id] = Task { [weak self] in
            let blurred = await Task.detached(priority: .userInitiated) {
                Self.blurOccludedPreview(image, pixelsPerPoint: snapshot.pixelsPerPoint)
            }.value
            guard let self, !Task.isCancelled else { return }
            previewBlurJobs[id] = nil
            previewBlurImages[id] = (key, blurred)
            renderWindowPreviews(hovering: hoverSnapshotTarget)
        }
    }

    nonisolated static func blurOccludedPreview(_ image: CGImage, pixelsPerPoint: CGFloat) -> CGImage? {
        let scale = min(1, 640 / CGFloat(max(image.width, image.height)))
        let reduced = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = reduced.clampedToExtent()
            .applyingGaussianBlur(sigma: max(1, 9 * pixelsPerPoint * scale))
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(blurred, from: reduced.extent.integral)
    }

    func clearSelectionSnapshots(retaining targets: [WindowTarget] = []) {
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = nil
        setupSnapshots = nil
        deferredCapture = nil
        cursorSnapshotStore?.discardUnpinned()
        for job in previewBlurJobs.values { job.cancel() }
        previewBlurJobs.removeAll()
        previewBlurImages.removeAll()
        snapshotStore?.retainPins(for: targets)
        for entry in entries.values { entry.view.showWindowPreviews([]) }
    }

    func acquireShiftSelectionSnapshots(_ targets: [WindowTarget]) {
        clearSelectionSnapshots(retaining: targets)
        guard let store = snapshotStore, !targets.isEmpty else { return }
        selectionSnapshotTask = Task { [weak self] in
            do {
                for target in targets {
                    let snapshot = try await store.snapshot(for: target, priority: .selection)
                    try Task.checkCancellation()
                    try store.pin(snapshot)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.onWindowSnapshotError?(targets[0].frame)
            }
            guard !Task.isCancelled else { return }
            self?.selectionSnapshotTask = nil
            self?.renderWindowPreviews(hovering: self?.hoverSnapshotTarget)
        }
    }

    /// Drawing order for the selected windows. The selection itself keeps the user's order for attribution.
    public func orderedForComposition(_ targets: [WindowTarget]) -> [WindowTarget] {
        let catalog = hoverWindows.isEmpty ? windows : hoverWindows
        let order = (catalog.isEmpty ? windowSelectionTargets(in: currentLayout) : catalog).map(\.id)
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

    func prepareSetupSnapshots(_ setup: AllInOneSetupView, targets: [WindowTarget], retrying: Bool = false) {
        guard let store = snapshotStore, !targets.isEmpty else { return }
        let ordered = orderedForComposition(targets)
        let cursorTarget = Self.cursorSnapshotTarget(in: ordered, at: pointer ?? NSEvent.mouseLocation)
        let cursorStore = cursorSnapshotStore
        let refreshCatalog = retrying ? refreshSnapshotCatalog : nil
        setup.setWindowSnapshotStatus(String(localized: "Loading preview…", bundle: .module))
        selectionSnapshotTask = Task { [weak self, weak setup] in
            do {
                try await Self.refreshSnapshotCatalogBestEffort(refreshCatalog)
                let snapshots = try await Self.loadSetupSnapshots(ordered, store: store, cursorStore: cursorStore, cursorTarget: cursorTarget)
                guard let self, let setup, self.setup === setup, store === snapshotStore else { return }
                try await showReadySetupSnapshots(snapshots, in: setup)
            } catch {
                guard let self, let setup, self.setup === setup, store === snapshotStore, !Task.isCancelled else { return }
                showSetupSnapshotFailure(error, in: setup)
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

    private func showReadySetupSnapshots(_ snapshots: [WindowSnapshot], in setup: AllInOneSetupView) async throws {
        let layout = currentLayout
        guard WindowSnapshot.fitsCompositeCanvas(snapshots, in: layout) else {
            throw WindowSnapshotStore.StoreError.budgetExceeded
        }
        let frames = snapshots.map { $0.selectionFrame(in: layout) }
        let outputPixelSize = WindowSnapshot.capturePixelSize(snapshots, in: layout)
        let selectionOrder = Dictionary(
            uniqueKeysWithValues: allInOneCaptureWindows.enumerated().map { ($1.id, $0) }
        )
        allInOneCaptureWindows = snapshots.map { snapshot in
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
        if !setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) {
            func overlap(_ display: DisplayInfo) -> CGFloat {
                frames.reduce(0) { total, frame in
                    let intersection = frame.intersection(display.frame)
                    return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
                }
            }
            guard let display = currentLayout.displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0,
                  display.id != setup.display.id else {
                throw CaptureError.emptyResult
            }
            let session = self.session
            if entries[display.id]?.view.frame()?.frame != display.frame {
                await loadFrames(
                    for: [display], session: session, probe: LatencyProbe("overlay.setup-rehost"),
                    cancelsOnFirstFailure: false, preFocusDisplays: [display.id]
                ) {}
            }
            try Task.checkCancellation()
            guard isActive, session == self.session, self.setup === setup,
                  let entry = entries[display.id], entry.view.frame()?.frame == display.frame else {
                throw CaptureError.emptyResult
            }
            setup.removeFromSuperview()
            keepOnly(entry, windowFrames: frames)
            if presentsPanels {
                entry.panel.orderFrontRegardless()
                entry.panel.makeKey()
            }
            setup.move(to: display)
            configureReturnToSelection(for: setup, on: display)
            configureSelectionAction(for: setup, on: display, sizing: false)
            host(setup, in: entry, begins: false)
            guard setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) else {
                throw CaptureError.emptyResult
            }
        }
        selectionSnapshotTask = nil
        setupSnapshots = snapshots
        updateSecondaryWindowOutlines(frames, excluding: setup.display.id)
        for entry in entries.values { entry.view.showWindowPreviews(snapshots) }
        setup.setWindowSnapshotStatus(nil)
        if let choice = deferredCapture {
            endWithSetupSnapshots(snapshots, choice: choice, area: setup.area, display: setup.display)
        }
    }

    private func showSetupSnapshotFailure(_ error: any Error, in setup: AllInOneSetupView) {
        clearSelectionSnapshots()
        snapshotStore?.discardUnpinned()
        let message = (error as? WindowSnapshotStore.StoreError) == .budgetExceeded
            ? String(localized: "Window capture exceeds the memory budget. Choose fewer or smaller windows.", bundle: .module)
            : String(localized: "Window capture unavailable. Confirm to try again.", bundle: .module)
        setup.setWindowSnapshotStatus(message)
        VoiceOver.announce(message, from: setup)
    }

    func compositeWindowTextFrame(from snapshots: [WindowSnapshot]) -> CapturedFrame? {
        let layout = currentLayout
        let contentBounds = snapshots.reduce(CGRect.null) { $0.union($1.selectionFrame(in: layout)) }
        let pictureBounds = WindowSnapshot.outputPictureFrame(snapshots, in: layout)
        guard let composite = WindowSnapshot.composite(snapshots, in: layout) else { return nil }
        if contentBounds == pictureBounds { return composite }
        return composite.cropped(
            to: contentBounds, mappedFrom: pictureBounds, pixelsPerPoint: WindowSnapshot.outputScale(snapshots)
        )
    }

    func captureAllInOneTextWithFocusSensitiveTargets(
        _ selectedTargets: [WindowTarget], area: CGRect, display: DisplayInfo
    ) {
        let ordered = orderedForComposition(selectedTargets)
        guard let cachedSnapshotsByID = isolatedTextPregrabs(for: selectedTargets) else {
            failAllInOneTextSnapshot(at: area)
            return
        }

        let missing = ordered.filter { cachedSnapshotsByID[$0.id] == nil }
        guard !missing.isEmpty else {
            guard let frame = compositeWindowTextFrame(from: ordered.compactMap { cachedSnapshotsByID[$0.id] }) else {
                failAllInOneTextSnapshot(at: area)
                return
            }
            end(.allInOneWindows(.text, selectedTargets, area, display: display, frozen: frame))
            return
        }
        guard let store = snapshotStore else {
            failAllInOneTextSnapshot(at: area)
            return
        }

        let session = self.session
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = Task { [weak self] in
            do {
                let snapshots = try await Self.loadSetupSnapshots(
                    missing, store: store, cursorStore: nil, cursorTarget: nil
                )
                try Task.checkCancellation()
                guard let self, self.isActive, self.session == session, store === self.snapshotStore else { return }
                var resolvedSnapshotsByID = cachedSnapshotsByID
                for snapshot in snapshots { resolvedSnapshotsByID[snapshot.target.id] = snapshot }
                let orderedSnapshots = ordered.compactMap { resolvedSnapshotsByID[$0.id] }
                guard orderedSnapshots.count == ordered.count,
                      let frame = self.compositeWindowTextFrame(from: orderedSnapshots) else {
                    self.failAllInOneTextSnapshot(at: area)
                    return
                }
                self.end(.allInOneWindows(.text, selectedTargets, area, display: display, frozen: frame))
            } catch {
                guard let self, self.isActive, self.session == session, !Task.isCancelled else { return }
                self.failAllInOneTextSnapshot(at: area)
            }
        }
    }

    private func isolatedTextPregrabs(for targets: [WindowTarget]) -> [CGWindowID: WindowSnapshot]? {
        var snapshotsByID: [CGWindowID: WindowSnapshot] = [:]
        for target in targets {
            let setupSnapshot = setupSnapshots?.first {
                $0.target.id == target.id && $0.target.pid == target.pid
                    && ($0.target.frame == target.frame || $0.frame.frame == target.frame)
                    && !$0.isFrozenDisplayCrop
            }
            guard let snapshot = setupSnapshot ?? pregrabbedWindow(for: target),
                  !snapshot.isFrozenDisplayCrop else {
                if target.isPopupMenu || target.isFocusSensitive { return nil }
                continue
            }
            snapshotsByID[target.id] = snapshot
        }
        return snapshotsByID
    }

    private func failAllInOneTextSnapshot(at area: CGRect) {
        if let onWindowSnapshotError { onWindowSnapshotError(area) }
        else { end(.cancelled) }
    }

    func endWithSetupSnapshots(
        _ snapshots: [WindowSnapshot], choice: AllInOneChoice, area: CGRect, display: DisplayInfo
    ) {
        switch choice {
        case .screenshot(let action):
            guard let attribution = allInOneCaptureWindows.first else { return }
            end(.allInOneWindowSnapshots(
                snapshots, action: action, area: area, display: display, attribution: attribution, modifiers: []
            ))
        case .text:
            let hasUnsafeFallback = snapshots.contains {
                $0.isFrozenDisplayCrop && ($0.target.isPopupMenu || $0.target.isFocusSensitive)
            }
            guard !hasUnsafeFallback, let frame = compositeWindowTextFrame(from: snapshots) else {
                if let setup = allInOneSetup {
                    showSetupSnapshotFailure(CaptureError.emptyResult, in: setup)
                }
                onWindowSnapshotError?(area)
                return
            }
            end(.allInOneWindows(.text, allInOneCaptureWindows, area, display: display, frozen: frame))
        case .scroll, .record:
            break
        }
    }

    private func capturePointedWindowSnapshot(_ target: WindowTarget, modifiers: NSEvent.ModifierFlags) {
        guard let store = snapshotStore else { return }
        cancelHoverSnapshot()
        clearSelectionSnapshots(retaining: holdsStill ? [target] : [])
        if !holdsStill { store.discardUnpinned() }
        let point = pointer ?? NSEvent.mouseLocation
        let cursorStore = !target.isFocusSensitive && target.frame.contains(point) ? cursorSnapshotStore : nil
        selectionSnapshotTask = Task { [weak self] in
            do {
                let withCursor = try? await cursorStore?.snapshot(for: target, priority: .selection)
                let snapshot: WindowSnapshot
                if let withCursor {
                    snapshot = withCursor
                } else {
                    snapshot = try await store.snapshot(for: target, priority: .selection)
                }
                try Task.checkCancellation()
                guard let self, store === snapshotStore else { return }
                end(.allInOneWindowSnapshots(
                    [snapshot], action: nil, area: nil, display: nil, attribution: target, modifiers: modifiers
                ))
            } catch {
                guard let self, store === snapshotStore, !Task.isCancelled else { return }
                selectionSnapshotTask = nil
                onWindowSnapshotError?(target.frame)
            }
        }
    }
}
