import AppKit
import Foundation
import Sparkle

/// A transport retry may reuse a click only for the same signed enclosure.
/// Sparkle still verifies the feed and archive independently on both routes.
struct UpdateArchive: Equatable {
    let version: String
    let build: String
    let url: URL
    let bytes: UInt64
    let signature: String

    init?(_ item: SUAppcastItem) {
        guard item.signingValidationStatus == .succeeded, let file = item.fileURL, item.contentLength > 0,
              let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any],
              let signature = enclosure["sparkle:edSignature"] as? String, !signature.isEmpty else { return nil }
        version = item.displayVersionString
        build = item.versionString
        url = file
        bytes = item.contentLength
        self.signature = signature
    }
}

/// Keep the decision attached to the Sparkle session that discovered the update.
/// Sparkle owns validation, downloading, extraction, termination and installation.
@MainActor
final class UpdateUserDriver: NSObject, SPUUserDriver {
    private let standard = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
    private lazy var panel = UpdateWindow()
    private var nativeSession = false
    private var offer: ((Bool) -> Void)?
    private var bytes: UInt64 = 0
    private var expected: UInt64 = 0
    private var lastPercent = -1
    private var version = ""
    private var postponed = false
    private var waitingForIdle: (() -> Void)?
    private var idleCheck: Task<Void, Never>?

    var canPresent: () -> Bool = { true }
    var shouldOffer: (SUAppcastItem) -> Bool = { _ in true }
    var onReminded: (SUAppcastItem) -> Void = { _ in }
    var onUserDownload: (SUAppcastItem) -> Void = { _ in }
    var canResume: (SUAppcastItem) -> Bool = { _ in false }
    var willRetry: (NSError) -> Bool = { _ in false }
    var onActivity: (String?) -> Void = { _ in }

    func presentIfPossible() {
        guard offer != nil || waitingForIdle != nil, canPresent() else { return }
        if let resume = waitingForIdle {
            stopWaitingForIdle()
            resume()
        } else {
            presentOffer()
        }
    }

    private func presentOffer() {
        let pending = offer
        offer = nil
        pending?(true)
    }

    func discardPendingOffer() {
        let pending = offer
        offer = nil
        pending?(false)
    }

    #if DEBUG
    func showPreview(version: String) {
        guard !panel.isVisible else { return }
        panel.show(title: String(localized: "OhMyShot \(version) Is Available"),
                   detail: String(localized: "You can keep working. Choose when to restart after the download."),
                   buttons: [
                       .init(action: .skip, title: String(localized: "Skip This Version")),
                       .init(action: .later, title: String(localized: "Remind Me Tomorrow")),
                       .init(action: .download, title: String(localized: "Download Update")),
                   ], close: .later, focus: false) { [weak self] _ in self?.panel.dismiss() }
    }
    #endif

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if !state.userInitiated, !shouldOffer(item) {
            reply(.dismiss)
            return
        }
        version = item.displayVersionString
        offer = { [weak self] present in
            guard present, let self else { return reply(.dismiss) }
            // Let Sparkle handle informational, critical, major, and non-app updates,
            // including any special actions or warnings required for those updates.
            guard !item.isInformationOnlyUpdate, !item.isMajorUpgrade, !item.isCriticalUpdate,
                  item.signingValidationStatus == .succeeded, item.fileURL?.pathExtension.lowercased() == "zip",
                  item.releaseNotesURL == nil else {
                self.nativeSession = true
                self.standard.showUpdateFound(with: item, state: state, reply: reply)
                return
            }
            if state.userInitiated { self.standard.dismissUpdateInstallation() }
            if state.stage == .notDownloaded, self.canResume(item) {
                reply(.install)
                return
            }
            if !state.userInitiated { self.onReminded(item) }
            switch state.stage {
            case .installing:
                self.showRestart(focus: state.userInitiated, reply: reply)
            case .notDownloaded, .downloaded:
                self.showOffer(item: item, downloaded: state.stage == .downloaded, focus: state.userInitiated, reply: reply)
            @unknown default:
                self.nativeSession = true
                self.standard.showUpdateFound(with: item, state: state, reply: reply)
            }
        }
        if state.userInitiated { presentOffer() } else { presentIfPossible() }
    }

    private func showOffer(item: SUAppcastItem, downloaded: Bool, focus: Bool, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var detail = String(localized: "Current version: \(installed)")
        if item.contentLength > 0 { detail += "  ·  " + Self.size(item.contentLength) }
        let button = downloaded ? String(localized: "Prepare Update") : String(localized: "Download Update")
        let title = String(localized: "OhMyShot \(version) Is Available")
        panel.show(title: title, detail: detail, notes: item.itemDescription, buttons: [
            .init(action: .skip, title: String(localized: "Skip This Version")),
            .init(action: .later, title: String(localized: "Remind Me Tomorrow")),
            .init(action: .download, title: button),
        ], close: .later, focus: focus) { [weak self] action in
            switch action {
            case .download:
                self?.onUserDownload(item)
                reply(.install)
            case .skip:
                self?.panel.dismiss()
                reply(.skip)
            default:
                self?.onReminded(item)
                self?.panel.dismiss()
                reply(.dismiss)
            }
        }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if nativeSession { return standard.showDownloadInitiated(cancellation: cancellation) }
        expected = 0
        bytes = 0
        lastPercent = -1
        let title = String(localized: "Downloading OhMyShot \(version)…")
        onActivity(title)
        panel.show(title: title, detail: String(localized: "You can keep working. Choose when to restart after the download."),
                   progress: true, buttons: [.init(action: .cancel, title: String(localized: "Cancel"))],
                   close: .cancel, focus: false) { [weak self] _ in
            self?.panel.dismiss()
            cancellation()
        }
    }

    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        if nativeSession { return standard.showDownloadDidReceiveExpectedContentLength(length) }
        expected = length
        lastPercent = -1
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if nativeSession { return standard.showDownloadDidReceiveData(ofLength: length) }
        bytes += min(length, UInt64.max - bytes)
        guard expected > 0 else { return }
        let fraction = min(1, Double(bytes) / Double(expected))
        let percent = Int(fraction * 100)
        guard percent != lastPercent else { return }
        lastPercent = percent
        panel.setProgress(fraction, detail: "\(Self.size(bytes)) / \(Self.size(expected))  ·  \(percent)%")
    }

    private static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    func showDownloadDidStartExtractingUpdate() {
        if nativeSession { return standard.showDownloadDidStartExtractingUpdate() }
        let title = String(localized: "Preparing Update…")
        onActivity(title)
        panel.show(title: title, detail: String(localized: "Verifying and preparing OhMyShot \(version)."),
                   progress: true, buttons: [], close: nil, focus: false) { _ in }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if nativeSession { return standard.showExtractionReceivedProgress(progress) }
        panel.setProgress(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if nativeSession { return standard.showReady(toInstallAndRelaunch: reply) }
        showRestart(focus: false, reply: reply)
    }

    private func showRestart(focus: Bool, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let title = String(localized: "OhMyShot \(version) Is Ready to Install")
        onActivity(title)
        let ready = canPresent()
        if !ready {
            // Some editors close without activating a different window. Recheck only
            // while a restart is blocked, and never restart on a timer.
            waitForIdle { [weak self] in self?.showRestart(focus: false, reply: reply) }
        }
        let detail = ready
            ? String(localized: "Restart OhMyShot now, or install the update when you quit.")
            : String(localized: "Finish the current task before restarting OhMyShot, or install when you quit.")
        panel.show(title: title, detail: detail, buttons: [
            .init(action: .onQuit, title: String(localized: "Install on Quit")),
            .init(action: .relaunch, title: String(localized: "Install and Relaunch"), isEnabled: ready),
        ], close: .onQuit, focus: focus) { [weak self] action in
            guard let self else { return }
            self.stopWaitingForIdle()
            if action == .relaunch {
                guard self.canPresent() else { return self.showRestart(focus: false, reply: reply) }
                self.panel.dismiss()
                reply(.install)
            } else {
                self.postponed = true
                self.onActivity(String(localized: "OhMyShot \(self.version) will be installed when you quit."))
                self.panel.dismiss()
                reply(.dismiss)
            }
        }
    }

    private func waitForIdle(_ resume: @escaping () -> Void) {
        stopWaitingForIdle()
        waitingForIdle = resume
        idleCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.waitingForIdle != nil else { return }
                self.presentIfPossible()
            }
        }
    }

    private func stopWaitingForIdle() {
        idleCheck?.cancel()
        idleCheck = nil
        waitingForIdle = nil
    }

    func showUpdateInFocus() {
        if offer != nil { presentOffer() }
        if waitingForIdle != nil { presentIfPossible() }
        if panel.isVisible { panel.bringForward() }
        else { standard.showUpdateInFocus() }
    }

    func showUpdateReleaseNotes(with data: SPUDownloadData) {
        standard.showUpdateReleaseNotes(with: data)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        stopWaitingForIdle()
        panel.dismiss()
        // Sparkle waits for this acknowledgement before completing the failed cycle.
        if willRetry(error as NSError) { acknowledgement() }
        else { standard.showUpdaterError(error, acknowledgement: acknowledgement) }
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication retry: @escaping () -> Void) {
        panel.dismiss()
        standard.showInstallingUpdate(withApplicationTerminated: terminated, retryTerminatingApplication: retry)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func dismissUpdateInstallation() {
        stopWaitingForIdle()
        panel.dismiss()
        offer = nil
        nativeSession = false
        if !postponed { onActivity(nil) }
        postponed = false
        standard.dismissUpdateInstallation()
    }
}
