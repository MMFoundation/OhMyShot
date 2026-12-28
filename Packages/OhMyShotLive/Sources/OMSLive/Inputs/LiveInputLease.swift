import ColorSync
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization

enum LiveInputKey: Hashable, Sendable {
    case video(UUID)
    case audio(LiveAudioInput)
}

/// Capture a particular window, never a crop of its screen. Check its identity and visibility
/// again at presentation time, including when ScreenCaptureKit sends only idle frames.
struct LiveWindowIdentity: Hashable, Sendable {
    let id: CGWindowID
    let owner: pid_t

    /// Query precisely these window numbers in one WindowServer round trip. Core Graphics
    /// expects raw CGWindowID values in a callback-free CFArray, not boxed NSNumbers.
    static func visible(_ targets: Set<LiveWindowIdentity>) -> Set<LiveWindowIdentity> {
        let requested = Set(targets.map(\.id)).subtracting([kCGNullWindowID])
        guard !requested.isEmpty else { return [] }
        var raw = requested.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let ids = raw.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) }
        guard let ids, let rows = CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary] else { return [] }
        return matching(targets, rows: rows)
    }

    static func matching(_ targets: Set<LiveWindowIdentity>, rows: [NSDictionary]) -> Set<LiveWindowIdentity> {
        var accepted = Set<LiveWindowIdentity>()
        for row in rows {
            guard let id = row[kCGWindowNumber] as? CGWindowID, let owner = row[kCGWindowOwnerPID] as? pid_t else { continue }
            let target = LiveWindowIdentity(id: id, owner: owner)
            if targets.contains(target), target.allows(row) { accepted.insert(target) }
        }
        return accepted
    }

    func allows(_ row: NSDictionary) -> Bool {
        guard id != kCGNullWindowID, owner > 0, owner != getpid(),
              row[kCGWindowNumber] as? CGWindowID == id, row[kCGWindowOwnerPID] as? pid_t == owner,
              row[kCGWindowIsOnscreen] as? Bool == true, row[kCGWindowLayer] as? Int == 0 else { return false }
        guard let bounds = row[kCGWindowBounds] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty,
              rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite else { return false }
        guard let alpha = row[kCGWindowAlpha] as? Double, alpha.isFinite, alpha > 0,
              let access = row[kCGWindowSharingState] as? UInt32, access != CGWindowSharingType.none.rawValue else { return false }
        return true
    }
}

/// Bind the chosen screen to its hardware identity as well as its transient display number.
/// A different screen may receive the same number after docking or unplugging.
struct LiveDisplayIdentity: Sendable {
    let id: CGDirectDisplayID
    let uuid: String

    init?(_ id: CGDirectDisplayID) {
        guard let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        let uuid = CFUUIDCreateString(nil, value) as String
        guard uuid != "00000000-0000-0000-0000-000000000000" else { return nil }
        self.id = id
        self.uuid = uuid
    }

    func isVisible() -> Bool {
        CGDisplayIsOnline(id) != 0 && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
            && LiveDisplayIdentity(id)?.uuid == uuid
    }
}

enum LiveInputPolicy: Sendable {
    case image, camera, microphone, computer
    case display(LiveDisplayIdentity)
    case window(LiveWindowIdentity)

    var needsWatch: Bool {
        switch self {
        case .image, .computer: false
        default: true
        }
    }

    func permitsCapture(visibleWindows: Set<LiveWindowIdentity>? = nil) -> Bool {
        switch self {
        case .window(let window): (visibleWindows ?? LiveWindowIdentity.visible([window])).contains(window)
        case .display(let display): display.isVisible()
        default: true
        }
    }

    func stalled(since start: Double?, lastSample: Double?, now: Double) -> Bool {
        guard let start else { return false }
        switch self {
        case .image, .computer:
            return false
        case .camera:
            return lastSample.map { now - $0 > 2 } ?? (now - start > 8)
        case .microphone:
            return now - (lastSample ?? start) > 5
        case .display, .window:
            // A stationary screen can legitimately deliver no further images.
            return lastSample == nil && now - start > 8
        }
    }
}

/// Unique to one start. A late callback from an old stream can only address its revoked lease,
/// even when the same source slot has been assigned to another camera or window.
final class LiveInputLease: Sendable {
    private struct State {
        var active = true
        var startedAt: Double?
        var lastSample: Double?
        var lastValidation: Double?
        var frame: LiveFrame?
    }

    let key: LiveInputKey
    let policy: LiveInputPolicy
    private let state = Mutex(State())
    private let audioDelivery = NSRecursiveLock()
    private let mixer: LiveMixer?
    private let receive: (@Sendable (LivePCM) -> Void)?
    private let failure: @Sendable (LiveInputLease) -> Void

    init(key: LiveInputKey, policy: LiveInputPolicy, mixer: LiveMixer? = nil,
         receive: (@Sendable (LivePCM) -> Void)? = nil,
         failure: @escaping @Sendable (LiveInputLease) -> Void) {
        self.key = key
        self.policy = policy
        self.mixer = mixer
        self.receive = receive
        self.failure = failure
    }

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    var active: Bool { state.withLock { $0.active } }

    func started(at time: Double = LiveInputLease.now) {
        state.withLock { $0.startedAt = time }
    }

    func publish(_ frame: LiveFrame, at time: Double = LiveInputLease.now) {
        state.withLock {
            guard $0.active else { return }
            $0.frame = frame
            $0.lastSample = time
        }
    }

    func deliver(_ block: LivePCM, at time: Double = LiveInputLease.now) {
        deliver(block, at: time, convertedUnder: nil)
    }

    /// Each driver calls this on its own serial sample queue. Conversion runs outside
    /// the delivery lock so a slow resampler cannot hold up source revocation.
    func deliver(_ sample: CMSampleBuffer, using converter: LivePCMConverter, clock: CMClock? = nil,
                 at time: Double = LiveInputLease.now) throws {
        guard case .audio(let input) = key, state.withLock({ $0.active && $0.startedAt != nil }) else { return }
        let boundary = mixer?.captureBoundary(for: input) ?? LiveAudioBoundary()
        let block = try converter.convert(sample, clock: clock, boundary: boundary)
        deliver(block, at: time, convertedUnder: boundary)
    }

    private func deliver(_ block: LivePCM?, at time: Double, convertedUnder boundary: LiveAudioBoundary?) {
        // Delivery is serialized with stop so the mixer can safely reset after stopAudio returns.
        audioDelivery.withLock {
            guard state.withLock({ state in
                // A driver may deliver buffers before start returns, then fail. Those samples
                // must never enter the shared mixer for an input the UI could not enable.
                guard state.active, state.startedAt != nil else { return false }
                state.lastSample = time
                return true
            }) else { return }
            // Valid callbacks keep the microphone watchdog alive even while muted.
            guard let block else { return }
            if let mixer, case .audio(let input) = key {
                mixer.push(block, from: input, convertedUnder: boundary)
            } else {
                receive?(block)
            }
        }
    }

    func frame(at time: Double = LiveInputLease.now, visibleWindows: Set<LiveWindowIdentity>? = nil) -> LiveFrame? {
        validate(at: time, visibleWindows: visibleWindows)
        return state.withLock { $0.frame }
    }

    /// Per-frame reads always validate. Suppress only a redundant background check performed
    /// soon after one of those reads. Sources off the program and preview stay monitored.
    func needsValidation(at time: Double) -> Bool {
        guard policy.needsWatch else { return false }
        return state.withLock { $0.active && time - ($0.lastValidation ?? -.infinity) >= 0.18 }
    }

    func validate(at time: Double = LiveInputLease.now, visibleWindows: Set<LiveWindowIdentity>? = nil) {
        guard policy.needsWatch, active else { return }
        guard policy.permitsCapture(visibleWindows: visibleWindows) else { return fail() }
        let stalled = state.withLock { state in
            state.lastValidation = time
            return policy.stalled(since: state.startedAt, lastSample: state.lastSample, now: time)
        }
        if stalled { fail() }
    }

    /// Immediately blank the source on the delivery thread. The main actor can tear down
    /// the capture session and update the UI later, without letting another frame through.
    func fail() {
        if revoke() { failure(self) }
    }

    @discardableResult
    func revoke() -> Bool {
        audioDelivery.withLock {
            state.withLock {
                guard $0.active else { return false }
                $0.active = false
                $0.frame = nil
                return true
            }
        }
    }
}

/// Snapshot only requested layers. Visibility is checked once per frame for all visible
/// windows, regardless of how often a layer is reused in the preview or either scene.
final class LiveInputStore: Sendable {
    private let inputs = Mutex([LiveInputKey: LiveInputLease]())
    private let query: @Sendable (Set<LiveWindowIdentity>) -> Set<LiveWindowIdentity>

    init(query: @escaping @Sendable (Set<LiveWindowIdentity>) -> Set<LiveWindowIdentity> = LiveWindowIdentity.visible) {
        self.query = query
    }

    func put(_ lease: LiveInputLease) {
        inputs.withLock { $0[lease.key] = lease }
    }

    func remove(_ key: LiveInputKey) {
        inputs.withLock { $0[key] = nil }
    }

    private func visibleWindows(in leases: [LiveInputLease]) -> Set<LiveWindowIdentity> {
        var targets = Set<LiveWindowIdentity>()
        for lease in leases {
            if case .window(let target) = lease.policy { targets.insert(target) }
        }
        return targets.isEmpty ? [] : query(targets)
    }

    func checkDormant(at time: Double = LiveInputLease.now) {
        let leases = inputs.withLock { $0 }.values.filter { $0.needsValidation(at: time) }
        let visible = visibleWindows(in: leases)
        for lease in leases { lease.validate(at: time, visibleWindows: visible) }
    }

    func snapshot(for sourceIDs: Set<UUID>? = nil, at time: Double = LiveInputLease.now) -> [UUID: LiveFrame] {
        let current = inputs.withLock { $0 }
        let selected = current.values.filter {
            guard case .video(let id) = $0.key else { return false }
            return sourceIDs?.contains(id) ?? true
        }
        let visible = visibleWindows(in: selected)
        var frames: [UUID: LiveFrame] = [:]
        for lease in selected {
            guard case .video(let id) = lease.key else { continue }
            frames[id] = lease.frame(at: time, visibleWindows: visible)
        }
        // A stop or replacement can happen while WindowServer is answering the query.
        return inputs.withLock { active in
            frames.filter { id, _ in
                let key = LiveInputKey.video(id)
                return active[key] === current[key] && active[key]?.active == true
            }
        }
    }
}
