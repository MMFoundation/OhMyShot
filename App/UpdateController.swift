import AppKit
import CFNetwork
import Foundation
import OMSCore
import OMSUI
import OSLog
import Sparkle

/// Signed Sparkle updates through the website, with a direct GitHub fallback.
/// Discovery stays visible until the installed build catches up, including after dismissal or restart.
@MainActor
final class UpdateController: NSObject {
    let status = UpdateStatus()

    private let driver = UpdateUserDriver()
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
    private let history: UpdateHistory
    private var approvedDownload: UpdateArchive?
    private var checksEnabled = true
    private var activity: NSBackgroundActivityScheduler?
    var canPresentReminder: () -> Bool = { true }
    private var releaseWindow: ReleaseNotesWindowController?
    private var usingFallback = false
    private var userInitiated = false
    private var fallbackTask: Task<Void, Never>?
    private static let seenBuildKey = "updates.seenBuild"
    private var canCheckObservation: NSKeyValueObservation?
    /// The feed a debug hook points the updater at, in place of the build's.
    private let feedOverride: URL?
    /// Never put a found version in front of the person, for debug runs: the menu says so instead.
    private let alwaysGentle: Bool

    /// About every six hours; a look sooner than most of that since the last one is skipped, as after a relaunch.
    private static let interval: TimeInterval = 6 * 60 * 60

    /// The build's updater, or nil when it has no feed (debug builds).
    static func make() -> UpdateController? {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, URL(string: feed)?.scheme == "https"
        else { return nil }
        return UpdateController(feedOverride: nil, alwaysGentle: false)
    }

    init(feedOverride: URL?, alwaysGentle: Bool) {
        self.feedOverride = feedOverride
        self.alwaysGentle = alwaysGentle
        history = UpdateHistory(defaults: feedOverride == nil ? .standard : nil)
        super.init()
        driver.canPresent = { [weak self] in self?.canPresentReminder() == true }
        driver.shouldOffer = { [weak self] item in self?.shouldOffer(item) == true }
        driver.onReminded = { [weak self] item in
            self?.history.remindTomorrow(version: item.displayVersionString, build: item.versionString)
        }
        driver.onUserDownload = { [weak self] item in
            self?.userInitiated = true
            self?.approvedDownload = UpdateArchive(item)
        }
        driver.canResume = { [weak self] item in
            guard let self, self.usingFallback, let approval = self.approvedDownload else { return false }
            return UpdateArchive(item) == approval
        }
        driver.willRetry = { [weak self] error in self?.shouldRetry(error) == true }
        driver.onActivity = { [weak self] message in self?.status.activity = message }
        status.checkNow = { [weak self] in self?.checkNow() }
        status.waiting = history.restore(installedBuild: currentBuild)
    }

    /// Starts the updater, without looking yet. Returns false, and logs why, when Sparkle finds the setup wrong.
    @discardableResult
    func start() -> Bool {
        do {
            try updater.start()
        } catch {
            Log.updates.error("updates.start failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        status.lastCheck = updater.lastUpdateCheckDate
        // Sparkle changes it on the main thread.
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.status.canCheck = updater.canCheckForUpdates }
        }
        Log.updates.notice("updates.start feed \(self.updater.feedURL?.absoluteString ?? "none", privacy: .public), last check \(self.updater.lastUpdateCheckDate?.description ?? "never", privacy: .public)")
        return true
    }

    /// Looks by itself about every six hours while `on`, through the system's background activity scheduler.
    func setChecksAutomatically(_ on: Bool) {
        checksEnabled = on
        if !on { driver.discardPendingOffer() }
        if on, activity == nil {
            let activity = NSBackgroundActivityScheduler(identifier: (Bundle.main.bundleIdentifier ?? "ohmyshot") + ".update-check")
            activity.repeats = true
            activity.interval = Self.interval
            activity.tolerance = Self.interval / 6
            activity.qualityOfService = .utility
            activity.schedule { [weak self] completion in
                Task { @MainActor in
                    self?.checkInBackground(skippingRecent: true)
                    completion(.finished)
                }
            }
            self.activity = activity
            checkInBackground(skippingRecent: true)
        } else if !on, let activity {
            activity.invalidate()
            self.activity = nil
        }
    }

    /// The person asked: Sparkle's windows say what it found, or bring back the version waiting in the menu.
    func checkNow() {
        guard updater.canCheckForUpdates else { return }
        if updater.sessionInProgress {
            // Sparkle will focus the existing offer or transfer. Keep its transport and consent intact.
            updater.checkForUpdates()
            return
        }
        fallbackTask?.cancel()
        fallbackTask = nil
        userInitiated = true
        usingFallback = false
        approvedDownload = nil
        updater.checkForUpdates()
    }

    /// A look of the app's own: nothing shows unless a newer version is found. `skippingRecent` leaves it when the
    /// last look, by whoever, was less than most of six hours ago.
    func checkInBackground(skippingRecent: Bool) {
        if skippingRecent, let last = updater.lastUpdateCheckDate, Date.now.timeIntervalSince(last) < Self.interval * 0.75 {
            Log.updates.notice("updates.background skipped: looked \(Int(Date.now.timeIntervalSince(last)), privacy: .public) s ago")
            return
        }
        guard !updater.sessionInProgress else {
            presentReminderIfNeeded()
            Log.updates.notice("updates.background skipped: a session is in progress")
            return
        }
        fallbackTask?.cancel()
        fallbackTask = nil
        usingFallback = false
        approvedDownload = nil
        userInitiated = false
        Log.updates.notice("updates.background checking")
        requestBackgroundCheck()
    }

    private func requestBackgroundCheck() {
        // The debug probe intentionally has no interactive session.
        if alwaysGentle { updater.checkForUpdateInformation() }
        else { updater.checkForUpdatesInBackground() }
    }

    private var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    var isShowingReleaseNotes: Bool { releaseWindow != nil }

    func showReleaseNotes(preview: Bool = false) {
        if let existing = releaseWindow, !preview {
            existing.present()
            return
        }
        releaseWindow?.close()
        makeReleaseNotesWindow(preview: preview).present()
    }

    #if DEBUG
    /// The preview's window behind the desktop picture in the appearance asked for, for a scripted capture.
    func renderReleaseNotes(dark: Bool) -> NSWindow? {
        releaseWindow?.close()
        let controller = makeReleaseNotesWindow(preview: true)
        controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.showBehindWallpaper()
        return controller.window
    }

    func closeReleaseNotes(_ expected: NSWindow) {
        guard let controller = releaseWindow, controller.window === expected else { return }
        releaseWindow = nil
        controller.close()
    }
    #endif

    private func makeReleaseNotesWindow(preview: Bool) -> ReleaseNotesWindowController {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let history = Self.bundledReleases(through: version, preview: preview)
        let current = history.first ?? ReleaseNotes.Edition(
            version: version, markdown: String(localized: "This update includes improvements and fixes.")
        )
        let controller = ReleaseNotesWindowController(
            release: current, previous: Array(history.dropFirst()), banner: NSImage(named: "ReleaseBanner")
        )
        controller.onClose = MemoryRelief.unlinkOnClose(controller) { [weak self] closing in
            if self?.releaseWindow === closing { self?.releaseWindow = nil }
        }
        releaseWindow = controller
        return controller
    }

    static func bundledReleases(through version: String, preview: Bool = false) -> [ReleaseNotes.Edition] {
        let changelog = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let localized = Bundle.main.preferredLocalizations.first
            .flatMap { Bundle.main.url(forResource: "ReleaseNotes-" + $0, withExtension: "md") }
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let history = ReleaseNotes.history(localized: localized, fallback: changelog, through: version)
        if preview, let notes = ReleaseNotes.localizedSection(localized, fallback: changelog, version: "Unreleased") {
            return [.init(version: "Unreleased", markdown: notes)] + history
        }
        return history
    }

    /// What's New, once for each newer build. The build is marked seen before the window opens, so a launch that ends
    /// as it opens doesn't open it again at the next.
    func showReleaseNotesAfterUpdate(onboardingPending: Bool = false) {
        guard feedOverride == nil, !onboardingPending else { return }
        let previous = UserDefaults.standard.string(forKey: Self.seenBuildKey)
        UserDefaults.standard.set(currentBuild, forKey: Self.seenBuildKey)
        if ReleaseNotes.shouldShow(previousBuild: previous, currentBuild: currentBuild) {
            showReleaseNotes()
        }
    }

    /// Only a validated, live offer can display a download button. A cached version
    /// is a menu hint until a new Sparkle session has revalidated the feed.
    func presentReminderIfNeeded(preview: Bool = false) {
        #if DEBUG
        if preview {
            if let version = status.waiting {
                driver.showPreview(version: version, notes: Self.bundledReleases(through: version).first?.markdown)
            }
            return
        }
        #endif
        driver.presentIfPossible()
    }

    private func shouldOffer(_ item: SUAppcastItem) -> Bool {
        guard checksEnabled, !alwaysGentle, status.waiting == item.displayVersionString else { return false }
        return history.isDue(version: item.displayVersionString, build: item.versionString)
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard feedOverride == nil, !usingFallback, let url = request.url,
              let mirror = UpdateTransport.mirroredDownload(url) else { return }
        request.url = mirror
    }

    /// The title for the menu bar menu's entry: a waiting version by name.
    var menuTitle: String {
        if let activity = status.activity {
            activity
        } else if let waiting = status.waiting {
            String(localized: "Update to Version \(waiting)…")
        } else {
            String(localized: "Check for Updates…")
        }
    }
}

extension UpdateController: SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? {
        feedOverride?.absoluteString ?? (usingFallback ? UpdateTransport.fallbackFeed : UpdateTransport.feed).absoluteString
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        status.lastCheck = updater.lastUpdateCheckDate
        let skipped = history.isSkipped(version: item.displayVersionString, build: item.versionString)
        if userInitiated || !skipped {
            status.waiting = item.displayVersionString
            if !skipped { history.remember(version: item.displayVersionString, build: item.versionString) }
        }
        Log.updates.notice("updates.found \(item.displayVersionString, privacy: .public) (\(item.versionString, privacy: .public))")
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        switch choice {
        case .skip:
            history.skip(version: updateItem.displayVersionString, build: updateItem.versionString)
            if status.waiting == updateItem.displayVersionString {
                status.waiting = nil
            }
        case .dismiss:
            // A manual check may reveal a previously skipped version.
            if history.isSkipped(version: updateItem.displayVersionString, build: updateItem.versionString) {
                status.waiting = nil
            }
        case .install:
            break
        @unknown default:
            break
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        status.lastCheck = updater.lastUpdateCheckDate
        if fallbackTask == nil {
            status.waiting = nil
            status.activity = nil
            history.clear()
        }
        Log.updates.notice("updates.none newer")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        status.lastCheck = updater.lastUpdateCheckDate
        if let error = error as NSError?, error.domain != SUSparkleErrorDomain || error.code != Int(SUError.noUpdateError.rawValue) {
            if shouldRetry(error) {
                usingFallback = true
                fallbackTask = Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self, !Task.isCancelled else { return }
                    self.fallbackTask = nil
                    guard !self.updater.sessionInProgress else { return }
                    if self.userInitiated { self.updater.checkForUpdates() }
                    else if self.checksEnabled { self.requestBackgroundCheck() }
                }
            }
            Log.updates.error("updates.cycle ended: \(error.domain, privacy: .public) \(error.code, privacy: .public) \(error.localizedDescription, privacy: .public)")
        }
    }

    private func shouldRetry(_ error: NSError) -> Bool {
        guard feedOverride == nil, !usingFallback, !Self.shouldStopRetrying(error) else { return false }
        if Self.isURLTransportError(error) { return true }
        return error.domain == SUSparkleErrorDomain
            && [SUError.appcastError, .downloadError].contains { Int($0.rawValue) == error.code }
    }

    private static func isURLTransportError(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain || error.domain == (kCFErrorDomainCFNetwork as String)
    }

    /// Sparkle can wrap a cancellation, loss of connectivity, or validation failure in a transport error.
    private static func shouldStopRetrying(_ error: NSError) -> Bool {
        let offlineCodes: Set<Int> = [
            URLError.cancelled.rawValue,
            URLError.notConnectedToInternet.rawValue,
            URLError.networkConnectionLost.rawValue,
            URLError.dataNotAllowed.rawValue,
            URLError.internationalRoamingOff.rawValue,
        ]
        var current: NSError? = error
        var depth = 0
        while let err = current, depth < 5 {
            if isURLTransportError(err), offlineCodes.contains(err.code) { return true }
            if err.domain == SUSparkleErrorDomain,
               [SUError.signatureError, .validationError].contains(where: { Int($0.rawValue) == err.code }) { return true }
            current = err.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}
