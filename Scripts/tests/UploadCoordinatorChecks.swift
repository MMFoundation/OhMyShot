import AppKit
import Foundation
import OMSCore
import OMSUI
@testable import OhMyShot

/// Runs the real preparation and retry paths. No preparation returns a file or opens a connection.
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
        uploads.showsCard = { _ in true }
        uploads.restoreCard = { _ in true }
        var notices: [(String, String)] = []
        uploads.presentNotice = { notices.append(($0, $1)) }
        let id = UUID(), revision = UUID(), link = URL(string: "https://cdn.invalid/old")!
        uploads.sourceVersion = { _ in .recording(revision) }
        records.add(UploadRecord(
            captureID: id, date: Date(), fileName: "clip.mov", destination: destination,
            result: UploadResult(link: link, fileName: "clip.mov"), sourceVersion: .recording(revision)
        ))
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
        precondition(attempts == 2)
        uploads.captureRemoved(id)
        precondition(uploads.cardState(id) == nil)
        uploads.retry(captureID: id)
        precondition(!uploads.isUploading(id) && attempts == 2)
        print("Copy Link preserves active and failed uploads. Removing the source releases Retry.")
    }
}
