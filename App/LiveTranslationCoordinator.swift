import AppKit
import CoreGraphics
import Foundation
import OMSCapture
import OMSCore
import OMSDesign
import OMSOCR
import OMSUI
import OSLog

/// Continuously watches the screen (whole display, chosen area, or chosen window), detects visual changes,
/// runs OCR (including vertical Japanese/Chinese manga speech bubbles) and translates only changed or uncached
/// text, rendering a transparent click-through overlay in Replace or Beside mode.
final class LiveTranslationCoordinator {
    enum Scope: Equatable {
        case display(DisplayInfo)
        case area(CGRect, DisplayInfo)
        case window(WindowTarget)

        var toolbarChoice: LiveTranslationToolbar.ScopeChoice {
            switch self {
            case .display: .wholeScreen
            case .area: .area
            case .window: .window
            }
        }

        var coversDisplay: Bool {
            if case .display = self { return true }
            return false
        }

        var isSubtitleStrip: Bool {
            if case .area(let rect, _) = self { return rect.height <= 160 && rect.width >= 4 * rect.height }
            return false
        }

        var fallbackFrame: CGRect {
            switch self {
            case .display(let display): display.frame
            case .area(let rect, _): rect
            case .window(let target): target.frame
            }
        }
    }

    private struct RenderedSnapshot {
        let id = UUID()
        let image: CGImage
        let scale: CGFloat
        var frame: CGRect
        let coversDisplay: Bool
        let reading: LiveTranslationReading
        let translations: [Int: String]
        let language: Locale.Language
    }

    private let settings: SettingsStore
    private let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let overlay: OverlayController
    private let translator: Translator
    private let pasteboard: NSPasteboard
    private let liveOverlay = LiveTranslationOverlay()
    private lazy var toolbar = LiveTranslationToolbar(actions: .init(
        onChangePlacement: { [weak self] placement in self?.settings.liveTranslationPlacement = placement },
        onSelectScope: { [weak self] choice in self?.selectScope(choice) },
        onChangeTargetLanguage: { [weak self] id in self?.settings.translationTarget = id },
        onToggleAppearsInRecordings: { [weak self] in self?.settings.liveTranslationAppearsInRecordings.toggle() },
        onTogglePause: { [weak self] in self?.togglePause() },
        onRefreshNow: { [weak self] in self?.refreshNow() },
        onCopy: { [weak self] in self?.copyTranslation() },
        onClose: { [weak self] in self?.stop() }
    ))
    private let notice = CopiedHUD()

    var cloudTranslation: (() -> (model: CloudModel, translate: Translator.Cloud)?)?
    var onStateChange: (() -> Void)?
    var onRecordingVisibilityChanged: (() -> Void)?

    private(set) var isActive = false
    private(set) var isPaused = false
    private var scope: Scope?
    private var status: LiveTranslationToolbar.Status = .watching
    private var availableLanguages: [(id: String, name: String)] = []
    private var settingsTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var watchSession: WatchSession?
    private var removeScrollMonitors: (() -> Void)?
    private var warmup: Task<Bool, Never>?
    private var watchLease: ActiveResources.Lease?
    private var pickingScope = false
    private var lastSnapshot: RenderedSnapshot?
    private var lastOverlayWindowID: CGWindowID?
    private var cache = LiveTranslationCache(capacity: 500)
    private var generation = 0

    private static let previewDimension = 640

    init(
        settings: SettingsStore,
        displays: DisplayTopology,
        capturer: ScreenCapturer,
        overlay: OverlayController,
        translator: Translator,
        pasteboard: NSPasteboard = .general
    ) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.overlay = overlay
        self.translator = translator
        self.pasteboard = pasteboard
    }

    isolated deinit {
        stop()
    }

    /// Overlay `CGWindowID` to include in OhMyShot screen recordings when active and opted in.
    var overlayWindowIDForRecording: CGWindowID? {
        guard isActive, !isPaused, settings.liveTranslationAppearsInRecordings else { return nil }
        return liveOverlay.windowID
    }

    func toggle() {
        if isActive {
            stop()
        } else {
            pickScopeFromOverlay(mode: .area)
        }
    }

    /// Starts Live Translate watching the display currently under the pointer.
    func startWholeScreen() {
        guard let display = displays.layout.pointerDisplay else { return }
        start(scope: .display(display))
    }

    func start(scope: Scope) {
        generation &+= 1
        self.scope = scope
        isActive = true
        isPaused = false
        status = .translating
        lastSnapshot = nil
        liveOverlay.clear()
        settingsTask?.cancel()
        settingsTask = Self.observeSettings(settings, watching: { [weak self] in self?.watchSession != nil }) {
            [weak self] refresh, visibilityChanged in
            guard let self, isActive else { return }
            updateToolbar()
            if visibilityChanged { notifyRecordingVisibilityIfChanged() }
            switch refresh {
            case .toolbar: break
            case .read: refreshNow()
            case .render:
                guard let snapshot = lastSnapshot else { return }
                let currentGeneration = generation
                Task { [weak self] in
                    await self?.renderSnapshot(snapshot, generation: currentGeneration)
                }
            }
        }
        showToolbar()
        loadAvailableLanguagesIfNeeded()
        startWatchingLoop()
        notifyRecordingVisibilityIfChanged()
        onStateChange?()
        VoiceOver.announce(String(localized: "Live Translate started."))
    }

    func stop() {
        guard isActive || liveOverlay.isShowing || toolbar.isShowing else { return }
        generation &+= 1
        if pickingScope {
            pickingScope = false
            overlay.cancel()
        }
        warmup?.cancel()
        warmup = nil
        settingsTask?.cancel()
        settingsTask = nil
        isActive = false
        isPaused = false
        scope = nil
        stopWatchingLoop()
        lastSnapshot = nil
        liveOverlay.hide()
        toolbar.hide()
        cache.clear()
        notifyRecordingVisibilityIfChanged()
        onStateChange?()
        VoiceOver.announce(String(localized: "Live Translate stopped."))
    }

    // MARK: Toolbar Actions

    private func copyTranslation() {
        guard let snapshot = lastSnapshot else { return }
        let text = snapshot.reading.units.indices.compactMap { snapshot.translations[$0] }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        if !pasteboard.writeRecognizedText(text) {
            notice.show(String(localized: "Couldn’t copy. Try again."), near: NSEvent.mouseLocation)
        }
    }

    enum Refresh { case toolbar, render, read }

    // Settings and the toolbar share one observer, including when a stationary frame needs no further OCR.
    static func observeSettings(
        _ settings: SettingsStore, watching: @escaping () -> Bool, changed: @escaping (Refresh, _ visibilityChanged: Bool) -> Void
    ) -> Task<Void, Never> {
        let read = { @MainActor [settings] in
            (target: settings.translationTarget, placement: settings.liveTranslationPlacement,
             recordings: settings.liveTranslationAppearsInRecordings)
        }
        let initial = read()
        return Task {
            var previous = initial
            for await current in observeValues(read) {
                guard !Task.isCancelled else { return }
                guard current != previous else { continue }
                let refresh: Refresh
                if !watching() {
                    refresh = .toolbar
                } else if current.target != previous.target {
                    refresh = .read
                } else {
                    refresh = current.placement == previous.placement ? .toolbar : .render
                }
                changed(refresh, current.recordings != previous.recordings)
                previous = current
            }
        }
    }

    private func togglePause() {
        guard isActive else { return }
        isPaused.toggle()
        if isPaused {
            stopWatchingLoop()
            status = .paused
            clearTranslation()
        } else {
            status = .translating
            startWatchingLoop()
        }
        notifyRecordingVisibilityIfChanged()
        updateToolbar()
    }

    private func refreshNow() {
        guard isActive else { return }
        if isPaused {
            togglePause()
            return
        }
        clearTranslation()
        setStatus(.translating)
        startWatchingLoop()
    }

    private func selectScope(_ choice: LiveTranslationToolbar.ScopeChoice) {
        switch choice {
        case .wholeScreen:
            startWholeScreen()
        case .area, .window:
            pickScopeFromOverlay(mode: choice == .window ? .window : .area)
        }
    }

    private func pickScopeFromOverlay(mode: OverlayController.Mode) {
        guard !overlay.isActive else { return }
        generation &+= 1
        pickingScope = true
        if !isActive {
            isActive = true
            onStateChange?()
        }
        stopWatchingLoop()
        clearTranslation()
        toolbar.hide()
        overlay.freezesScreen = false
        let pipeline = LiveTranslationReading.pipeline(for: settings.ocrLanguages)
        warmup = Task { await pipeline.prewarm() }
        overlay.begin(mode: mode, purpose: .text, options: .init(selectsLiveTranslation: true)) { [weak self] outcome in
            guard let self, self.pickingScope else { return }
            self.pickingScope = false
            self.warmup?.cancel()
            self.warmup = nil
            switch outcome {
            case .region(let rect, let display, _, _):
                let area = rect.intersection(display.frame)
                self.start(scope: area == display.frame ? .display(display) : .area(area, display))
            case .window(let target, _):
                self.start(scope: .window(target))
            case .windows(let targets, _):
                if let first = targets.first {
                    self.start(scope: .window(first))
                } else {
                    self.resumeOrStopAfterScopeCancel()
                }
            default:
                self.resumeOrStopAfterScopeCancel()
            }
        }
    }

    private func resumeOrStopAfterScopeCancel() {
        guard isActive, scope != nil else { return stop() }
        showToolbar()
        if !isPaused {
            startWatchingLoop()
        }
    }

    // MARK: Watching Loop

    private final class WatchSession {
        var watch = LiveTranslationWatch()
        var scroll = LiveTranslationScroll()
        var work: Task<Void, Never>?
        var outstandingReads = 0
        var previous: LiveTranslationReading?
        var display: CGDirectDisplayID?
        var frame: CGRect?
        var failures = 0
        var retryAt: ContinuousClock.Instant?
    }

    private func stopWatchingLoop() {
        removeScrollMonitors?()
        removeScrollMonitors = nil
        watchTask?.cancel()
        watchTask = nil
        watchSession?.work?.cancel()
        watchSession?.work = nil
        watchSession = nil
        watchLease = nil
    }

    private func startWatchingLoop() {
        guard let scope else { return }
        stopWatchingLoop()
        generation &+= 1
        watchLease = ActiveResources.shared.acquire(.timer)
        let session = WatchSession()
        watchSession = session
        let receive: (NSEvent) -> Void = { [weak self, weak session] event in
            guard let self, let session, self.watchSession === session,
                  event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
            let point = event.cgEvent.map { self.displays.layout.flipped($0.location) }
                ?? event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            guard (session.frame ?? scope.fallbackFrame).contains(point) else {
                if case .area(_, let display) = scope, display.frame.contains(point),
                   session.scroll.nearbyWheel(), !session.scroll.isScrolling {
                    self.poll(scope, session: session, generation: self.generation)
                }
                return
            }
            let wasScrolling = session.scroll.isScrolling
            session.scroll.wheel()
            if !wasScrolling {
                self.discardMovingFrame(session)
                self.poll(scope, session: session, generation: self.generation)
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in receive(event); return event }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: receive)
        let lease = ActiveResources.shared.acquire(.eventMonitor)
        removeScrollMonitors = {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
            _ = lease
        }
        poll(scope, session: session, generation: generation)
    }

    private func poll(_ scope: Scope, session: WatchSession, generation: Int) {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            while !Task.isCancelled, let next = await self?.scan(scope, generation: generation, session: session) {
                try? await Task.sleep(until: next, tolerance: .milliseconds(25), clock: .continuous)
            }
        }
    }

    private func isWatching(_ generation: Int) -> Bool {
        !Task.isCancelled && self.generation == generation && isActive && !isPaused && !pickingScope
    }

    private func clearTranslation() {
        let hadTranslation = lastSnapshot != nil
        lastSnapshot = nil
        liveOverlay.clear()
        if hadTranslation { updateToolbar() }
    }

    private func discardMovingFrame(_ session: WatchSession) {
        session.work?.cancel()
        session.work = nil
        session.watch = LiveTranslationWatch()
        session.previous = nil
        session.retryAt = nil
        session.failures = 0
        clearTranslation()
        setStatus(.watching)
    }

    private func scan(_ scope: Scope, generation: Int, session: WatchSession) async -> ContinuousClock.Instant? {
        guard isWatching(generation) else { return nil }
        let start = ContinuousClock.now
        if let deadline = session.scroll.inputDeadline, start < deadline { return deadline }
        if let retry = session.retryAt, start < retry { return retry }
        do {
            let preview = try await captureScope(scope, maximumDimension: Self.previewDimension)
            guard isWatching(generation) else { return nil }
            if let retry = session.retryAt, ContinuousClock.now < retry { return retry }
            if let display = session.display, display != preview.displayID || session.frame?.size != preview.frame.size {
                discardMovingFrame(session)
                session.scroll = LiveTranslationScroll()
            }
            session.display = preview.displayID
            session.frame = preview.frame
            if let frame = lastSnapshot?.frame, frame != preview.frame {
                if frame.size == preview.frame.size {
                    lastSnapshot?.frame = preview.frame
                    liveOverlay.move(to: preview.frame)
                } else {
                    clearTranslation()
                }
            }
            let fingerprint = LiveFrameDiff.fingerprint(of: preview.image)
            let wasScrolling = session.scroll.isScrolling
            session.scroll.observe(fingerprint, detectsPageMotion: !scope.isSubtitleStrip)
            if session.scroll.isScrolling {
                if !wasScrolling { discardMovingFrame(session) }
                return .now + LiveTranslationScroll.sampleInterval
            }
            if session.work != nil || session.outstandingReads >= 2 { return start + .milliseconds(125) }
            if session.watch.observe(fingerprint, size: preview.frame.size) == .read {
                if lastSnapshot == nil { setStatus(.translating) }
                session.outstandingReads += 1
                session.work = Task { [weak self] in
                    await self?.read(scope, preview: preview, fingerprint: fingerprint, session: session, generation: generation)
                }
                return start + .milliseconds(125)
            }
            let delay = session.scroll.probingNearbyWheel() ? min(session.watch.delay, LiveTranslationScroll.sampleInterval) : session.watch.delay
            return start + delay
        } catch {
            guard isWatching(generation) else { return nil }
            failed(error, session: session)
            return session.retryAt
        }
    }

    private func read(
        _ scope: Scope, preview: CapturedFrame, fingerprint: [UInt8]?, session: WatchSession, generation: Int
    ) async {
        defer {
            session.outstandingReads -= 1
            if !Task.isCancelled { session.work = nil }
        }
        guard isWatching(generation) else { return }
        do {
            let captured: CapturedFrame
            if case .window = scope {
                captured = try await captureScope(scope)
            } else if max(preview.image.width, preview.image.height) < Self.previewDimension {
                captured = preview
            } else {
                captured = try await captureScope(scope)
            }
            try Task.checkCancellation()
            let reading = try await LiveTranslationReading.read(captured.image, languages: settings.ocrLanguages, previous: session.previous)
            guard isWatching(generation) else { return }
            session.previous = reading
            let presented = try await present(reading, on: captured, scope: scope, preview: (preview.frame, fingerprint), generation: generation)
            guard isWatching(generation) else { return }
            if presented {
                session.watch.didRead(fingerprint, size: captured.frame.size)
            } else {
                session.watch = LiveTranslationWatch()
            }
            session.failures = 0
            session.retryAt = nil
        } catch {
            guard isWatching(generation) else { return }
            failed(error, session: session)
        }
    }

    private func failed(_ error: any Error, session: WatchSession) {
        if case CaptureError.windowNotFound = error {
            notice.show(String(localized: "Watched window closed. Live Translate stopped."), near: NSEvent.mouseLocation)
            stop()
            return
        }
        session.work?.cancel()
        session.work = nil
        clearTranslation()
        setStatus(.failed)
        session.watch = LiveTranslationWatch()
        session.failures = min(session.failures + 1, 4)
        session.retryAt = .now + .seconds(1 << (session.failures - 1))
    }

    private func present(
        _ reading: LiveTranslationReading, on frame: CapturedFrame, scope: Scope,
        preview: (frame: CGRect, fingerprint: [UInt8]?), generation: Int
    ) async throws -> Bool {
        let units = reading.units
        guard units.contains(where: { $0.skip == nil }) else {
            clearTranslation()
            setStatus(.noText)
            return true
        }
        let targetIdentifier = settings.translationTarget
        let target = targetIdentifier.isEmpty ? await translator.automaticTarget(for: units) : Locale.Language(identifier: targetIdentifier)
        guard isWatching(generation) else { return false }
        let cloud = cloudTranslation?()
        let targetKey = Translator.identifier(of: target)
        var batch = cache.batch(for: units, target: targetKey, model: cloud?.model.id.uuidString ?? "local")
        var resultStatus: LiveTranslationToolbar.Status = .watching
        let hits = batch.translations.count
        func show(_ translations: [Int: String]) async {
            let snapshot = RenderedSnapshot(
                image: frame.image, scale: frame.pixelsPerPoint, frame: frame.frame, coversDisplay: scope.coversDisplay,
                reading: reading, translations: translations, language: target
            )
            let first = lastSnapshot == nil
            lastSnapshot = snapshot
            await renderSnapshot(snapshot, generation: generation)
            if first, isWatching(generation) { updateToolbar() }
        }
        if !batch.requests.isEmpty {
            if hits > 0 {
                await show(batch.translations)
            } else {
                clearTranslation()
            }
            guard isWatching(generation) else { return false }
            setStatus(.translating)
            let requested = ContinuousClock.now
            let (outcome, model) = try await translateUnits(batch.requests, to: target, cloud: cloud)
            guard isWatching(generation) else { return false }
            batch.apply(outcome.translations, cache: &cache, target: targetKey, model: model)
            if ContinuousClock.now - requested >= .milliseconds(700), let fingerprint = preview.fingerprint {
                let latest = try await captureScope(scope, maximumDimension: Self.previewDimension)
                guard isWatching(generation) else { return false }
                guard latest.frame == preview.frame, let now = LiveFrameDiff.fingerprint(of: latest.image),
                      !LiveFrameDiff.hasChanged(fingerprint, now) else {
                    clearTranslation()
                    return false
                }
            }
            if !outcome.needsDownload.isEmpty {
                resultStatus = .needsDownload
            } else if batch.translations.isEmpty {
                resultStatus = outcome.inTarget.count == batch.requests.count ? .inTarget(Translator.name(of: target)) : .failed
            }
        }

        if !batch.translations.isEmpty, batch.requests.isEmpty || batch.translations.count > hits {
            await show(batch.translations)
        }
        guard isWatching(generation) else { return false }
        setStatus(resultStatus)
        return true
    }

    private func renderSnapshot(_ snapshot: RenderedSnapshot, generation: Int) async {
        let selected = settings.liveTranslationPlacement
        let placement: LiveTranslationOverlayRenderer.Placement = switch selected {
        case .replace: .replace
        case .beside: .beside
        }
        guard let rendered = await LiveTranslationOverlayRenderer.render(
            snapshot.image,
            lines: snapshot.reading.lines,
            units: snapshot.reading.units,
            translations: snapshot.translations,
            language: snapshot.language,
            placement: placement,
            scale: snapshot.scale
        ) else { return }
        guard isWatching(generation), selected == settings.liveTranslationPlacement,
              let current = lastSnapshot, current.id == snapshot.id else { return }
        liveOverlay.show(rendered, scale: snapshot.scale, over: current.frame, coversDisplay: snapshot.coversDisplay)
        notifyRecordingVisibilityIfChanged()
    }

    private func captureScope(_ scope: Scope, maximumDimension: Int? = nil) async throws -> CapturedFrame {
        switch scope {
        case .display(let display), .area(_, let display):
            return try await capturer.captureRegion(scope.fallbackFrame, on: display, maximumPixelDimension: maximumDimension)
        case .window(let target):
            if let maximumDimension {
                return try await capturer.watchPreview(of: target, layout: displays.layout, maximumDimension: maximumDimension)
            }
            return try await capturer.captureWindow(target, shadow: false, layout: displays.layout)
        }
    }

    private func translateUnits(
        _ units: [TranslationUnit],
        to target: Locale.Language?,
        cloud: (model: CloudModel, translate: Translator.Cloud)?
    ) async throws -> (Translator.Outcome, String) {
        if let cloud {
            do {
                return (try await translator.translate(units, to: target, with: cloud.translate), cloud.model.id.uuidString)
            } catch let error where !(error is CancellationError) && !Task.isCancelled {
                Log.capture.error("Live Translate cloud failed, falling back to on-device: \(String(describing: error), privacy: .public)")
            }
        }
        return (try await translator.translate(units, to: target), "local")
    }

    // MARK: Toolbar & Visibility Sync

    private func showToolbar() {
        let area = scope?.fallbackFrame ?? displays.layout.pointerDisplay?.frame ?? .zero
        toolbar.show(state: currentToolbarState(), near: area, displays: displays.layout.displays.map(\.frame))
    }

    private func updateToolbar() {
        toolbar.update(currentToolbarState())
    }

    private func setStatus(_ newStatus: LiveTranslationToolbar.Status) {
        guard status != newStatus else { return }
        status = newStatus
        updateToolbar()
    }

    private func currentToolbarState() -> LiveTranslationToolbar.State {
        let targetID = settings.translationTarget
        let targetTitle: String
        if targetID.isEmpty {
            targetTitle = ""
        } else if let match = availableLanguages.first(where: { $0.id == targetID }) {
            targetTitle = match.name
        } else {
            targetTitle = Translator.name(of: Locale.Language(identifier: targetID))
        }
        return LiveTranslationToolbar.State(
            status: status,
            placement: settings.liveTranslationPlacement,
            scope: scope?.toolbarChoice ?? .wholeScreen,
            targetLanguageID: targetID,
            targetLanguageTitle: targetTitle,
            appearsInRecordings: settings.liveTranslationAppearsInRecordings,
            canCopy: lastSnapshot != nil,
            availableLanguages: availableLanguages
        )
    }

    private func loadAvailableLanguagesIfNeeded() {
        guard availableLanguages.isEmpty else { return }
        Task { [weak self] in
            let targets = await Translator.targets()
            let mapped = targets.map { (id: Translator.identifier(of: $0), name: Translator.name(of: $0)) }
            guard let self else { return }
            self.availableLanguages = mapped
            if self.isActive {
                self.updateToolbar()
            }
        }
    }

    private func notifyRecordingVisibilityIfChanged() {
        let current = overlayWindowIDForRecording
        guard current != lastOverlayWindowID else { return }
        lastOverlayWindowID = current
        onRecordingVisibilityChanged?()
    }
}
