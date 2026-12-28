import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum LiveInputKind: String, Sendable {
    case display, window, camera
}

/// An explicit, session-scoped selection. Titles and numeric window IDs are never used to
/// look up a replacement. The original ScreenCaptureKit or AVFoundation object stays on main.
public struct LiveInputChoice: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let kind: LiveInputKind
    fileprivate let selection: LiveSelection

    @MainActor fileprivate init(title: String, kind: LiveInputKind, scope: UUID, target: LiveSelection.Target) {
        self.id = UUID().uuidString
        self.title = title
        self.kind = kind
        self.selection = LiveSelection(scope: scope, target: target)
    }
}

@MainActor
private final class LiveSelection {
    enum Target {
        case display(SCDisplay, LiveDisplayIdentity, [SCRunningApplication])
        case window(SCWindow, LiveWindowIdentity)
        case camera(AVCaptureDevice)
    }

    let scope: UUID
    let target: Target

    init(scope: UUID, target: Target) {
        self.scope = scope
        self.target = target
    }
}

enum LiveInputError: Error {
    case unavailable, permissionDenied, invalidImage, invalidFormat, startFailed
}

protocol LiveInputDriver: AnyObject {
    @MainActor var microphoneName: String? { get }
    @MainActor func start() async throws
    @MainActor func update(format: LiveFormat) async throws
    @MainActor func stop()
}

extension LiveInputDriver {
    @MainActor var microphoneName: String? { nil }
}

/// Source discovery, permission requests and capture start only in response to explicit actions.
/// The preview and the program read the same set of source buffers without touching UI objects.
@MainActor
public final class LiveInputHub {
    public var onFailure: (@MainActor (UUID) -> Void)?
    public var onAudioFailure: (@MainActor (LiveAudioInput) -> Void)?

    /// Each source owns one serial configuration loop. If the operator changes profiles
    /// several times during a slow update, only the last pending change is applied next.
    @MainActor private final class Slot {
        let lease: LiveInputLease
        var driver: (any LiveInputDriver)?
        var started = false
        private var current: LiveFormat?
        private var desired: LiveFormat?
        private var updating: Task<Void, Never>?

        init(lease: LiveInputLease, format: LiveFormat?) {
            self.lease = lease
            current = format
        }

        func request(_ format: LiveFormat) {
            guard current != nil else { return }
            desired = format
            applyIfNeeded()
        }

        func applyIfNeeded() {
            guard started, updating == nil, change != nil, let driver else { return }
            updating = Task { [weak self] in
                defer { self?.updating = nil }
                while !Task.isCancelled, let self, lease.active, let format = change {
                    do {
                        try await driver.update(format: format)
                        current = format
                    } catch {
                        lease.fail()
                        return
                    }
                }
            }
        }

        private var change: LiveFormat? {
            guard let current, let desired else { return nil }
            if current.width == desired.width, current.height == desired.height,
               current.framesPerSecond == desired.framesPerSecond { return nil }
            return desired
        }

        func stop() {
            lease.revoke()
            updating?.cancel()
            driver?.stop()
        }
    }

    private var scope = UUID()
    private var slots: [LiveInputKey: Slot] = [:]
    private nonisolated let inputs = LiveInputStore()
    private var monitor: Task<Void, Never>?

    public init() {}

    isolated deinit { stopAll() }

    public private(set) var screenSourcesUnavailable = false
    /// Session-only identity of the actual device. Reconnecting can pick a new system default.
    public private(set) var microphoneName: String?

    public func choices() async throws -> [LiveInputChoice] {
        let current = scope
        try Task.checkCancellation()
        var options: [LiveInputChoice] = []
        var screenError: (any Error)?
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            options = screenChoices(content)
        } catch {
            // The camera remains independently selectable when Screen Recording is denied.
            screenError = error
        }
        try Task.checkCancellation()
        guard scope == current else { throw CancellationError() }
        let cameras = await Self.cameraDevices()
        try Task.checkCancellation()
        guard scope == current else { throw CancellationError() }
        for device in cameras where device.isConnected {
            guard Self.allowsCamera(id: device.uniqueID, model: device.modelID, name: device.localizedName) else { continue }
            options.append(LiveInputChoice(title: device.localizedName, kind: .camera, scope: current, target: .camera(device)))
        }
        screenSourcesUnavailable = screenError != nil || !options.contains { $0.kind == .display }
        if options.isEmpty, let screenError { throw screenError }
        return options
    }

    /// Discovering external and Continuity devices may block while the system loads
    /// capture plug-ins. Do this off the UI thread, only after an explicit request.
    @concurrent private nonisolated static func cameraDevices() async -> sending [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    @concurrent private nonisolated static func microphone() async -> sending AVCaptureDevice? {
        AVCaptureDevice.default(for: .audio)
    }

    /// Never feed the program's own virtual camera back into its input. AVFoundation can
    /// expose a decorated UID, so also recognize the model and the two extension names.
    nonisolated static func allowsCamera(id: String, model: String, name: String) -> Bool {
        let value = id.uppercased()
        guard !value.contains("E6C4B395-F359-45C0-AF5E-FC857B470100"),
              !value.contains("E6C4B395-F359-45C0-AF5E-FC857B470101") else { return false }
        return model != "OhMyShot Virtual Camera" && name != "OhMyShot Camera" && name != "OhMyShot Camera Dev"
    }

    private func screenChoices(_ content: SCShareableContent) -> [LiveInputChoice] {
        let excluded = Self.excludedApplications(in: content)
        var results: [LiveInputChoice] = []
        // Fail closed if ScreenCaptureKit cannot identify our process. Filtering by application
        // excludes private previews and windows opened *after* capture has started, too.
        if excluded.contains(where: { $0.processID == getpid() }) {
            for display in content.displays {
                guard let identity = LiveDisplayIdentity(display.displayID) else { continue }
                let name = NSScreen.screens.first {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
                }?.localizedName ?? String(display.displayID)
                let title = "\(name) (\(display.width) × \(display.height))"
                results.append(.init(title: title, kind: .display, scope: scope, target: .display(display, identity, excluded)))
            }
        }
        let privatePIDs = Set(excluded.map(\.processID)).union([getpid()])
        for window in content.windows {
            guard window.isOnScreen, window.windowLayer == 0, !window.frame.isEmpty,
                  let app = window.owningApplication, !privatePIDs.contains(app.processID) else { continue }
            let identity = LiveWindowIdentity(id: window.windowID, owner: app.processID)
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = title.isEmpty ? app.applicationName : "\(app.applicationName) — \(title)"
            results.append(.init(title: "\(name) (\(window.windowID))", kind: .window, scope: scope, target: .window(window, identity)))
        }
        return results
    }

    private static func excludedApplications(in content: SCShareableContent) -> [SCRunningApplication] {
        let bundle = Bundle.main.bundleIdentifier
        let base = bundle?.hasSuffix(".dev") == true ? bundle.map { String($0.dropLast(4)) } : bundle
        let own = Set([base, base.map { $0 + ".dev" }].compactMap { $0 })
        var seen = Set<pid_t>()
        return (content.applications + content.windows.compactMap(\.owningApplication)).filter {
            ($0.processID == getpid() || own.contains($0.bundleIdentifier)) && seen.insert($0.processID).inserted
        }
    }

    public func start(_ choice: LiveInputChoice, id: UUID, format: LiveFormat) async throws {
        guard format.isValid else { throw LiveInputError.invalidFormat }
        guard choice.selection.scope == scope else { throw LiveInputError.unavailable }
        switch choice.selection.target {
        case .display(let display, let identity, let excluded):
            try await activate(.video(id), policy: .display(identity), format: format) { lease in
                let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                return try LiveScreenInput(filter: filter, format: format, lease: lease)
            }
        case .window(let window, let identity):
            try await activate(.video(id), policy: .window(identity), format: format) { lease in
                let filter = SCContentFilter(desktopIndependentWindow: window)
                return try LiveScreenInput(filter: filter, format: format, lease: lease)
            }
        case .camera(let device):
            try await activate(.video(id), policy: .camera, format: format) { lease in
                try await Self.requestAccess(for: .video)
                guard lease.active, device.isConnected else { throw LiveInputError.unavailable }
                return LiveDeviceInput(device: device, format: format, lease: lease)
            }
        }
    }

    public func startImage(at url: URL, id: UUID) async throws {
        try await activate(.video(id), policy: .image) { lease in
            let image = try await LiveStillImage.read(url)
            try Task.checkCancellation()
            lease.publish(image)
            return nil
        }
    }

    /// For continuous PCM consumers with independent controls. Route a live program
    /// through startAudio(_:mixer:) so mute applies before sample-rate conversion.
    public func startAudio(_ input: LiveAudioInput, receive: @escaping @Sendable (LivePCM) -> Void) async throws {
        try await startAudio(input, mixer: nil, receive: receive)
    }

    /// Use the program mixer's capture boundary before resampling either live input.
    public func startAudio(_ input: LiveAudioInput, mixer: LiveMixer) async throws {
        try await startAudio(input, mixer: mixer, receive: nil)
    }

    private func startAudio(_ input: LiveAudioInput, mixer: LiveMixer?, receive: (@Sendable (LivePCM) -> Void)?) async throws {
        switch input {
        case .computer:
            try await activate(.audio(input), policy: .computer, mixer: mixer, receive: receive) { lease in
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard lease.active, let display = content.displays.first else { throw LiveInputError.unavailable }
                let filter = SCContentFilter(display: display, excludingApplications: Self.excludedApplications(in: content), exceptingWindows: [])
                return try LiveScreenInput(filter: filter, format: nil, lease: lease)
            }
        case .microphone:
            try await activate(.audio(input), policy: .microphone, mixer: mixer, receive: receive) { lease in
                try await Self.requestAccess(for: .audio)
                guard lease.active, let device = await Self.microphone(), lease.active, device.isConnected else {
                    throw LiveInputError.unavailable
                }
                return LiveDeviceInput(device: device, format: nil, lease: lease)
            }
        }
    }

    private static func requestAccess(for type: AVMediaType) async throws {
        try Task.checkCancellation()
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: type) else { throw LiveInputError.permissionDenied }
        default: throw LiveInputError.permissionDenied
        }
        try Task.checkCancellation()
    }

    public nonisolated func frames() -> [UUID: LiveFrame] {
        inputs.snapshot()
    }

    /// Pass the union of the visible program, transition and private preview layers.
    public nonisolated func frames(for sourceIDs: Set<UUID>) -> [UUID: LiveFrame] {
        inputs.snapshot(for: sourceIDs)
    }

    /// Adjust existing video streams without replacing their window filters or devices.
    /// Image and audio inputs are unaffected by a change to the output profile.
    public func update(format: LiveFormat) {
        guard format.isValid else { return }
        for slot in slots.values { slot.request(format) }
    }

    public func stop(_ id: UUID) { remove(.video(id)) }

    public func stopAudio(_ input: LiveAudioInput) { remove(.audio(input)) }

    public func stopAll() {
        scope = UUID()
        for key in Array(slots.keys) { remove(key) }
    }

    /// Reserve the slot before any await. A Stop during a permission sheet, image decode, or
    /// capture startup must win over that work, including a late failure from the old stream.
    func activate(_ key: LiveInputKey, policy: LiveInputPolicy, format: LiveFormat? = nil,
                  mixer: LiveMixer? = nil, receive: (@Sendable (LivePCM) -> Void)? = nil,
                  make: @MainActor (LiveInputLease) async throws -> (any LiveInputDriver)?) async throws {
        try Task.checkCancellation()
        remove(key)
        let lease = LiveInputLease(key: key, policy: policy, mixer: mixer, receive: receive) { [weak self] failed in
            Task { @MainActor in self?.failed(failed) }
        }
        let slot = Slot(lease: lease, format: format)
        slots[key] = slot
        do {
            try await withTaskCancellationHandler {
                try check(lease)
                let driver = try await make(lease)
                try check(lease)
                if let driver {
                    slot.driver = driver
                    try await driver.start()
                    try check(lease)
                }
                lease.started()
                slot.started = true
                if key == .audio(.microphone) { microphoneName = driver?.microphoneName }
                inputs.put(lease)
                slot.applyIfNeeded()
                if policy.needsWatch { beginMonitoring() }
            } onCancel: { [weak self] in
                lease.revoke()
                Task { @MainActor in self?.remove(key, matching: lease) }
            }
            try Task.checkCancellation()
        } catch {
            remove(key, matching: lease)
            throw error
        }
    }

    private func check(_ lease: LiveInputLease) throws {
        try Task.checkCancellation()
        guard slots[lease.key]?.lease === lease else { throw CancellationError() }
        guard lease.active, lease.policy.permitsCapture() else { throw LiveInputError.unavailable }
    }

    /// One watchdog for all active captures. No timer exists for stills or an idle hub.
    private func beginMonitoring() {
        guard monitor == nil else { return }
        monitor = Task.detached(priority: .utility) { [inputs] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                inputs.checkDormant()
            }
        }
    }

    private func remove(_ key: LiveInputKey, matching lease: LiveInputLease? = nil) {
        guard let slot = slots[key], lease == nil || slot.lease === lease else { return }
        slots[key] = nil
        if key == .audio(.microphone) { microphoneName = nil }
        slot.stop()
        inputs.remove(key)
        if !slots.values.contains(where: { $0.started && $0.lease.policy.needsWatch }) {
            monitor?.cancel()
            monitor = nil
        }
    }

    private func failed(_ lease: LiveInputLease) {
        let key = lease.key
        guard let current = slots[key], current.lease === lease else { return }
        remove(key)
        guard current.started else { return } // Startup reports its own error to the caller.
        switch key {
        case .video(let id): onFailure?(id)
        case .audio(let input): onAudioFailure?(input)
        }
    }
}
