import Foundation
import Synchronization
import Testing
@testable import OMSCore

@MainActor
struct UploadCenterTests {
    private struct Rig {
        let center: UploadCenter
        let store: UploadDestinationStore
        let resources: ActiveResources
        let file: URL
        let host: String
        let cleanup: () -> Void
    }

    private func rig(host: String, fileName: String = "shot.png") throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OMSCenterTests-\(UUID().uuidString)")
        let (defaults, suite) = try makeIsolatedDefaults()
        let file = directory.appending(path: fileName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try Data((0..<2048).map { UInt8($0 % 251) }).write(to: file) }
        catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let uploader = Uploader(secrets: secrets, resources: resources, sessionConfiguration: StubURLProtocol.configuration, temporaryDirectory: directory)
        return Rig(
            center: UploadCenter(store: store, uploader: uploader), store: store, resources: resources, file: file, host: host,
            cleanup: { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        )
    }

    private func addDestination(_ rig: Rig, name: String = "Home", public base: String = "https://img.example.com/") throws -> UploadDestination {
        let destination = UploadDestination(name: name, fileNaming: .original, configuration: .s3(S3Settings(
            endpoint: URL(string: "https://\(rig.host)")!, bucket: "bk", publicBaseURL: URL(string: base)
        )))
        try rig.store.save(destination, secrets: [SecretField.s3AccessKeyID: "a", SecretField.s3SecretAccessKey: "b"])
        return destination
    }

    @Test func aFinishedUploadHandsTheLinkToTheClosureGivenWithItAndKeepsItForTheCard() async throws {
        let rig = try rig(host: "center-a.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID()
        var delivered: [URL] = []
        var seen: [UploadStatus?] = []
        rig.center.onChange = { _, status, _ in seen.append(status) }
        #expect(rig.center.start(captureID: id, fileURL: rig.file, originalName: "My shot.png") { result, _ in delivered.append(result.link) })
        #expect(rig.center.isUploading(id))
        #expect(rig.center.uploadingIDs == [id])

        // The job's own state is final a moment before the observer settles it and runs the closure.
        try await requireEventually { !delivered.isEmpty }
        let directory = try #require(delivered.first?.deletingLastPathComponent().lastPathComponent)
        #expect(UUID(uuidString: directory) != nil)
        #expect(delivered == [URL(string: "https://img.example.com/\(directory)/My%20shot.png")!])
        #expect(rig.center.link(for: id) == delivered.first)
        #expect(seen.first == .uploading(fraction: 0))
        #expect(seen.last == delivered.first.map { .finished(link: $0) })
        #expect(rig.center.isIdle)
        #expect(rig.resources.isIdle)

        rig.center.forget(captureID: id)
        #expect(rig.center.status(for: id) == nil)
    }

    @Test func aSecondUploadOfTheSameCaptureWhileOneRunsDoesNothing() async throws {
        let rig = try rig(host: "center-b.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID()
        #expect(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in })
        #expect(!rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in })
        try await requireEventually { rig.center.link(for: id) != nil }
    }

    @Test(arguments: [false, true])
    func authorizationIsRecheckedAfterTheSnapshotBeforeAnyRequest(tracked: Bool) async throws {
        let rig = try rig(host: "center-revoked-\(tracked).test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID(), directory = rig.file.deletingLastPathComponent().path()
        if tracked { rig.center.sourceVersion = { _ in .screenshot(id) } }
        var cancelled = false, checkedSnapshot = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        #expect(!rig.center.start(captureID: id, fileURL: rig.file, originalName: nil, whileAuthorized: { false }) { _, _ in
            Issue.record("Accepted a revoked request")
        })
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil, whileAuthorized: {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            checkedSnapshot = names.contains { $0.hasPrefix("OhMyShot-upload-") }
            return !checkedSnapshot
        }) { _, _ in Issue.record("Sent a revoked upload") })
        try await requireEventually { cancelled }
        #expect(checkedSnapshot)
        #expect(StubURLProtocol.requests(host: rig.host).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["shot.png"])
        #expect(rig.resources.isIdle && !rig.center.canRetry(captureID: id))
    }

    @Test(arguments: [false, true])
    func aFolderChangeBeforeHandoffStopsTheAttempt(retrying: Bool) async throws {
        let rig = try rig(host: "center-changed-folder-\(retrying).test")
        defer { rig.cleanup() }
        var destination = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (503, [:], "") }
        let id = UUID()
        var cancelled = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in
            Issue.record("Unexpected success")
        })
        if retrying {
            try await requireEventually { rig.center.canRetry(captureID: id) }
            try #require(rig.center.retry(captureID: id))
        }
        // The main actor has accepted this attempt but cannot yet have checked its snapshot.
        guard case .s3(var settings) = destination.configuration else { Issue.record("Expected S3"); return }
        settings.keyPrefix = "public"
        destination.configuration = .s3(settings)
        try rig.store.save(destination)
        try await requireEventually { cancelled }
        #expect(StubURLProtocol.requests(host: rig.host).count == (retrying ? 1 : 0))
        #expect(!rig.center.canRetry(captureID: id))
    }

    @Test(arguments: [false, true])
    func aCustomFolderCannotChangeUnderAnUploadOrItsRetry(retrying: Bool) async throws {
        let rig = try rig(host: "center-custom-folder-\(retrying).test")
        defer { rig.cleanup() }
        let url = "https://\(rig.host)/upload?folder="
        var destination = UploadDestination(name: "Personal", configuration: .customHTTP(.init(requestURL: url + "private")))
        try rig.store.save(destination)
        StubURLProtocol.install(host: rig.host) { _ in (503, [:], "") }
        let id = UUID()
        var cancelled = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in
            Issue.record("Unexpected custom transfer")
        })
        if retrying {
            try await requireEventually { rig.center.canRetry(captureID: id) }
            destination.name = "Renamed"
            try rig.store.save(destination)
            #expect(rig.center.canRetry(captureID: id))
        }
        destination.configuration = .customHTTP(.init(requestURL: url + "public"))
        try rig.store.save(destination)
        if !retrying { try await requireEventually { cancelled } }
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        #expect(StubURLProtocol.requests(host: rig.host).map(\.url.query) == (retrying ? ["folder=private"] : []))
    }

    @Test func aRevokedMultipartRequestIsDiscardedAfterPreparingItsForm() async throws {
        let rig = try rig(host: "center-custom-form.test")
        defer { rig.cleanup() }
        try rig.store.save(.init(name: "Form", configuration: .customHTTP(.init(requestURL: "https://\(rig.host)/upload"))))
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "https://images.test/file") }
        let directory = rig.file.deletingLastPathComponent().path()
        var cancelled = false, sawForm = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: UUID(), fileURL: rig.file, originalName: nil, whileAuthorized: {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            sawForm = files.contains { $0.hasSuffix(".multipart") }
            return !sawForm
        }) { _, _ in Issue.record("A revoked form was sent") })
        try await requireEventually { cancelled }
        #expect(sawForm)
        #expect(StubURLProtocol.requests(host: rig.host).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["shot.png"])
    }

    @Test func retryKeepsTheFileAndUploadSettingsButTakesFreshConsent() async throws {
        let rig = try rig(host: "center-retry-settings.test")
        defer { rig.cleanup() }
        let original = try addDestination(rig)
        let other = try addDestination(rig, name: "Other")
        #expect(!other.hasSameUploadSettings(as: original))
        StubURLProtocol.install(host: rig.host) { _ in (503, [:], "") }
        let id = UUID()
        @MainActor final class Consent { var automatic = true }
        let consent = Consent()
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil, whileAuthorized: { consent.automatic }) { _, _ in
            Issue.record("Unexpected success")
        })
        try await requireEventually { rig.center.canRetry(captureID: id) }
        consent.automatic = false
        rig.store.setDefault(id: other.id)
        var changed = original
        guard case .s3(var settings) = original.configuration else { Issue.record("Expected S3"); return }
        settings.acl = "public-read"
        changed.configuration = .s3(settings)
        try rig.store.save(changed)
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        changed = original
        changed.fileNaming = .random
        try rig.store.save(changed)
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        // A deliberate retry still uses the original destination when the default has changed.
        changed = original
        changed.name = "Renamed"
        try rig.store.save(changed)
        var failedDestination: String?
        rig.center.onChange = { _, status, name in if case .failed? = status { failedDestination = name } }
        try #require(rig.center.retry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        try await requireEventually { failedDestination == "Renamed" }
        #expect(StubURLProtocol.requests(host: rig.host).count == 2)
        try Data(repeating: 9, count: 2048).write(to: rig.file, options: .atomic)
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
    }

    @Test func replacingAnUntrackedConvertedFileBeforeSnapshotSendsNothing() async throws {
        let rig = try rig(host: "center-converted-replaced.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID()
        var cancelled = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in
            Issue.record("Sent a replacement file")
        })
        try Data(repeating: 7, count: 2048).write(to: rig.file, options: .atomic)
        try await requireEventually { cancelled }
        #expect(StubURLProtocol.requests(host: rig.host).isEmpty)
    }

    @Test func webDAVFolderChangesAlterUploadSettingsEvenAtTheSameStorageAddress() throws {
        var settings = WebDAVSettings(baseURL: URL(string: "https://dav.test/me")!, username: "me", keyPrefix: "private")
        let original = UploadDestination(name: "Server", configuration: .webDAV(settings))
        var renamed = original
        renamed.name = "Home"
        #expect(renamed.hasSameUploadSettings(as: original))
        settings.keyPrefix = "shared"
        renamed.configuration = .webDAV(settings)
        #expect(renamed.storageIdentity == original.storageIdentity)
        #expect(!renamed.hasSameUploadSettings(as: original))
    }

    @Test func changingTheDefaultDuringPreparationLeavesTheNamedAttemptAlone() async throws {
        let rig = try rig(host: "center-default-change.test")
        defer { rig.cleanup() }
        let original = try addDestination(rig)
        let other = try addDestination(rig, name: "Other")
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let automatic = UUID(), named = UUID()
        var cancelled = false, sentTo: UUID?
        rig.center.onChange = { id, status, _ in if id == automatic, status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: automatic, fileURL: rig.file, originalName: nil) { _, _ in
            Issue.record("Unexpected default upload")
        })
        try #require(rig.center.start(captureID: named, fileURL: rig.file, originalName: nil, destinationID: original.id) { _, target in
            sentTo = target.id
        })
        rig.store.setDefault(id: other.id)
        try await requireEventually { cancelled && sentTo == original.id }
        #expect(StubURLProtocol.requests(host: rig.host).count == 1)
    }

    @Test(arguments: [false, true])
    func aConvertedRetryRejectsAReplacedInputEvenWhenItsHistoryIDSurvives(afterRetryStarts: Bool) async throws {
        let rig = try rig(host: "center-replaced-input-\(afterRetryStarts).test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        StubURLProtocol.install(host: rig.host) { _ in (503, [:], "") }
        let id = UUID(), input = rig.file
        let converted = input.deletingLastPathComponent().appending(path: "export.jpg")
        let bytes = Data(repeating: 5, count: 1024)
        try bytes.write(to: converted)
        let stamp = try #require(RegularFileStamp(input))
        let sourceIsCurrent: @MainActor () -> Bool = { RegularFileStamp(input) == stamp }
        rig.center.sourceVersion = { _ in .screenshot(id) }
        var cancelled = false
        rig.center.onChange = { _, status, _ in if status == nil { cancelled = true } }
        try #require(rig.center.start(captureID: id, fileURL: converted, originalName: nil, sourceIsCurrent: sourceIsCurrent) { _, _ in
            Issue.record("Unexpected success")
        })
        try await requireEventually { rig.center.canRetry(captureID: id) }
        if afterRetryStarts { try #require(rig.center.retry(captureID: id)) }
        try Data(repeating: 7, count: 2048).write(to: input, options: .atomic)
        if afterRetryStarts { try await requireEventually { cancelled } }
        #expect(!rig.center.isCurrent(id))
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        #expect(rig.center.status(for: id) == nil)
        #expect(!rig.center.start(captureID: id, fileURL: converted, originalName: nil, sourceIsCurrent: sourceIsCurrent) { _, _ in
            Issue.record("Accepted a stale input")
        })
        #expect(StubURLProtocol.requests(host: rig.host).map(\.body) == [bytes])
    }

    @Test func aLateSuccessIsRecordedButHasNoLinkForAReplacedInput() async throws {
        let rig = try rig(host: "center-late-input.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let gate = UploadResponseGate()
        gate.install(host: rig.host)
        defer { gate.open() }
        let id = UUID(), input = rig.file
        let converted = input.deletingLastPathComponent().appending(path: "export.jpg")
        try Data(repeating: 2, count: 1024).write(to: converted)
        let stamp = try #require(RegularFileStamp(input))
        var recorded = 0, published = 0
        rig.center.onChange = { _, status, _ in if case .finished? = status { published += 1 } }
        try #require(rig.center.start(captureID: id, fileURL: converted, originalName: nil, sourceIsCurrent: {
            RegularFileStamp(input) == stamp
        }) { _, _ in recorded += 1 })
        try await requireEventually { gate.waitingCount == 1 }
        try Data(repeating: 9, count: 2048).write(to: input, options: .atomic)
        gate.open()
        try await requireEventually { recorded == 1 }
        #expect(published == 0 && !rig.center.isCurrent(id))
        #expect(rig.center.link(for: id) == nil && rig.center.status(for: id) == nil)
    }

    @Test(arguments: [false, true])
    func lateUploadIsRecordedWithoutPublishingItsLinkAfterRedaction(recording: Bool) async throws {
        let rig = try rig(host: "center-late-\(recording).test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let id = UUID()
        let before: UploadSourceVersion = recording ? .recording(UUID()) : .screenshot(UUID())
        let after: UploadSourceVersion = recording ? .recording(UUID()) : .screenshot(UUID())
        let records = UploadRecordStore(fileURL: nil)
        rig.center.sourceVersion = { _ in before }
        records.sourceVersion = { _ in before }
        let gate = UploadResponseGate()
        gate.install(host: rig.host)
        defer { gate.open() }
        let original = try Data(contentsOf: rig.file)
        var notices = [UploadStatus?]()
        rig.center.onChange = { _, status, _ in notices.append(status) }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { result, destination in
            records.add(UploadRecord(captureID: id, date: .now, fileName: result.fileName, destination: destination,
                                     result: result, sourceVersion: before))
        })
        try await requireEventually { gate.waitingCount == 1 }
        let duringTransfer = try FileManager.default.contentsOfDirectory(atPath: rig.file.deletingLastPathComponent().path())
        #expect(duringTransfer.filter { $0.hasPrefix("OhMyShot-upload-") }.count == 1)
        try Data(repeating: 42, count: original.count).write(to: rig.file, options: .atomic)
        rig.center.sourceVersion = { _ in after }
        records.sourceVersion = { _ in after }
        gate.open()
        try await requireEventually { !records.records.isEmpty }
        #expect(StubURLProtocol.requests(host: rig.host).first?.body == original)
        #expect(records.records.first?.sourceVersion == before)
        #expect(records.link(for: id) == nil)
        #expect(rig.center.status(for: id) == nil)
        #expect(!notices.contains { if case .finished? = $0 { true } else { false } })
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.file.deletingLastPathComponent().path()) == ["shot.png"])
    }

    @Test func webDAVUploadsTheRequestedMovieEvenIfHistoryReplacesItDuringMKCOL() async throws {
        let rig = try rig(host: "center-movie.test", fileName: "movie.mov")
        defer { rig.cleanup() }
        let destination = UploadDestination(name: "Home", fileNaming: .original, configuration: .webDAV(
            WebDAVSettings(baseURL: URL(string: "https://\(rig.host)/dav")!, username: "test")
        ))
        try rig.store.save(destination, secrets: [SecretField.webDAVPassword: "fixture"])
        let gate = UploadResponseGate { $0.method == "MKCOL" }
        defer { gate.open() }
        gate.install(host: rig.host) { _ in (201, [:], "") }
        let id = UUID(), before = UUID(), after = UUID()
        let original = try Data(contentsOf: rig.file)
        rig.center.sourceVersion = { _ in .recording(before) }
        var completed: UploadResult?
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { result, _ in
            completed = result
        })
        // PUT has not opened its body yet. Simulate reverting a redaction at the same History path.
        try await requireEventually { gate.waitingCount == 1 }
        try Data(repeating: 42, count: original.count).write(to: rig.file, options: .atomic)
        rig.center.sourceVersion = { _ in .recording(after) }
        gate.open()
        try await requireEventually { completed != nil }

        let requests = StubURLProtocol.requests(host: rig.host)
        try #require(requests.map(\.method) == ["MKCOL", "PUT"])
        #expect(requests[1].body == original)
        #expect(requests[1].url.lastPathComponent == "movie.mov")
        #expect(completed?.fileName == "movie.mov")
        #expect(rig.center.link(for: id) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.file.deletingLastPathComponent().path()) == ["movie.mov"])
    }

    @Test(arguments: [false, true], [false, true])
    func retryRejectsAnEditedCaptureOrAReplacedConvertedFile(changeVersion: Bool, recording: Bool) async throws {
        let rig = try rig(host: "center-changed-\(changeVersion)-\(recording).test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let id = UUID(), revision = UUID()
        rig.center.sourceVersion = { _ in recording ? .recording(revision) : .screenshot(revision) }
        StubURLProtocol.install(host: rig.host) { _ in (503, [:], "") }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in Issue.record("Unexpected link") })
        try await requireEventually { rig.center.canRetry(captureID: id) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.file.deletingLastPathComponent().path()) == ["shot.png"])
        if changeVersion {
            // A cached JPEG still exists at the same URL, but the history item has new marks.
            rig.center.sourceVersion = { _ in recording ? .recording(id) : .screenshot(id) }
        } else {
            try Data(repeating: 7, count: 2048).write(to: rig.file, options: .atomic)
        }
        #expect(!rig.center.canRetry(captureID: id))
        #expect(!rig.center.retry(captureID: id))
        #expect(StubURLProtocol.requests(host: rig.host).count == 1)
        rig.center.sourceVersion = { _ in .unavailable }
        #expect(!rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in Issue.record("Unexpected link") })
    }

    @Test func multipartRetryCanStillReadTheMovieAfterRemovingItsSnapshot() async throws {
        let rig = try rig(host: "center-multipart.test", fileName: "movie.mov")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let directory = rig.file.deletingLastPathComponent()
        let uploader = Uploader(secrets: rig.store.secrets, resources: rig.resources, sessionConfiguration: StubURLProtocol.configuration,
                                temporaryDirectory: directory, multipartThreshold: 1000, multipartPartSize: 1024)
        let center = UploadCenter(store: rig.store, uploader: uploader)
        let id = UUID(), revision = UUID()
        center.sourceVersion = { _ in .recording(revision) }
        let original = try Data(contentsOf: rig.file)
        let parts = Mutex(0)
        StubURLProtocol.install(host: rig.host) { request in
            if request.url.query() == "uploads=" { return (200, [:], "<UploadId>movie</UploadId>") }
            if request.method == "PUT" {
                if parts.withLock({ $0 += 1; return $0 }) == 1 { return (503, [:], "") }
                return (200, ["ETag": "part"], "")
            }
            return (200, [:], "")
        }
        try #require(center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in })
        try await requireEventually { center.canRetry(captureID: id) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path()) == ["movie.mov"])
        try #require(center.retry(captureID: id))
        try await requireEventually { center.link(for: id) != nil }
        let requests = StubURLProtocol.requests(host: rig.host)
        try #require(requests.map(\.method) == ["POST", "PUT", "DELETE", "POST", "PUT", "PUT", "POST"])
        #expect(requests[1].body == requests[4].body)
        #expect(requests[4].body + requests[5].body == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path()) == ["movie.mov"])
    }

    @Test(arguments: [false, true])
    func changingTheVersionBeforeTheSnapshotIsReadySendsNothing(recording: Bool) async throws {
        let rig = try rig(host: "center-snapshot-\(recording).test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let id = UUID()
        rig.center.sourceVersion = { _ in recording ? .recording(id) : .screenshot(id) }
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in Issue.record("Unexpected link") })
        rig.center.sourceVersion = { _ in .unavailable }
        try await requireEventually { rig.center.isIdle }
        #expect(StubURLProtocol.requests(host: rig.host).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.file.deletingLastPathComponent().path()) == ["shot.png"])
    }

    @Test func aTransferThatFailsAfterAnEditDoesNotRetainItsRetryJob() async throws {
        let rig = try rig(host: "center-failed-after-edit.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let id = UUID(), first = UUID(), edited = UUID()
        rig.center.sourceVersion = { _ in
            .recording(StubURLProtocol.requests(host: rig.host).isEmpty ? first : edited)
        }
        StubURLProtocol.install(host: rig.host) { _ in (403, [:], "Refused") }
        var settled = false
        rig.center.onChange = { _, status, _ in
            if status == nil { settled = true }
        }
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in
            Issue.record("Unexpected success")
        })
        try await requireEventually { settled }
        #expect(StubURLProtocol.requests(host: rig.host).count == 1)
        // Restoring the old source identity must not resurrect a failed multipart source.
        rig.center.sourceVersion = { _ in .recording(first) }
        #expect(rig.center.status(for: id) == nil)
        #expect(!rig.center.canRetry(captureID: id))
    }

    @Test func noDestinationMeansNothingStarts() throws {
        let rig = try rig(host: "center-c.test")
        defer { rig.cleanup() }
        #expect(!rig.center.start(captureID: UUID(), fileURL: rig.file, originalName: nil) { _, _ in })
        #expect(rig.center.isIdle)
        #expect(!rig.center.start(captureID: UUID(), fileURL: rig.file, originalName: nil, destinationID: UUID()) { _, _ in })
    }

    @Test func aFailureIsKeptWithItsSentenceAndRetryRunsANewJobToTheSameDestination() async throws {
        let rig = try rig(host: "center-d.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let attempts = Mutex(0)
        StubURLProtocol.install(host: rig.host) { _ in
            attempts.withLock { $0 += 1; return $0 } == 1
                ? (403, [:], "<Error><Code>SignatureDoesNotMatch</Code><Message>bad</Message></Error>")
                : (200, [:], "")
        }
        let id = UUID()
        var delivered = 0
        rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in delivered += 1 }
        try await requireEventually { if case .failed = rig.center.status(for: id) { true } else { false } }
        guard case .failed(let message)? = rig.center.status(for: id) else { Issue.record("not failed"); return }
        #expect(message == UploadError.authRejected(detail: "bad").localizedDescription)
        #expect(delivered == 0)
        #expect(rig.center.isIdle)

        #expect(rig.center.retry(captureID: id))
        try await requireEventually { delivered == 1 }
        #expect(rig.center.link(for: id) != nil)
        let paths = StubURLProtocol.requests(host: rig.host).map(\.url)
        #expect(Set(paths).count == 2 && paths.allSatisfy { $0.lastPathComponent == "shot.png" })
        // Only a failed upload can be retried.
        #expect(!rig.center.retry(captureID: id))
    }

    @Test func cancellingEndsTheUploadAndForgetsIt() async throws {
        let rig = try rig(host: "center-e.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        // Cancellation must settle even while the response is withheld.
        let gate = UploadResponseGate()
        gate.install(host: rig.host)
        defer { gate.open() }
        let id = UUID()
        var delivered = 0
        var last: UploadStatus?? = .none
        rig.center.onChange = { _, status, _ in last = .some(status) }
        rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in delivered += 1 }
        try await requireEventually { gate.waitingCount == 1 }
        rig.center.cancel(captureID: id)
        // The center says so once its observer has seen the job end.
        try await requireEventually { rig.center.status(for: id) == nil && last == .some(nil) }
        #expect(delivered == 0)
        #expect(last == .some(nil))
        #expect(rig.center.isIdle)
        #expect(rig.resources.isIdle)
    }

    @Test func cancellingAllWaitsUntilNothingIsLeft() async throws {
        let rig = try rig(host: "center-f.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let gate = UploadResponseGate()
        gate.install(host: rig.host)
        defer { gate.open() }
        let ids = [UUID(), UUID()]
        var cleared = Set<UUID>(), delivered = [UUID]()
        rig.center.onChange = { id, status, _ in
            if status == nil { cleared.insert(id) }
        }
        for id in ids {
            try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: nil) { _, _ in delivered.append(id) })
        }
        try await requireEventually { gate.waitingCount == 2 && rig.resources.snapshot[.upload] == 2 }
        try #require(rig.center.uploadingIDs == Set(ids))
        var returned = false
        Task {
            await rig.center.cancelAll()
            #expect(rig.resources.isIdle)
            #expect(rig.center.isIdle)
            for id in ids { #expect(rig.center.status(for: id) == nil) }
            #expect(cleared == Set(ids))
            #expect(delivered.isEmpty)
            returned = true
        }
        try await requireEventually { returned }
    }

    @Test func shutdownWaitsForTheLastSuccessfulTransferToBeRecorded() async throws {
        let rig = try rig(host: "center-quit.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig)
        let gate = UploadResponseGate()
        gate.install(host: rig.host)
        defer { gate.open() }
        let id = UUID()
        var delivered: [URL] = []
        try #require(rig.center.start(captureID: id, fileURL: rig.file, originalName: "a.png") { result, _ in
            delivered.append(result.link)
        })
        try await requireEventually { gate.waitingCount == 1 }
        gate.open()
        try await requireEventually { rig.center.link(for: id) != nil }
        await rig.center.cancelAll()
        let link = try #require(rig.center.link(for: id))
        #expect(delivered == [link])
        #expect(rig.resources.isIdle)
    }

    @Test func aNamedDestinationIsUsedInsteadOfTheDefault() async throws {
        let rig = try rig(host: "center-g.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig, name: "First", public: "https://one.example.com/")
        let second = try addDestination(rig, name: "Second", public: "https://two.example.com/")
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID()
        var link: URL?
        rig.center.start(captureID: id, fileURL: rig.file, originalName: "a.png", destinationID: second.id) { result, destination in
            link = result.link
            #expect(destination.id == second.id)
        }
        try await requireEventually { link != nil }
        #expect(link?.host() == "two.example.com")
    }

    @Test func finishedCallbackRunsBeforeOnChangeNotifiesFinished() async throws {
        let rig = try rig(host: "center-order.test")
        defer { rig.cleanup() }
        _ = try addDestination(rig, public: "https://order.example.com/")
        StubURLProtocol.install(host: rig.host) { _ in (200, [:], "") }
        let id = UUID()
        var events: [String] = []
        rig.center.onChange = { changedID, status, _ in
            guard changedID == id, case .finished = status else { return }
            events.append("onChange.finished")
        }
        rig.center.start(captureID: id, fileURL: rig.file, originalName: "a.png") { _, _ in
            events.append("request.finished")
        }
        try await requireEventually { events.count == 2 }
        #expect(events == ["request.finished", "onChange.finished"])
    }
}

struct UploadMenuTests {
    private func target(_ name: String, isDefault: Bool = false) -> UploadTarget {
        UploadTarget(id: UUID(), name: name, isDefault: isDefault)
    }

    @Test func withNoDestinationNothingIsOffered() {
        #expect(UploadMenu(targets: []) == .hidden)
        #expect(UploadMenu(targets: []).isHidden)
    }

    @Test func oneDestinationOffersAPlainUpload() {
        #expect(UploadMenu(targets: [target("A", isDefault: true)]) == .upload)
    }

    @Test func severalDestinationsOfferTheChoiceInTheirOrder() {
        let targets = [target("A"), target("B", isDefault: true), target("C")]
        #expect(UploadMenu(targets: targets) == .uploadWithChoice(targets))
    }

    @MainActor
    @Test func theStoreListsItsDestinationsWithTheDefaultMarked() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UploadDestinationStore(defaults: defaults, secrets: InMemorySecretStore())
        #expect(store.menu == .hidden)
        let one = UploadDestination(name: "One", configuration: .webDAV(WebDAVSettings(baseURL: URL(string: "https://dav.example.com/")!, username: "u")))
        let two = UploadDestination(name: "Two", configuration: .webDAV(WebDAVSettings(baseURL: URL(string: "https://dav2.example.com/")!, username: "u")))
        try store.save(one, secrets: [SecretField.webDAVPassword: "p"])
        #expect(store.menu == .upload)
        try store.save(two, secrets: [SecretField.webDAVPassword: "p"])
        store.setDefault(id: two.id)
        #expect(store.targets.map(\.name) == ["One", "Two"])
        #expect(store.targets.map(\.isDefault) == [false, true])
        store.remove(id: one.id)
        store.remove(id: two.id)
        #expect(store.menu == .hidden)
    }
}

struct UploadDestinationDraftTests {
    @Test func aNewFormOfEachKindStartsIncompleteAndNamed() {
        for kind in UploadDestinationDraft.Kind.allCases {
            let draft = UploadDestinationDraft(kind: kind)
            #expect(!draft.name.isEmpty)
            #expect(draft.firstIssue() != nil)
            #expect(draft.build() == nil)
        }
    }

    @Test func anAmazonBucketNeedsARegionABucketAndKeys() throws {
        var draft = UploadDestinationDraft(kind: .amazonS3)
        draft.bucket = "shots"
        #expect(draft.firstIssue() == "Enter the access key ID.")
        draft.accessKeyID = "AKID"
        #expect(draft.firstIssue() == "Enter the secret access key.")
        draft.secretAccessKey = "secret"
        draft.keyPrefix = "/captures/"
        let built = try #require(draft.build())
        guard case .s3(let settings) = built.destination.configuration else { Issue.record("not S3"); return }
        #expect(settings.endpoint.absoluteString == "https://s3.us-east-1.amazonaws.com")
        #expect(!settings.usesPathStyle)
        #expect(settings.keyPrefix == "captures")
        #expect(built.secrets == [SecretField.s3AccessKeyID: "AKID", SecretField.s3SecretAccessKey: "secret"])
    }

    @Test func aCompatibleServiceNeedsAnAddressWithASchemeAndAHost() {
        var draft = UploadDestinationDraft(kind: .s3Compatible)
        draft.bucket = "b"
        draft.accessKeyID = "a"
        draft.secretAccessKey = "s"
        draft.endpoint = "s3.example.com"
        #expect(draft.firstIssue() == "Enter the endpoint, such as https://s3.example.com.")
        draft.endpoint = "ftp://s3.example.com"
        #expect(draft.firstIssue() != nil)
        draft.endpoint = "http://127.0.0.1:9000"
        #expect(draft.firstIssue() == nil)
        draft.publicBaseURL = "cdn.example.com"
        #expect(draft.firstIssue() == "The public address must start with http:// or https://.")
        draft.publicBaseURL = "https://cdn.example.com"
        #expect(draft.build() != nil)
    }

    @Test func aSavedSecretNeedNotBeTypedAgainAndIsLeftOutOfWhatIsStored() throws {
        let original = UploadDestination(name: "Home", configuration: .webDAV(WebDAVSettings(baseURL: URL(string: "https://dav.example.com/dav")!, username: "me")))
        var draft = UploadDestinationDraft(destination: original, storedSecrets: [SecretField.webDAVPassword])
        #expect(draft.isExisting)
        #expect(draft.firstIssue() == nil)
        let kept = try #require(draft.build())
        #expect(kept.destination == original)
        #expect(kept.secrets.isEmpty)
        draft.password = "new"
        #expect(draft.build()?.secrets == [SecretField.webDAVPassword: "new"])
    }

    @Test func aSavedAmazonDestinationOpensAsAmazonAndOthersAsCompatible() {
        let aws = UploadDestination(name: "A", configuration: .s3(.aws(region: "eu-west-1", bucket: "b")))
        #expect(UploadDestinationDraft(destination: aws, storedSecrets: []).kind == .amazonS3)
        let minio = UploadDestination(name: "M", configuration: .s3(S3Settings(endpoint: URL(string: "http://127.0.0.1:9000")!, bucket: "b")))
        #expect(UploadDestinationDraft(destination: minio, storedSecrets: []).kind == .s3Compatible)
    }

    @Test func customRowsNeedUniqueNamesAndValuesUnlessSaved() throws {
        var draft = UploadDestinationDraft(kind: .customHTTP)
        draft.requestURL = "ftp://x"
        #expect(draft.firstIssue() != nil)
        draft.requestURL = "https://up.example.com/api/upload"
        #expect(draft.firstIssue() == nil)
        draft.headers = [.init(name: "Authorization", value: "")]
        #expect(draft.firstIssue() == "Enter a value for Authorization.")
        draft.headers = [.init(name: "Authorization", value: "", isStored: true)]
        #expect(draft.firstIssue() == nil)
        draft.arguments = [.init(name: "", value: "x")]
        #expect(draft.firstIssue() == "Fill in or remove the empty row.")
        draft.arguments = [.init(name: "k", value: "1"), .init(name: "k", value: "2")]
        #expect(draft.firstIssue() == "Two rows have the same name.")
        draft.arguments = [.init(name: "k", value: "1")]
        let built = try #require(draft.build())
        #expect(built.secrets == [SecretField.argument("k"): "1"])
        guard case .customHTTP(let settings) = built.destination.configuration else { Issue.record("not custom"); return }
        #expect(settings.headerNames == ["Authorization"] && settings.argumentNames == ["k"])
    }

    @Test func aTestUploadReadsWhatWasTypedThenWhatIsSaved() throws {
        let base = InMemorySecretStore()
        let id = UUID()
        try base.setSecret("saved-secret", field: SecretField.s3SecretAccessKey, of: id)
        var draft = UploadDestinationDraft(destination: UploadDestination(
            id: id, name: "S", configuration: .s3(S3Settings(endpoint: URL(string: "http://127.0.0.1:9000")!, bucket: "b"))
        ), storedSecrets: [SecretField.s3AccessKeyID, SecretField.s3SecretAccessKey])
        draft.accessKeyID = "typed-key"
        let layered = draft.secretStore(over: base)
        #expect(layered.secret(SecretField.s3AccessKeyID, of: id) == "typed-key")
        #expect(layered.secret(SecretField.s3SecretAccessKey, of: id) == "saved-secret")
        #expect(base.secret(SecretField.s3AccessKeyID, of: id) == nil)
    }

    @Test func amazonS3RejectsInvalidRegionStrings() {
        var draft = UploadDestinationDraft(kind: .amazonS3)
        draft.bucket = "shots"
        draft.accessKeyID = "AKID"
        draft.secretAccessKey = "secret"
        draft.region = "us-east-1/evil"
        #expect(draft.firstIssue() != nil)
        #expect(draft.build() == nil)
        draft.region = "us-east-1"
        #expect(draft.firstIssue() == nil)
        #expect(draft.build() != nil)
    }
}
