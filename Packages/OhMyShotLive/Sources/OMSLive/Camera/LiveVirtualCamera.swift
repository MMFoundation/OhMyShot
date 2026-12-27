import Foundation
import Security
import SystemExtensions

public enum LiveCameraError: LocalizedError {
    case unavailable, notInstalled, connection, approvalRequired, restartRequired, requestInProgress

    public var errorDescription: String? {
        switch self {
        case .unavailable: "OhMyShot couldn’t find a valid camera system extension in this app."
        case .notInstalled: "Install the OhMyShot camera extension and allow it in System Settings."
        case .connection: "The OhMyShot camera couldn’t receive video. Check its installation and try again."
        case .approvalRequired: "Allow the OhMyShot camera extension in System Settings, then return to OhMyShot."
        case .restartRequired: "Restart your Mac to finish changing the OhMyShot camera extension."
        case .requestInProgress: "A request to change the OhMyShot camera extension is already in progress."
        }
    }
}

/// Optional, user-activated output. Ordinary builds have no system-extension entitlement or embedded driver.
@MainActor
public final class LiveVirtualCamera {
    public enum Availability: Equatable, Sendable {
        case missingExtension, invalidConfiguration, ready
    }

    public let availability: Availability
    private let host: CameraIdentity?
    private let requests = CameraRequests()
    private nonisolated let sender = CameraSender()

    public init() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            availability = .missingExtension
            host = nil
            return
        }
        let url = Bundle.main.bundleURL
            .appending(path: "Contents/Library/SystemExtensions")
            .appending(path: bundleID + ".camera.systemextension")
        guard FileManager.default.fileExists(atPath: url.path) else {
            availability = .missingExtension
            host = nil
            return
        }
        host = Self.verifiedHost(bundleID: bundleID, extensionURL: url)
        availability = host == nil ? .invalidConfiguration : .ready
    }

    deinit { sender.stop() }

    public var isAvailable: Bool { host != nil }

    public var isInstalled: Bool {
        guard let host else { return false }
        return CameraEndpoint.find(uid: host.deviceUID) != nil
    }

    public func install() async throws {
        guard let host else { throw LiveCameraError.unavailable }
        try await requests.submit(.activationRequest(forExtensionWithIdentifier: host.cameraIdentifier, queue: .main))
    }

    public func uninstall() async throws {
        guard let host else { throw LiveCameraError.unavailable }
        stop()
        try await requests.submit(.deactivationRequest(forExtensionWithIdentifier: host.cameraIdentifier, queue: .main))
    }

    public func start() throws {
        guard let host else { throw LiveCameraError.unavailable }
        guard let endpoint = CameraEndpoint.find(uid: host.deviceUID) else { throw LiveCameraError.notInstalled }
        try sender.start { try CameraDeviceSink(endpoint: endpoint) }
    }

    public nonisolated func send(_ frame: LiveFrame) {
        sender.submit(frame)
    }

    public func stop() { sender.stop() }

    private static func verifiedHost(bundleID: String, extensionURL url: URL) -> CameraIdentity? {
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.developer.system-extension.install" as CFString, nil) as? Bool == true,
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              let host = CameraIdentity.current(), host.identifier == bundleID, groups.contains(host.group),
              CameraIdentity.bundled(at: url) == CameraIdentity(identifier: host.cameraIdentifier, team: host.team)
        else { return nil }
        return host
    }
}

/// The manager calls its delegate on the specified main queue. User approval can arrive much later.
/// Return control to the operator while keeping that request alive until the OS reports its final result.
@MainActor
private final class CameraRequests: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    private var pending: OSSystemExtensionRequest?
    private var waiting: CheckedContinuation<Void, any Error>?

    func submit(_ request: OSSystemExtensionRequest) async throws {
        guard pending == nil else { throw LiveCameraError.requestInProgress }
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            pending = request
            waiting = continuation
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    func request(
        _ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        guard pending === request, existing.bundleIdentifier == ext.bundleIdentifier,
              ext.bundleVersion.compare(existing.bundleVersion, options: .numeric) != .orderedAscending
        else { return .cancel }
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        guard request === pending else { return }
        waiting?.resume(throwing: LiveCameraError.approvalRequired)
        waiting = nil
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if result == .completed {
            finish(request, with: .success(()))
        } else {
            finish(request, with: .failure(LiveCameraError.restartRequired))
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        finish(request, with: .failure(error))
    }

    private func finish(_ request: OSSystemExtensionRequest, with result: Result<Void, any Error>) {
        guard pending === request else { return }
        pending = nil
        waiting?.resume(with: result)
        waiting = nil
    }
}
