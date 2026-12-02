import CoreGraphics
import CoreMedia
import Foundation
import OMSCore

public typealias WindowTrackingValidity = @MainActor () -> Bool

enum WindowFrameAdmission: Sendable {
    case unrestricted, blocked
    case window(WindowTrackingSource, from: CMTime, read: @Sendable () -> WindowCaptureScene?)

    func accepts(_ time: CMTime) -> Bool {
        switch self {
        case .unrestricted: return true
        case .blocked: return false
        case let .window(source, from, read):
            guard time.isNumeric, time >= from, let scene = read() else { return false }
            return source.permits(scene)
        }
    }
}

public struct WindowTrackingSource: Equatable, Sendable {
    public var windowFrame: CGRect?
    public let displayFrame: CGRect?
    public let excludedWindowIDs: Set<CGWindowID>
    public let frontWindowIDs: Set<CGWindowID>?

    public init(windowFrame: CGRect?, displayFrame: CGRect?, excludedWindowIDs: Set<CGWindowID>, frontWindowIDs: Set<CGWindowID>? = nil) {
        self.windowFrame = windowFrame
        self.displayFrame = displayFrame
        self.excludedWindowIDs = excludedWindowIDs
        self.frontWindowIDs = frontWindowIDs
    }

    func permits(_ scene: WindowCaptureScene) -> Bool {
        guard let displayFrame else { return true }
        return scene.isOnScreen && displayFrame.contains(scene.frame) && scene.frame == windowFrame
            && scene.intersectingWindowsAbove.isSubset(of: excludedWindowIDs)
    }

    func crop(for scene: WindowCaptureScene, lastScene: WindowCaptureScene?) -> CGRect? {
        let front = frontWindowIDs ?? lastScene?.windowsAbove.intersection(excludedWindowIDs) ?? []
        guard let displayFrame, scene.isOnScreen, displayFrame.contains(scene.frame),
              scene.intersectingWindowsAbove.isSubset(of: excludedWindowIDs), front.isSubset(of: scene.windowsAbove)
        else { return nil }
        return scene.frame.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
    }
}

struct WindowTrackingPlan {
    enum Update: Equatable {
        case none, crop(CGRect), isolate, restore(CGRect), refresh
    }

    private(set) var applied: WindowTrackingSource
    private var resolvedScene: WindowCaptureScene?
    private var nextRefresh: ContinuousClock.Instant?
    private var retryAt: ContinuousClock.Instant?
    private var retryDelay: Duration = .milliseconds(250)
    private enum Repair: Equatable { case refresh, crop, cachedFilter }
    private var repair: Repair?
    private let supportsMotion: Bool
    private(set) var motionBackdrop: WindowTrackingSource?
    private var previousFrame: CGRect?
    private var movedLastTick = false
    private var lastMove: ContinuousClock.Instant?

    init(applied: WindowTrackingSource, supportsMotion: Bool = false) {
        self.applied = applied
        self.supportsMotion = supportsMotion
        previousFrame = applied.windowFrame
    }

    mutating func update(for scene: WindowCaptureScene, at now: ContinuousClock.Instant) -> Update {
        let moving = observeMotion(scene.frame, at: now)
        if let retryAt, now < retryAt { return .none }
        if repair == .refresh { return pacedRefresh(at: now) }
        if let motionBackdrop {
            return settleMotion(on: motionBackdrop, scene: scene, at: now)
        }
        if repair == .cachedFilter { return .isolate }
        if let rect = applied.crop(for: scene, lastScene: resolvedScene) {
            if resolvedScene == nil { resolvedScene = scene }
            if moving { return .isolate }
            guard repair == .crop || scene.frame != applied.windowFrame else { return .none }
            return .crop(rect)
        }
        if applied.displayFrame == nil, let resolvedScene,
           resolvedScene.isOnScreen == scene.isOnScreen, resolvedScene.frame == scene.frame,
           resolvedScene.intersectingWindowsAbove == scene.intersectingWindowsAbove { return .none }
        return pacedRefresh(at: now)
    }

    private mutating func settleMotion(on backdrop: WindowTrackingSource, scene: WindowCaptureScene, at now: ContinuousClock.Instant) -> Update {
        if let lastMove, now - lastMove < .milliseconds(120) { return repair == .cachedFilter ? .isolate : .none }
        if let rect = backdrop.crop(for: scene, lastScene: resolvedScene) { return .restore(rect) }
        return pacedRefresh(at: now)
    }

    private mutating func pacedRefresh(at now: ContinuousClock.Instant) -> Update {
        if let nextRefresh, now < nextRefresh { return .none }
        nextRefresh = now.advanced(by: .milliseconds(250))
        return .refresh
    }

    private mutating func observeMotion(_ frame: CGRect, at now: ContinuousClock.Instant) -> Bool {
        guard supportsMotion else { return false }
        let changed = previousFrame != frame
        let continuing = changed && movedLastTick
        if changed { lastMove = now }
        movedLastTick = changed
        previousFrame = frame
        return continuing
    }

    mutating func succeeded(_ source: WindowTrackingSource, scene: WindowCaptureScene, update: Update = .refresh) {
        motionBackdrop = update == .isolate ? (motionBackdrop ?? applied) : nil
        applied = source
        resolvedScene = scene
        repair = nil
        retryDelay = .milliseconds(250)
        retryAt = nil
    }

    mutating func failed(_ update: Update, at now: ContinuousClock.Instant) {
        switch update {
        case .isolate, .restore: repair = .cachedFilter
        case .refresh: repair = .refresh
        case .crop: repair = .crop
        case .none: return
        }
        retryAt = now.advanced(by: retryDelay)
        retryDelay = min(.seconds(2), retryDelay * 2)
    }
}

@MainActor
final class WindowRecordingTracker {
    typealias Refresh = @MainActor (@escaping WindowTrackingValidity) async throws -> WindowTrackingSource
    typealias Crop = @MainActor (CGRect, @escaping WindowTrackingValidity) async throws -> Void
    typealias CachedFilter = @MainActor (CGRect?, @escaping WindowTrackingValidity) async throws -> Void

    private var task: Task<Void, Never>?
    private var active = true
    private var plan: WindowTrackingPlan
    private let current: WindowTrackingValidity
    private let read: @Sendable () -> WindowCaptureScene?
    private let crop: Crop
    private let cachedFilter: CachedFilter?
    private let refresh: Refresh
    private let didApply: @MainActor (WindowTrackingSource) -> Void

    init(
        applied: WindowTrackingSource, isCurrent: @escaping WindowTrackingValidity,
        read: @escaping @Sendable () -> WindowCaptureScene?,
        crop: @escaping Crop, cachedFilter: CachedFilter? = nil, refresh: @escaping Refresh,
        didApply: @escaping @MainActor (WindowTrackingSource) -> Void
    ) {
        plan = WindowTrackingPlan(applied: applied, supportsMotion: cachedFilter != nil)
        current = isCurrent
        self.read = read
        self.crop = crop
        self.cachedFilter = cachedFilter
        self.refresh = refresh
        self.didApply = didApply
    }

    func start() {
        task = Task { [weak self] in
            while self?.isCurrent == true {
                await self?.tick()
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
    }

    func cancel() {
        active = false
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }

    private var isCurrent: Bool { active && !Task.isCancelled && current() }

    func tick() async {
        guard isCurrent, let scene = await Self.sample(read), isCurrent else { return }
        let update = plan.update(for: scene, at: .now)
        let valid: WindowTrackingValidity = { [weak self] in self?.isCurrent == true }
        do {
            var source = plan.applied
            switch update {
            case .none: return
            case .crop(let rect):
                try await crop(rect, valid)
                source.windowFrame = scene.frame
            case .isolate:
                guard let cachedFilter else { return }
                try await cachedFilter(nil, valid)
                source = .init(windowFrame: scene.frame, displayFrame: nil, excludedWindowIDs: [])
            case .restore(let rect):
                guard let cachedFilter, var backdrop = plan.motionBackdrop else { return }
                try await cachedFilter(rect, valid)
                backdrop.windowFrame = scene.frame
                source = backdrop
            case .refresh:
                source = try await refresh(valid)
            }
            guard valid() else { return }
            plan.succeeded(source, scene: scene, update: update)
            didApply(source)
        } catch {
            guard valid() else { return }
            plan.failed(update, at: .now)
        }
    }

    @concurrent private static func sample(_ read: @Sendable () -> WindowCaptureScene?) async -> WindowCaptureScene? {
        read()
    }
}
