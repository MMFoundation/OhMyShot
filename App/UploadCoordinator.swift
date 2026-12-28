import AppKit
import Foundation
import Observation
import OMSCore
import OMSDesign
import OMSUI
import OSLog
import SwiftUI
import Synchronization

/// Shared by captures made under the same settings. Keep invalidation observable
/// across a change immediately followed by a change back to the original value.
final class CaptureUploadGeneration: Sendable {
    let destination: UploadDestination
    nonisolated let invalidated = Mutex(false)
    init(_ destination: UploadDestination) { self.destination = destination }
}

/// Uploads captures to the destinations the user set up, and says how it went: on the capture's card while
/// it is on screen, by the pointer in the Copied reading when it is not, and aloud for VoiceOver.
///
/// Preparation and transfer belong to the capture: closing its card or History leaves them running.
@MainActor
@Observable
final class UploadCoordinator {
    let destinations: UploadDestinationStore
    let center: UploadCenter
    /// Every finished upload, for Copy Link later, Settings' list, and deleting from the storage.
    let records: UploadRecordStore
    var sourceVersion: @MainActor (UUID) -> UploadSourceVersion {
        get { records.sourceVersion }
        set {
            records.sourceVersion = newValue
            center.sourceVersion = newValue
        }
    }
    private let uploader: Uploader
    private let settings: SettingsStore
    private let quickAccess: QuickAccessController
    @ObservationIgnored private var screenshotGenerations: [Bool: CaptureUploadGeneration] = [:]
    @ObservationIgnored var presentNotice: (_ text: String, _ announcement: String) -> Void = { [hud = CopiedHUD()] text, announcement in
        hud.show(text, near: NSEvent.mouseLocation, announcement: announcement)
    }
    private let failureNotice = UploadFailureHUD()
    private typealias Prepare = @MainActor () async throws -> URL
    /// A retry is a fresh user decision. Bind it to the original input and
    /// destination without making it depend on automatic-upload preferences.
    private struct PreparationFailure {
        let destination: UploadDestination
        let prepare: Prepare
        let message: String
        let version: UploadSourceVersion
        let sourceIsCurrent: @MainActor () -> Bool

        func matches(_ current: UploadSourceVersion) -> Bool {
            version.matches(current) && sourceIsCurrent()
        }
    }
    private enum Attempt {
        case preparing(UUID, Task<Void, Never>)
        case preparationFailed(PreparationFailure)
        case transferring
        case cancellingTransfer

        var isRunning: Bool {
            if case .preparationFailed = self { false } else { true }
        }
    }
    private var attempts: [UUID: Attempt] = [:]
    private var stopping: Task<Void, Never>?
    /// A headless failed upload currently held open in `failureNotice`, so Retry can still read its file before
    /// retention releases it.
    private var pendingFailedCaptureID: UUID?
    /// Uploads being deleted from their storage, so a second request waits for the first.
    private var deleting: Set<UUID> = []
    /// Asks before a file is removed from its storage; scripted checks answer for themselves.
    var confirmDeletion: @MainActor (_ title: String, _ message: String, _ button: String, _ destructive: Bool) -> Bool = UploadCoordinator.askToDelete
    /// Whether a capture's link went to the clipboard, for the card's wording and its Copy Link.
    private var linkCopied: Set<UUID> = []
    /// A late reply must not take the clipboard back from a later request or a subsequent copy.
    @ObservationIgnored private var pendingCopy: (capture: UUID, changeCount: Int)?

    /// Where ordinary copies go. Scripted operations never replace this board.
    var pasteboard: NSPasteboard = .general
    /// Brings a capture's card back, so a failure that nobody saw can be retried from it. Returns whether a card
    /// could be restored.
    var restoreCard: ((UUID) -> Bool)?
    /// Whether Settings give a capture a card, which is what a failure that nobody saw comes back to. Set by the
    /// composition root, which knows whether the capture is a screenshot or a recording.
    var showsCard: ((UUID) -> Bool)?
    private var cardOverrides: [UUID: Bool] = [:]

    func setCardVisibility(_ visible: Bool, for id: UUID) {
        cardOverrides[id] = visible
    }

    func canRetry(_ id: UUID) -> Bool {
        if case .preparationFailed(let failure)? = attempts[id] {
            return failure.matches(sourceVersion(id)) && matchesCurrentDestination(failure.destination)
        }
        return center.canRetry(captureID: id)
    }
    #if DEBUG
    @ObservationIgnored private let debugUploads = DebugUploadChecks()
    #endif
    /// An upload ended (done, failed, or cancelled): its capture may be let go if nothing else holds it.
    var ended: ((UUID, Outcome) -> Void)?

    enum Outcome {
        case finished
        case failed
        case cancelled
    }

    /// Said where an upload was asked for and nothing can receive it.
    static var noDestinationMessage: String {
        String(localized: "Set up a destination in Settings › Uploads & Sharing.")
    }

    convenience init(settings: SettingsStore, quickAccess: QuickAccessController, records: UploadRecordStore = .standard()) {
        let secrets = KeychainSecretStore()
        self.init(settings: settings, quickAccess: quickAccess, records: records,
                  destinations: UploadDestinationStore(secrets: secrets), uploader: Uploader(secrets: secrets))
    }

    init(settings: SettingsStore, quickAccess: QuickAccessController, records: UploadRecordStore,
         destinations: UploadDestinationStore, uploader: Uploader) {
        self.settings = settings
        self.quickAccess = quickAccess
        self.records = records
        self.destinations = destinations
        self.uploader = uploader
        center = UploadCenter(store: destinations, uploader: uploader)
        center.onChange = { [weak self] id, status, destinationName in
            self?.transferChanged(id, status, destinationName: destinationName)
        }
    }

    // MARK: Starting

    /// Bind the default destination before conversion or a Save panel can yield.
    /// A deliberate Upload remains independent of the automatic preference.
    func screenshotAuthorization(automatic: Bool) -> @MainActor () -> Bool {
        guard !automatic || settings.uploadAfterCapture, let destination = destinations.defaultDestination else {
            return { false }
        }
        let generation: CaptureUploadGeneration
        if let current = screenshotGenerations[automatic], current.destination == destination,
           !current.invalidated.withLock({ $0 }) {
            generation = current
        } else {
            generation = CaptureUploadGeneration(destination)
            withObservationTracking {
                if automatic { _ = settings.uploadAfterCapture }
                _ = destinations.defaultDestination
            } onChange: { [weak generation] in
                generation?.invalidated.withLock { $0 = true }
            }
            screenshotGenerations[automatic] = generation
        }
        return { [weak self] in
            guard let self, !generation.invalidated.withLock({ $0 }) else { return false }
            return (!automatic || settings.uploadAfterCapture) && destinations.defaultDestination == generation.destination
        }
    }

    /// Whether there is anywhere to upload to: a default destination is set up.
    var canUpload: Bool {
        destinations.defaultDestination != nil
    }

    /// Uploads a capture's file.
    /// - Parameter destinationID: nil for the default destination.
    /// - Returns: false when there was nothing to upload to, or the capture is already uploading.
    @discardableResult
    func upload(
        captureID: UUID, fileURL: URL, destinationID: UUID? = nil, clipboardVersion: Int? = nil,
        whileAuthorized: @escaping @MainActor () -> Bool = { true }
    ) -> Bool {
        guard whileAuthorized(), let destination = accept(captureID, destinationID, clipboardVersion) else { return false }
        let started = startTransfer(captureID, fileURL, destination, version: sourceVersion(captureID),
                                    sourceIsCurrent: { true }, whileAuthorized: whileAuthorized)
        #if DEBUG
        if !started { debugUploads.changed(captureID, nil) }
        #endif
        if started { showUploading(for: captureID) }
        return started
    }

    @discardableResult
    func upload(
        captureID: UUID, destinationID: UUID? = nil, clipboardVersion: Int? = nil,
        sourceIsCurrent: @escaping @MainActor () -> Bool = { true },
        whileAuthorized: @escaping @MainActor () -> Bool = { true },
        prepare: @escaping @MainActor () async throws -> URL
    ) -> Bool {
        guard sourceIsCurrent(), whileAuthorized() else { return false }
        guard let destination = accept(captureID, destinationID, clipboardVersion) else { return false }
        let version = sourceVersion(captureID)
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            let result: Result<URL, any Error>
            do {
                try Task.checkCancellation()
                let file = try await prepare()
                try Task.checkCancellation()
                result = .success(file)
            } catch {
                result = .failure(Task.isCancelled ? CancellationError() : error)
            }
            guard let self, case .preparing(let current, _)? = self.attempts[captureID], current == token else { return }
            guard version.matches(sourceVersion(captureID)), sourceIsCurrent() else { return refuseChangedSource(captureID) }
            guard whileAuthorized() else {
                return refuse(captureID, message: String(localized: "The capture or upload settings changed. Review them before uploading again."))
            }
            switch result {
            case .success(let file):
                guard matchesCurrentDestination(destination),
                      startTransfer(captureID, file, destination, version: version,
                                    sourceIsCurrent: sourceIsCurrent, whileAuthorized: whileAuthorized) else {
                    refuseChangedDestination(captureID)
                    return
                }
            case .failure(let error) where error is CancellationError:
                attempts[captureID] = nil
                changed(captureID, nil, destinationName: destination.name)
            case .failure(let error):
                let message = error.localizedDescription
                attempts[captureID] = .preparationFailed(.init(
                    destination: destination, prepare: prepare, message: message, version: version, sourceIsCurrent: sourceIsCurrent
                ))
                changed(captureID, .failed(message: message), destinationName: destination.name)
            }
        }
        attempts[captureID] = .preparing(token, task)
        changed(captureID, .uploading(fraction: 0), destinationName: destination.name)
        showUploading(for: captureID)
        return true
    }

    private func accept(_ captureID: UUID, _ destinationID: UUID?, _ clipboardVersion: Int?) -> UploadDestination? {
        guard stopping == nil, !isUploading(captureID) else { return nil }
        guard sourceVersion(captureID) != .unavailable else {
            tell(Self.unavailableMessage)
            return nil
        }
        guard let destination = destinationID.flatMap(destinations.destination(id:)) ?? (destinationID == nil ? destinations.defaultDestination : nil) else {
            if canUpload { tell(Self.destinationChangedMessage) }
            else { tellNoDestination() }
            return nil
        }
        clearFailureNotice(for: captureID)
        center.forget(captureID: captureID)
        prepareLinkCopy(for: captureID, ifUnchangedSince: clipboardVersion)
        return destination
    }

    private func matchesCurrentDestination(_ original: UploadDestination) -> Bool {
        guard let current = destinations.destination(id: original.id) else { return false }
        return current.hasSameUploadSettings(as: original)
    }

    private func startTransfer(
        _ captureID: UUID, _ fileURL: URL, _ destination: UploadDestination, version: UploadSourceVersion,
        sourceIsCurrent: @escaping @MainActor () -> Bool, whileAuthorized: @escaping @MainActor () -> Bool
    ) -> Bool {
        let sourceFile = records.sourceFile(captureID)
        // History's revision can stay the same when a file is replaced in
        // Finder. Direct transfers need the same safeguard as converted images.
        let current: @MainActor () -> Bool = { [records] in
            sourceIsCurrent() && (sourceFile == nil || sourceFile == records.sourceFile(captureID))
        }
        return center.start(
            captureID: captureID, fileURL: fileURL, originalName: fileURL.lastPathComponent,
            destinationID: destination.id, sourceIsCurrent: current, whileAuthorized: whileAuthorized
        ) { [weak self] result, destination in
            self?.finished(captureID, result, destination, version: version, sourceFile: sourceFile)
        }
    }

    private func showUploading(for captureID: UUID) {
        if !quickAccess.hasVisibleCard(for: captureID) { tell(String(localized: "Uploading…")) }
    }

    func isUploading(_ captureID: UUID) -> Bool {
        attempts[captureID]?.isRunning == true || center.isUploading(captureID)
    }

    private func clearFailureNotice(for captureID: UUID) {
        if pendingFailedCaptureID == captureID {
            pendingFailedCaptureID = nil
            failureNotice.hide(notifyDismiss: false)
        }
    }

    func retry(captureID: UUID) {
        guard stopping == nil, !isUploading(captureID) else { return }
        if case .preparationFailed(let failure)? = attempts[captureID] {
            guard failure.matches(sourceVersion(captureID)) else { return refuseChangedSource(captureID) }
            guard matchesCurrentDestination(failure.destination) else { return refuseChangedDestination(captureID) }
            upload(captureID: captureID, destinationID: failure.destination.id,
                   sourceIsCurrent: failure.sourceIsCurrent, prepare: failure.prepare)
            return
        }
        guard center.isCurrent(captureID) else { return refuseChangedSource(captureID) }
        guard case .failed? = center.status(for: captureID) else { return }
        clearFailureNotice(for: captureID)
        prepareLinkCopy(for: captureID)
        guard center.retry(captureID: captureID) else { return refuseChangedDestination(captureID) }
        showUploading(for: captureID)
    }

    private static var destinationChangedMessage: String {
        String(localized: "That destination was removed or changed. Choose Upload again to pick another.")
    }

    private static var unavailableMessage: String {
        String(localized: "Finish editing before uploading the current version.")
    }

    private func refuseChangedSource(_ captureID: UUID) {
        refuse(captureID, message: String(localized: "The capture changed. Upload the current version instead."))
    }

    private func refuseChangedDestination(_ captureID: UUID) {
        refuse(captureID, message: Self.destinationChangedMessage)
    }

    private func refuse(_ captureID: UUID, message: String) {
        clearFailureNotice(for: captureID)
        attempts[captureID] = nil
        center.forget(captureID: captureID)
        quickAccess.setUpload(nil, for: captureID)
        tell(message)
        #if DEBUG
        debugUploads.changed(captureID, .failed(message: message))
        #endif
        ended?(captureID, .failed)
    }

    func cancel(captureID: UUID) {
        switch attempts[captureID] {
        case .preparing(_, let task)?:
            task.cancel()
        case .preparationFailed(let failure)?:
            attempts[captureID] = nil
            changed(captureID, nil, destinationName: failure.destination.name)
        case .transferring?:
            attempts[captureID] = .cancellingTransfer
            center.cancel(captureID: captureID)
        case .cancellingTransfer?: break
        case nil:
            center.cancel(captureID: captureID)
        }
    }

    /// Cancels every upload and waits for the transfers to stop, so nothing is half sent when the app quits.
    func cancelAll(then done: @escaping () -> Void) -> Bool {
        if let stopping {
            Task { await stopping.value; done() }
            return true
        }
        let running = runningIDs
        guard !running.isEmpty else {
            failureNotice.hide(notifyDismiss: true)
            return false
        }
        let preparations = attempts.values.compactMap { attempt -> Task<Void, Never>? in
            if case .preparing(_, let task) = attempt { task } else { nil }
        }
        stopping = Task {
            await center.cancelAll()
            for task in preparations { await task.value }
            stopping = nil
            done()
        }
        for id in running { cancel(captureID: id) }
        failureNotice.hide(notifyDismiss: true)
        return true
    }

    private var runningIDs: Set<UUID> {
        center.uploadingIDs.union(attempts.compactMap { $0.value.isRunning ? $0.key : nil })
    }

    var uploadingIDs: Set<UUID> {
        guard let pendingFailedCaptureID else { return runningIDs }
        return runningIDs.union([pendingFailedCaptureID])
    }

    // MARK: Links

    /// Only the record store knows about deleted and expired links.
    /// Whether a capture has a link to copy. With no destination set up the capture interface offers nothing
    /// about uploads, links of earlier uploads included; Settings › Sharing still lists them.
    func hasLink(_ captureID: UUID) -> Bool {
        !destinations.destinations.isEmpty && records.link(for: captureID) != nil
    }

    /// An earlier version was uploaded, but its link is never offered for this picture.
    func offersCurrentVersion(_ id: UUID) -> Bool {
        guard records.latest(for: id) != nil, sourceVersion(id).isVersioned else { return false }
        return records.link(for: id) == nil
    }

    /// History has actually removed the file, so a failed transfer can no longer be retried.
    func captureRemoved(_ id: UUID) {
        cardOverrides[id] = nil
        guard !isUploading(id) else { return }
        clearFailureNotice(for: id)
        attempts[id] = nil
        center.forget(captureID: id)
        linkCopied.remove(id)
        if pendingCopy?.capture == id { pendingCopy = nil }
        records.sourceDidChange()
    }

    /// Discard stale failures and badges as soon as an edit commits. An in-flight upload can still be
    /// cancelled; its completion records the earlier version without offering the link.
    func captureChanged(_ id: UUID) {
        records.sourceDidChange()
        guard !isUploading(id) else { return }
        if case .preparationFailed(let failure)? = attempts[id] {
            guard !failure.matches(sourceVersion(id)) else { return }
            attempts[id] = nil
        } else if center.isCurrent(id) { return }
        center.forget(captureID: id)
        if pendingFailedCaptureID == id {
            clearFailureNotice(for: id)
            ended?(id, .failed)
        }
        linkCopied.remove(id)
        quickAccess.setUpload(nil, for: id)
    }

    /// Copy Link on a card: the link of the capture's last upload, copied and said so.
    func copyLink(captureID: UUID, to board: NSPasteboard? = nil) {
        guard let link = records.link(for: captureID), Self.write(link, to: board ?? pasteboard) else { return }
        if cardState(captureID)?.holdsCard == true {
            // The link belongs to an earlier successful upload. The current transfer still needs Cancel or Retry.
            presentNotice(String(localized: "Link copied"), String(localized: "Link copied."))
            return
        }
        linkCopied.insert(captureID)
        quickAccess.setUpload(.finished(linkCopied: true), for: captureID)
        confirm(String(localized: "Link copied"), for: captureID, announcement: String(localized: "Link copied."))
    }

    // MARK: Records

    /// Copy Link in Settings' list.
    func copyLink(of record: UploadRecord) {
        guard records.record(id: record.id) == record, !record.isExpired(), Self.write(record.link, to: pasteboard) else { return }
        VoiceOver.announce(String(localized: "Link copied."))
    }

    func open(_ record: UploadRecord) {
        NSWorkspace.shared.open(record.link)
    }

    func forget(_ record: UploadRecord) {
        records.forget(id: record.id)
        refreshCard(record)
    }

    func forgetAllRecords() {
        let captures = Set(records.records.compactMap(\.captureID))
        records.forgetAll()
        for id in captures { refreshCard(for: id) }
    }

    // MARK: Deleting

    private enum DeletionTarget {
        case request(UploadDestination)
        case openAddress(URL)
        case refused(String)
    }

    /// The newest of a capture's uploads that has a way to be deleted, or a storage key from before storage locations were
    /// recorded. One whose answer had no deletion credential is passed over, so an older upload can still be deleted.
    private func deletionRecord(for captureID: UUID) -> UploadRecord? {
        let version = sourceVersion(captureID)
        return records.records.first {
            $0.captureID == captureID && version.matches($0.sourceVersion) && ($0.remoteKey != nil || $0.removal != nil)
        }
    }

    private func deletionTarget(for record: UploadRecord) -> DeletionTarget {
        guard records.record(id: record.id) == record else {
            return .refused(String(localized: "This upload is no longer in the list."))
        }
        if record.remoteKey != nil { return signedRequestTarget(for: record) }
        if record.deletionCredential != nil { return customRequestTarget(for: record) }
        guard let address = record.deletionURL else {
            return .refused(String(localized: "This upload has no deletion link. Delete the file directly from the original storage."))
        }
        return openAddressTarget(address)
    }

    /// A signed request (S3, WebDAV), sent with the destination the file went to while it still points at that storage.
    private func signedRequestTarget(for record: UploadRecord) -> DeletionTarget {
        guard let identity = record.storageIdentity else {
            return .refused(String(localized: "This older upload didn’t record its storage location. Delete the file directly from the original storage."))
        }
        guard let destination = destinations.destination(id: record.destinationID) else {
            return .refused(String(localized: "That destination was removed, so the file can’t be deleted from here."))
        }
        guard identity == destination.storageIdentity else {
            return .refused(String(localized: "This destination now points to different storage. No file was deleted."))
        }
        return .request(destination)
    }

    /// A custom server's own deletion request, which its destination has to still send, to the server that gave the
    /// upload its credential. Where it can't be sent, the deletion link is opened instead, if there is one.
    private func customRequestTarget(for record: UploadRecord) -> DeletionTarget {
        let reason: String
        if let destination = destinations.destination(id: record.destinationID) {
            do {
                _ = try destination.deletionAddress(for: record)
                return .request(destination)
            } catch {
                reason = error.localizedDescription
            }
        } else {
            reason = String(localized: "That destination was removed, so the file can’t be deleted from here.")
        }
        return record.deletionURL.map(openAddressTarget) ?? .refused(reason)
    }

    private func openAddressTarget(_ address: URL) -> DeletionTarget {
        guard let parts = URLComponents(url: address, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else {
            return .refused(String(localized: "The saved deletion link isn’t a valid web address. No link was opened."))
        }
        return .openAddress(address)
    }

    /// Whether a capture's newest upload can be removed from its storage, and the card or History should offer
    /// it: a request (signed, or a custom server's own) needs its destination, a deletion address does not.
    func canDeleteFromStorage(_ captureID: UUID) -> Bool {
        guard !destinations.destinations.isEmpty, let record = deletionRecord(for: captureID) else { return false }
        return canDelete(record)
    }

    func canDelete(_ record: UploadRecord) -> Bool {
        if deleting.contains(record.id) { return false }
        if case .refused = deletionTarget(for: record) { return false }
        return true
    }

    func deleteFromStorage(captureID: UUID) {
        guard let record = deletionRecord(for: captureID) else {
            tell(String(localized: "This upload is no longer in the list."))
            return
        }
        deleteFromStorage(record)
    }

    /// Asks, then removes the file from its storage: with a request (signed, or a custom server's own), or by opening
    /// the address the server gave. The record is forgotten once the file is gone.
    func deleteFromStorage(_ record: UploadRecord) {
        guard deleting.insert(record.id).inserted else { return }
        let asked: Bool
        switch deletionTarget(for: record) {
        case .refused(let reason):
            deleting.remove(record.id)
            showDeletionFailure(reason, for: record)
            return
        case .openAddress:
            asked = confirmDeletion(
                String(localized: "Open the deletion link for “\(record.fileName)”?"),
                String(localized: "\(record.destinationName) gave an address that deletes the file when it’s opened. It opens in your browser, and the upload is taken off this list."),
                String(localized: "Open Link"), false
            )
        case .request(let destination):
            asked = confirmDeletion(
                String(localized: "Delete “\(record.fileName)” from \(destination.name)?"),
                String(localized: "The file is removed from the storage, and its link stops working. This can’t be undone."),
                String(localized: "Delete"), true
            )
        }
        guard asked else {
            deleting.remove(record.id)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await deleteConfirmed(record)
        }
    }

    private func deleteConfirmed(_ record: UploadRecord) async {
        defer { deleting.remove(record.id) }
        switch deletionTarget(for: record) {
        case .refused(let reason):
            showDeletionFailure(reason, for: record)
        case .openAddress(let address):
            openDeletionAddress(address, for: record)
        case .request(let destination):
            await deleteRemoteRecord(record, from: destination)
        }
    }

    private func deleteRemoteRecord(_ record: UploadRecord, from destination: UploadDestination) async {
        do {
            try await uploader.delete(record, from: destination)
            records.forgetDeleted(record).forEach(refreshCard)
            tell(String(localized: "Deleted from storage"))
            Log.upload.notice("Deleted an upload from \(destination.kindName, privacy: .public)")
        } catch {
            Log.upload.error("Delete failed")
            showDeletionFailure(error.localizedDescription, for: record)
        }
    }

    private func openDeletionAddress(_ address: URL, for record: UploadRecord) {
        guard NSWorkspace.shared.open(address) else {
            showDeletionFailure(String(localized: "The deletion link couldn’t be opened. The upload is still in the list."), for: record)
            return
        }
        records.forget(id: record.id)
        refreshCard(record)
    }

    private func showDeletionFailure(_ reason: String, for record: UploadRecord) {
        VoiceOver.announce(String(localized: "Couldn’t delete. \(reason)"))
        NSSound.beep()
        failureNotice.show(
            title: String(localized: "Couldn’t delete from \(record.destinationName)"),
            message: reason,
            corner: settings.quickAccessCorner,
            avoiding: quickAccess.cardsFrame,
            retryTitle: nil,
            onRetry: nil,
            onDismiss: nil
        )
    }

    /// A removed or forgotten upload leaves nothing for its card to claim: the link it offered is gone with it.
    private func refreshCard(_ record: UploadRecord) {
        guard let id = record.captureID else { return }
        refreshCard(for: id)
    }

    private func refreshCard(for id: UUID) {
        if !isUploading(id), records.link(for: id) == nil, case .finished? = center.status(for: id) {
            center.forget(captureID: id)
        }
        linkCopied.remove(id)
        quickAccess.setUpload(cardState(id), for: id)
    }

    /// The reading by the pointer, and aloud.
    private func tell(_ message: String) {
        presentNotice(message.count > 90 ? String(message.prefix(89)) + "…" : message, message)
    }

    private static func askToDelete(title: String, message: String, button: String, destructive: Bool) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        if destructive {
            // A removal that can’t be undone is not what Return does: Cancel is the default, and the removal is
            // the red button beside it.
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: button).hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// What a card shows of a capture's upload now.
    func cardState(_ captureID: UUID) -> CardUpload? {
        switch attempts[captureID] {
        case .preparing?: .uploading(fraction: 0)
        case .preparationFailed(let failure)?: failure.matches(sourceVersion(captureID)) ? .failed(message: failure.message) : nil
        default: center.status(for: captureID).map { cardUpload($0, for: captureID) }
        }
    }

    // MARK: Events

    private func finished(
        _ captureID: UUID, _ result: UploadResult, _ destination: UploadDestination,
        version: UploadSourceVersion, sourceFile: RegularFileStamp?
    ) {
        // Keep a late remote success removable in Recent Uploads. Never let
        // its link attach to a different capture, including after relaunch.
        let current = center.isCurrent(captureID)
        let record = UploadRecord(captureID: captureID, date: .now, fileName: result.fileName, destination: destination,
                                  result: result, sourceVersion: current ? version : .unavailable, sourceFile: sourceFile)
        records.add(record)
        if case .cancellingTransfer? = attempts[captureID] { return }
        clearFailureNotice(for: captureID)
        guard current, records.isCurrent(record) else {
            linkCopied.remove(captureID)
            quickAccess.setUpload(nil, for: captureID)
            tell(String(localized: "An earlier version was uploaded. Its link is in Recent Uploads."))
            return
        }
        let copies = settings.copyLinkAfterUpload && !record.isExpired() && copyIfUnchanged(result.link, for: captureID)
        if copies {
            linkCopied.insert(captureID)
        } else {
            linkCopied.remove(captureID)
        }
        quickAccess.setUpload(.finished(linkCopied: copies), for: captureID)
        let message = copies ? String(localized: "Link copied") : String(localized: "Uploaded")
        confirm(message, for: captureID, announcement: copies
            ? String(localized: "Uploaded to \(destination.name). Link copied.")
            : String(localized: "Uploaded to \(destination.name)."))
        Log.upload.notice("Upload to \(destination.kindName, privacy: .public) done, link \(copies ? "copied" : "kept", privacy: .public)")
    }

    private func transferChanged(_ captureID: UUID, _ status: UploadStatus?, destinationName: String) {
        switch (attempts[captureID], status) {
        case (.cancellingTransfer?, .uploading?):
            return
        case (.cancellingTransfer?, _):
            attempts[captureID] = nil
            center.forget(captureID: captureID)
            changed(captureID, nil, destinationName: destinationName)
            return
        case (.transferring?, .uploading?):
            break
        case (_, .uploading?):
            attempts[captureID] = .transferring
        default:
            attempts[captureID] = nil
        }
        changed(captureID, status, destinationName: destinationName)
    }

    private func changed(_ captureID: UUID, _ status: UploadStatus?, destinationName: String) {
        #if DEBUG
        debugUploads.changed(captureID, status)
        #endif
        guard let status else {
            reportCancellation(captureID)
            return
        }
        if case .finished = status {
            // The card was already told by `finished`, which knows whether the link was copied.
            ended?(captureID, .finished)
            return
        }
        quickAccess.setUpload(cardUpload(status, for: captureID), for: captureID)
        if case .failed(let message) = status {
            reportFailure(captureID: captureID, destinationName: destinationName, message: message)
        }
    }

    private func reportCancellation(_ captureID: UUID) {
        clearFailureNotice(for: captureID)
        quickAccess.setUpload(nil, for: captureID)
        ended?(captureID, .cancelled)
    }

    private func reportFailure(captureID: UUID, destinationName: String, message: String) {
        Log.upload.error("Upload to \(destinationName, privacy: .private) failed")
        VoiceOver.announce(String(localized: "Upload failed. \(message)"))
        if quickAccess.hasVisibleCard(for: captureID) {
            NSSound.beep()
            ended?(captureID, .failed)
        } else if (cardOverrides[captureID] ?? showsCard?(captureID) ?? settings.showQuickAccess), revealRetryCard(for: captureID) {
            // Nobody saw it: the card comes back with the failure and Retry.
            ended?(captureID, .failed)
        } else {
            // A hidden card or one that cannot be restored: show a non-activating notice
            // with enough time to read and an interactive Retry button before releasing the capture file.
            presentHeadlessFailure(captureID: captureID, destinationName: destinationName, message: message)
        }
    }

    private func revealRetryCard(for captureID: UUID) -> Bool {
        if quickAccess.item(captureID) != nil {
            return quickAccess.selectOverflowItem(captureID) && quickAccess.hasVisibleCard(for: captureID)
        }
        return restoreCard?(captureID) == true
    }

    private func presentHeadlessFailure(captureID: UUID, destinationName: String, message: String) {
        if let previous = pendingFailedCaptureID, previous != captureID {
            pendingFailedCaptureID = nil
            ended?(previous, .failed)
        }
        pendingFailedCaptureID = captureID
        NSSound.beep()
        failureNotice.show(
            title: String(localized: "Upload to \(destinationName) failed"),
            message: message,
            corner: settings.quickAccessCorner,
            avoiding: quickAccess.cardsFrame,
            retryTitle: String(localized: "Retry"),
            onRetry: { [weak self] in
                self?.retry(captureID: captureID)
            },
            onDismiss: { [weak self] in
                guard let self, self.pendingFailedCaptureID == captureID else { return }
                self.pendingFailedCaptureID = nil
                self.ended?(captureID, .failed)
            }
        )
    }

    private func cardUpload(_ status: UploadStatus, for captureID: UUID) -> CardUpload {
        switch status {
        case .uploading(let fraction): .uploading(fraction: fraction)
        case .finished: .finished(linkCopied: linkCopied.contains(captureID))
        case .failed(let message): .failed(message: message)
        }
    }

    // MARK: Saying so

    /// The confirmation: on the card when there is one, else the Copied reading by the pointer.
    private func confirm(_ text: String, for captureID: UUID, announcement: String) {
        if !quickAccess.hasVisibleCard(for: captureID) {
            presentNotice(text, announcement)
        } else {
            VoiceOver.announce(announcement)
        }
    }

    func tellNoDestination() {
        Log.upload.notice("Upload asked for, with no destination set up")
        tell(Self.noDestinationMessage)
    }

    private func prepareLinkCopy(for captureID: UUID, ifUnchangedSince expected: Int? = nil) {
        #if DEBUG
        if debugUploads.begin(captureID) { return }
        #endif
        let change = pasteboard.changeCount
        guard expected == nil || expected == change else { return }
        pendingCopy = settings.copyLinkAfterUpload ? (captureID, change) : nil
    }

    private func copyIfUnchanged(_ link: URL, for captureID: UUID) -> Bool {
        #if DEBUG
        if let copied = debugUploads.copyIfUnchanged(link, for: captureID) { return copied }
        #endif
        return pendingCopy?.capture == captureID && pendingCopy?.changeCount == pasteboard.changeCount
            && Self.write(link, to: pasteboard)
    }

    static func write(_ link: URL, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(link.absoluteString, forType: .string)
    }
}

/// Non-activating floating notice for upload and remote-delete failures when no Quick Access card is visible.
/// Follows `DESIGN.md` floating card tokens (12 pt continuous corners, floating card shadow, orange status symbol),
/// stays readable for 8 seconds (20 seconds with VoiceOver), pauses dismissal on hover, and offers one-click Retry.
private final class UploadFailureHUD {
    private var panel: UploadFailurePanel?
    private var dismissal: Task<Void, Never>?
    private var windowLease: ActiveResources.Lease?
    private var onDismiss: (() -> Void)?
    private var hovered = false

    private static let margin: CGFloat = Theme.Shadow.radius * 2 + Theme.Shadow.drop
    private static let displayDuration: TimeInterval = 8
    private static let voiceOverDuration: TimeInterval = 20

    func show(
        title: String,
        message: String,
        corner: QuickAccessCorner,
        avoiding cardsFrame: CGRect?,
        retryTitle: String?,
        onRetry: (() -> Void)?,
        onDismiss: (() -> Void)?
    ) {
        dismissal?.cancel()
        dismissal = nil
        let previousDismiss = self.onDismiss
        self.onDismiss = nil
        previousDismiss?()

        self.onDismiss = onDismiss
        hovered = false

        let panel = self.panel ?? UploadFailurePanel()
        self.panel = panel
        let card = UploadFailureCard(
            title: title,
            message: message,
            retryTitle: retryTitle,
            margin: Self.margin,
            onRetry: onRetry.map { retry in
                { [weak self] in
                    self?.hide(notifyDismiss: false)
                    retry()
                }
            },
            onClose: { [weak self] in self?.hide(notifyDismiss: true) },
            onHover: { [weak self] inside in self?.setHovered(inside) }
        )
        let hosting = NSHostingView(rootView: card)
        let size = hosting.fittingSize
        panel.contentView = hosting

        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let cardSize = CGSize(width: max(1, size.width - Self.margin * 2), height: max(1, size.height - Self.margin * 2))
        let edgePad: CGFloat = 6
        let cornerInset: CGFloat = 26
        let rawX = corner.slidesFromLeft ? visible.minX + cornerInset : visible.maxX - cornerInset - cardSize.width
        let minX = visible.minX + edgePad
        let maxX = max(minX, visible.maxX - edgePad - cardSize.width)
        let x = min(max(rawX, minX), maxX)

        var rawY = corner.isTop ? visible.maxY - cornerInset - cardSize.height : visible.minY + cornerInset
        if let cardsFrame, visible.intersects(cardsFrame) {
            if corner.isTop {
                if cardsFrame.minY - 12 - cardSize.height >= visible.minY + edgePad {
                    rawY = min(rawY, cardsFrame.minY - 12 - cardSize.height)
                }
            } else if cardsFrame.maxY + 12 + cardSize.height <= visible.maxY - edgePad {
                rawY = max(rawY, cardsFrame.maxY + 12)
            }
        }
        let minY = visible.minY + edgePad
        let maxY = max(minY, visible.maxY - edgePad - cardSize.height)
        let y = min(max(rawY, minY), maxY)

        let frame = CGRect(origin: CGPoint(x: x - Self.margin, y: y - Self.margin), size: size)
        panel.setFrame(frame.integral, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if windowLease == nil { windowLease = ActiveResources.shared.acquire(.window) }
        scheduleDismissal()
    }

    func hide(notifyDismiss: Bool) {
        dismissal?.cancel()
        dismissal = nil
        hovered = false
        let dismissCallback = onDismiss
        onDismiss = nil
        panel?.orderOut(nil)
        panel = nil
        windowLease?.end()
        windowLease = nil
        if notifyDismiss { dismissCallback?() }
    }

    private func setHovered(_ inside: Bool) {
        guard hovered != inside else { return }
        hovered = inside
        if inside {
            dismissal?.cancel()
            dismissal = nil
            if let panel {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    panel.animator().alphaValue = 1
                }
            }
        } else {
            scheduleDismissal()
        }
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        let delay = NSWorkspace.shared.isVoiceOverEnabled ? Self.voiceOverDuration : Self.displayDuration
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.hovered else { return }
            self.fadeOut()
        }
    }

    private func fadeOut() {
        guard let panel else { return }
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }
        dismissal = Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            guard !Task.isCancelled else { return }
            self?.hide(notifyDismiss: true)
        }
    }
}

private final class UploadFailurePanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

private struct UploadFailureCard: View {
    let title: String
    let message: String
    let retryTitle: String?
    let margin: CGFloat
    let onRetry: (() -> Void)?
    let onClose: () -> Void
    let onHover: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let retryTitle, let onRetry {
                    Button(action: onRetry) {
                        Text(verbatim: retryTitle)
                    }
                    .controlSize(.small)
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background {
            shape.fill(Color(cgColor: Theme.Material.cardFill(dark: colorScheme == .dark)))
                .shadow(color: .black.opacity(Double(Theme.Shadow.opacity)), radius: Theme.Shadow.radius, y: Theme.Shadow.drop)
        }
        .overlay {
            shape.strokeBorder(
                Color(cgColor: Theme.Material.edge(dark: colorScheme == .dark, contrast: contrast == .increased)),
                lineWidth: Theme.Material.edgeWidth(contrast: contrast == .increased)
            )
        }
        .onHover(perform: onHover)
        .padding(margin)
    }
}
