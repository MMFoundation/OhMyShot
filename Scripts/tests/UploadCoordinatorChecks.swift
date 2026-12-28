import AppKit
import Foundation
import OMSCapture
import OMSCore
import OMSUI
import Synchronization
@testable import OhMyShot

/// The only successful transfers in this check terminate in the process.
private final class PracticeTransport: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[String]>([])
    static let replaceBeforeReply = Mutex<URL?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let host = url.host(), request.httpMethod == "PUT",
              ["store.invalid", "alternate.invalid"].contains(host) else {
            return client!.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
        }
        Self.requests.withLock { $0.append(host) }
        if let file = Self.replaceBeforeReply.withLock({ location in
            defer { location = nil }
            return location
        }) {
            do { try Data("A different capture".utf8).write(to: file, options: .atomic) }
            catch { return client!.urlProtocol(self, didFailWithError: error) }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Runs the real preparation and retry paths. The injected transport fails the check on any network request.
@main @MainActor
struct UploadCoordinatorChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let name = "UploadChecks-\(UUID())"
        let board = NSPasteboard(name: .init(name))
        let defaults = UserDefaults(suiteName: name)!
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let settings = SettingsStore(defaults: defaults)
        let secrets = InMemorySecretStore()
        let destinations = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let destination = UploadDestination(
            name: "Fixture", fileNaming: .original,
            configuration: .s3(S3Settings(endpoint: URL(string: "https://store.invalid")!, bucket: "demo",
                                           publicBaseURL: URL(string: "https://cdn.invalid/")!))
        )
        try destinations.save(destination, secrets: [SecretField.s3AccessKeyID: "a", SecretField.s3SecretAccessKey: "b"])
        let cards = QuickAccessController(actions: .init(
            copy: { _ in false }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in }, pin: { _ in false },
            moveToTrash: { _ in }, closed: { _ in }
        ))
        let records = UploadRecordStore(fileURL: nil)
        let uploads = UploadCoordinator(
            settings: settings, quickAccess: cards, records: records, destinations: destinations,
            uploader: Uploader(secrets: secrets, sessionConfiguration: { preconditionFailure("Unexpected network request") })
        )
        uploads.pasteboard = board
        uploads.showsCard = { _ in false }
        var retriedCards = 0
        uploads.restoreCard = { _ in retriedCards += 1; return true }
        var notices: [(String, String)] = []
        uploads.presentNotice = { notices.append(($0, $1)) }
        var other = destination
        other.id = UUID()
        other.name = "Alternate"
        other.configuration = .s3(S3Settings(endpoint: URL(string: "https://alternate.invalid")!, bucket: "demo",
                                              publicBaseURL: URL(string: "https://alternate-cdn.invalid/")!))
        try destinations.save(other, secrets: [SecretField.s3AccessKeyID: "c", SecretField.s3SecretAccessKey: "d"])
        settings.uploadAfterCapture = true
        let automatic = uploads.screenshotAuthorization(automatic: true)
        let explicit = uploads.screenshotAuthorization(automatic: false)
        precondition(automatic() && explicit())
        settings.uploadAfterCapture = false
        settings.uploadAfterCapture = true
        precondition(!automatic() && explicit())
        let restored = uploads.screenshotAuthorization(automatic: true)
        destinations.setDefault(id: other.id)
        destinations.setDefault(id: destination.id)
        precondition(!restored() && !explicit())
        // A change while preparing pixels must also fail immediately before the
        // network handoff. A new explicit Upload can still be requested later.
        for changeDestination in [true, false] {
            let blocked = UUID()
            var reportedFailure = false
            uploads.ended = { id, outcome in reportedFailure = id == blocked && outcome == .failed }
            let valid = uploads.screenshotAuthorization(automatic: true)
            let requested = uploads.upload(captureID: blocked, whileAuthorized: valid) {
                if changeDestination { destinations.setDefault(id: other.id) }
                else { settings.uploadAfterCapture = false }
                return URL.temporaryDirectory.appending(path: "forbidden.png")
            }
            precondition(requested)
            let deadline = ContinuousClock.now + .seconds(5)
            while uploads.isUploading(blocked), ContinuousClock.now < deadline { await Task.yield() }
            precondition(reportedFailure && !valid() && !uploads.canRetry(blocked) && !uploads.isUploading(blocked))
            precondition(uploads.screenshotAuthorization(automatic: false)())
            settings.uploadAfterCapture = true
            destinations.setDefault(id: destination.id)
        }
        uploads.ended = nil
        try await checkPractice(settings: settings, destinations: destinations, secrets: secrets,
                                alternate: other.id, cards: cards, board: board)
        destinations.remove(id: other.id)
        print("Destination and automatic preference changes revoked pending screenshots before any transfer.")
        let id = UUID(), revision = UUID(), link = URL(string: "https://cdn.invalid/old")!
        uploads.sourceVersion = { _ in .recording(revision) }
        records.add(UploadRecord(
            captureID: id, date: Date(), fileName: "clip.mov", destination: destination,
            result: UploadResult(link: link, fileName: "clip.mov"), sourceVersion: .recording(revision)
        ))
        // This preset explicitly showed a card despite a global hidden-card preference.
        uploads.setCardVisibility(true, for: id)
        var attempts = 0
        let started = uploads.upload(captureID: id, destinationID: destination.id) {
            attempts += 1
            throw CocoaError(.fileReadCorruptFile)
        }
        precondition(started)
        func checkCopy() {
            let before = uploads.cardState(id), count = notices.count
            precondition(before?.holdsCard == true)
            uploads.copyLink(captureID: id)
            precondition(board.string(forType: .string) == link.absoluteString)
            precondition(uploads.cardState(id) == before && notices.count == count + 1)
        }
        checkCopy()
        func waitForFailure() async {
            let deadline = ContinuousClock.now + .seconds(5)
            while uploads.isUploading(id), ContinuousClock.now < deadline { await Task.yield() }
            guard case .failed? = uploads.cardState(id) else { preconditionFailure("Missing retry after preparation failure") }
        }
        await waitForFailure()
        checkCopy()
        uploads.retry(captureID: id)
        await waitForFailure()
        precondition(attempts == 2 && retriedCards == 2 && uploads.canRetry(id))
        // The bucket can remain the same while the folder becomes public.
        var changed = destination
        guard case .s3(var storage) = changed.configuration else { preconditionFailure("Expected S3 fixture") }
        storage.keyPrefix = "other/public"
        changed.configuration = .s3(storage)
        try destinations.save(changed)
        precondition(!uploads.canRetry(id))
        try destinations.save(destination)
        precondition(uploads.canRetry(id))
        destinations.remove(id: destination.id)
        precondition(!uploads.canRetry(id))
        uploads.captureRemoved(id)
        precondition(uploads.cardState(id) == nil)
        uploads.retry(captureID: id)
        precondition(!uploads.isUploading(id) && attempts == 2)
        print("Copy Link preserves active and failed uploads. Removing the source releases Retry.")
    }

    private static func checkPractice(
        settings: SettingsStore, destinations: UploadDestinationStore, secrets: InMemorySecretStore,
        alternate: UUID, cards: QuickAccessController, board: NSPasteboard
    ) async throws {
        let directory = URL.temporaryDirectory.appending(path: "Guide-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = HistoryStore(directory: directory)
        settings.copyAfterCapture = false
        settings.showQuickAccess = false
        settings.saveAfterCapture = false
        settings.playSounds = false
        settings.uploadAfterCapture = true
        settings.copyLinkAfterUpload = true
        let uploads = UploadCoordinator(
            settings: settings, quickAccess: cards, records: UploadRecordStore(fileURL: nil), destinations: destinations,
            uploader: Uploader(secrets: secrets, sessionConfiguration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [PracticeTransport.self]
                return config
            })
        )
        uploads.pasteboard = board
        uploads.presentNotice = { _, _ in }
        uploads.sourceVersion = { id in
            history.item(id: id).map { .screenshot($0.effectiveContentRevision) } ?? .unavailable
        }
        uploads.records.sourceFile = { id in
            history.item(id: id).flatMap { RegularFileStamp(history.fileURL(for: $0)) }
        }
        let displays = DisplayTopology(), capturer = ScreenCapturer(content: ShareableContentCache())
        let files = ScreenshotFiles(settings: settings, history: history)
        files.pasteboard = board
        files.uploadStarted = { uploads.isUploading($0) }
        let captures = CaptureCoordinator(
            settings: settings, displays: displays, capturer: capturer,
            overlay: OverlayController(topology: displays, capturer: capturer), history: history, files: files
        )
        let original = destinations.defaultDestinationID
        let before = board.changeCount
        var handoffs = 0, shown = 0, completed = 0
        var sentOutput: ScreenshotOutput?
        var visibility: [Bool] = []
        files.willUploadCapture = { id, visible in
            visibility.append(visible)
            uploads.setCardVisibility(visible, for: id)
        }
        captures.authorizeUpload = uploads.screenshotAuthorization(automatic:)
        captures.uploadKept = { entry, request in
            handoffs += 1
            sentOutput = request.output
            let started = uploads.upload(captureID: entry.id, clipboardVersion: request.clipboardVersion,
                                         whileAuthorized: request.whileAuthorized) { history.fileURL(for: entry) }
            precondition(started)
        }
        uploads.ended = { _, outcome in precondition(outcome == .finished); completed += 1 }
        let image = DebugPanelDemo.image()!
        let cancelled = CaptureFollowUp(origin: .practice, done: { precondition($0 == nil) })
        cancelled.finish(nil)
        let request = CaptureFollowUp(origin: .practice, deliverCard: { _, _ in shown += 1 })
        let practice = await captures.deliverDemo(image, displayID: 1, followUp: request)!
        precondition(shown == 1 && handoffs == 0 && completed == 0 && board.changeCount == before)
        precondition(PracticeTransport.requests.withLock { $0.isEmpty })
        func wait(for count: Int) async {
            let deadline = ContinuousClock.now + .seconds(8)
            while completed < count, ContinuousClock.now < deadline { await Task.yield() }
            precondition(completed == count)
        }
        let manual = uploads.upload(captureID: practice.id, fileURL: history.fileURL(for: practice), destinationID: alternate)
        precondition(manual)
        await wait(for: 1)
        precondition(PracticeTransport.requests.withLock { $0 == ["alternate.invalid"] })
        precondition(board.string(forType: .string)?.hasPrefix("https://alternate-cdn.invalid/") == true)
        _ = await captures.deliverDemo(image, displayID: 1)
        await wait(for: 2)
        precondition(PracticeTransport.requests.withLock { $0 == ["alternate.invalid", "store.invalid"] })
        precondition(handoffs == 1 && destinations.defaultDestinationID == original && settings.uploadAfterCapture)
        precondition(board.string(forType: .string)?.hasPrefix("https://cdn.invalid/") == true)
        print("Practice made zero requests. Explicit upload went to B once. A new capture went to A once. Both links verified separately.")

        settings.addsWatermark = true
        settings.watermarkText = "Internal"
        let originalOutput = files.output
        let delayed = CaptureFollowUp(kept: { _ in
            settings.addsWatermark = false
            settings.showQuickAccess = true
            board.clearContents()
            precondition(board.setString("Newer text", forType: .string))
        })
        _ = await captures.deliverDemo(image, displayID: 1, followUp: delayed)
        await wait(for: 3)
        precondition(sentOutput == originalOutput && originalOutput.watermark != nil)
        precondition(board.string(forType: .string) == "Newer text" && visibility == [false, false])

        // In-place Upload can wait for a window composite before deliver() runs.
        // A changed default or file must not redirect this command.
        settings.showQuickAccess = false
        let originalRequest = captures.acceptingScreenshot(.init(action: .upload))
        settings.copyLinkAfterUpload = false
        let plan = CaptureDeliveryPlan.resolve(
            .init(followUp: originalRequest, copiesToClipboard: true, copy: .always, savesCopy: false, showsCard: true),
            settings: settings, defaultProfile: files.defaultProfile
        )
        precondition(plan.uploads && !plan.copies, "Turning off link copying must not substitute the image mid-capture")
        settings.copyLinkAfterUpload = true
        destinations.setDefault(id: alternate)
        _ = await captures.deliverDemo(image, displayID: 1, followUp: originalRequest)
        destinations.setDefault(id: original!)
        // Self-Timer reserves the destination at countdown start. Only the
        // clipboard belongs to the later moment when the timer fires.
        let timer = captures.bindingCapturePreferences(.init(action: .upload))
        precondition(timer.intent?.clipboardVersion == nil)
        destinations.setDefault(id: alternate)
        let fired = captures.acceptingScreenshot(timer)
        precondition(fired.intent?.clipboardVersion == board.changeCount)
        _ = await captures.deliverDemo(image, displayID: 1, followUp: fired)
        destinations.setDefault(id: original!)
        // A preset inherits the target chosen before opening the picker.
        // Pressing Upload inside it is a new, explicit choice.
        var options = ResolvedCaptureOptions(settings: settings)
        options.explicitlyUploads = true
        let picker = captures.overlayContext(copiesToClipboard: false, followUp: .init(options: options))
        destinations.setDefault(id: alternate)
        let inherited = captures.acceptingScreenshot(picker.followUp.doing(.screenshot(nil)))
        let chosen = captures.acceptingScreenshot(picker.followUp.doing(.screenshot(.upload)))
        precondition(inherited.intent?.authorize() == false && chosen.intent?.authorize() == true)
        _ = await captures.deliverDemo(image, displayID: 1, followUp: inherited)
        destinations.setDefault(id: original!)
        let replaced = CaptureFollowUp(kept: { entry in
            try! Data("Different file".utf8).write(to: history.fileURL(for: entry), options: .atomic)
        })
        _ = await captures.deliverDemo(image, displayID: 1, followUp: replaced)
        precondition(handoffs == 2 && completed == 3 && board.string(forType: .string) == "Newer text")
        precondition(PracticeTransport.requests.withLock { $0 == ["alternate.invalid", "store.invalid", "store.invalid"] })
        print("Delayed uploads preserved clipboard text, the chosen watermark and card visibility. Changed files and destinations stayed local.")

        // The receiver replies successfully after Finder replaces the file
        // without updating History. The older remote object can be deleted,
        // but the replacement must not inherit an Uploaded badge or link.
        uploads.ended = { _, _ in completed += 1 }
        let file = history.fileURL(for: practice)
        let stamp = RegularFileStamp(file)
        PracticeTransport.replaceBeforeReply.withLock { $0 = file }
        let accepted = uploads.upload(captureID: practice.id, fileURL: file)
        precondition(accepted)
        await wait(for: 4)
        precondition(stamp != nil && RegularFileStamp(file) != stamp)
        let late = uploads.records.latest(for: practice.id)
        precondition(late?.sourceFile == stamp && late?.removal == .request)
        precondition(!uploads.hasLink(practice.id) && uploads.offersCurrentVersion(practice.id))
        precondition(uploads.cardState(practice.id) == nil && late?.sourceVersion == .unavailable)
        uploads.copyLink(captureID: practice.id)
        precondition(board.string(forType: .string) == "Newer text")
        print("A replacement during transfer kept the old object removable and left the new capture and clipboard untouched.")
    }
}
