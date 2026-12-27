import Darwin
import Foundation
import Synchronization
import Testing
@testable import OMSCore

/// Uploads to real servers on 127.0.0.1: `rclone serve s3`, `rclone serve webdav` and a small receiver for
/// custom uploaders. Off unless OMS_UPLOAD_LIVE names the folder the servers were started from; the normal
/// suite never needs them. Ports: S3 19000 (ACCESSKEY / SECRETKEY123, bucket `bk`), WebDAV 19001
/// (alice / wonderland), receiver 19002 (token tok123).
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OMS_UPLOAD_LIVE"]?.isEmpty == false))
struct UploadLiveTests {
    private let lab: URL

    init() throws {
        let path = try #require(ProcessInfo.processInfo.environment["OMS_UPLOAD_LIVE"])
        try #require(!path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        lab = URL(fileURLWithPath: path, isDirectory: true)
        _ = try FileManager.default.contentsOfDirectory(at: lab, includingPropertiesForKeys: nil)
    }

    private func makeFile(name: String, megabytes: Int) throws -> URL {
        let dir = lab.appending(path: "files")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else { throw UploadError.fileUnreadable }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var generator = SystemRandomNumberGenerator()
        let chunk = Data((0..<(1 << 20)).map { _ in UInt8.random(in: 0...255, using: &generator) })
        for _ in 0..<megabytes { try handle.write(contentsOf: chunk) }
        try handle.write(contentsOf: Data([1, 2, 3]))
        return url
    }

    private func uploader(_ secrets: InMemorySecretStore) throws -> Uploader {
        let temp = lab.appending(path: "tmp")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        return Uploader(secrets: secrets, resources: ActiveResources(), temporaryDirectory: temp)
    }

    private func s3Destination(_ secrets: InMemorySecretStore, secret: String = "SECRETKEY123", style: S3Settings.LinkStyle = .publicURL, prefix: String = "shots") throws -> UploadDestination {
        let settings = S3Settings(endpoint: URL(string: "http://127.0.0.1:19000")!, region: "us-east-1", bucket: "bk", keyPrefix: prefix, linkStyle: style)
        let destination = UploadDestination(name: "live s3", fileNaming: .original, configuration: .s3(settings))
        try secrets.setSecret("ACCESSKEY", field: SecretField.s3AccessKeyID, of: destination.id)
        try secrets.setSecret(secret, field: SecretField.s3SecretAccessKey, of: destination.id)
        return destination
    }

    private func fetch(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200, "GET \(url.host() ?? "") \(url.path())")
        return data
    }

    private func stored(_ result: UploadResult, under root: String, prefix: String, name: String) throws -> URL {
        let key = try #require(result.remoteKey)
        let directory = try #require(key.split(separator: "/").dropLast().last)
        try #require(UUID(uuidString: String(directory)) != nil)
        try #require(key == "\(prefix)/\(directory)/\(name)")
        return lab.appending(path: root).appending(path: key)
    }

    /// A missing prefix is normal after cancellation. An unreadable bucket or subtree is a failed check.
    private func completedObjects(named name: String, prefix: String) throws -> Set<URL> {
        let bucket = lab.appending(path: "s3root/bk")
        let children = try FileManager.default.contentsOfDirectory(at: bucket, includingPropertiesForKeys: nil)
        guard let folder = children.first(where: { $0.lastPathComponent == prefix }) else { return [] }
        try #require(try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        let contents = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) { _, error in
            Issue.record(error)
            return false
        })
        return Set(contents.compactMap { item -> URL? in
            guard let file = item as? URL, file.lastPathComponent == name else { return nil }
            return file.standardizedFileURL
        })
    }

    private func expectAuthRejection(_ action: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        do {
            try await action()
            Issue.record("A wrong secret was accepted", sourceLocation: sourceLocation)
        } catch UploadError.authRejected {}
    }

    // MARK: S3

    @Test func s3RejectsAWrongSecretAndAcceptsTheRightOne() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "s3-small.png", megabytes: 1)
        let content = try Data(contentsOf: file)
        let up = try uploader(secrets)

        let destination = try s3Destination(secrets, secret: "WRONGSECRET")
        let name = "CleanShot 2026-10-16 at 14.02.11 微信+a#b.png"
        try await expectAuthRejection {
            _ = try await up.upload(fileAt: file, to: destination, originalName: name)
        }
        try secrets.setSecret("SECRETKEY123", field: SecretField.s3SecretAccessKey, of: destination.id)
        let result = try await up.upload(fileAt: file, to: destination, originalName: name)
        print("LIVE s3 link ->", result.link.absoluteString)
        let stored = try stored(result, under: "s3root/bk", prefix: "shots", name: name)
        #expect(try Data(contentsOf: stored) == content)
    }

    @Test func s3PresignedLinkFetchesTheSameBytes() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "s3-presign.png", megabytes: 1)
        let content = try Data(contentsOf: file)
        let destination = try s3Destination(secrets, style: .presigned, prefix: "p/q r")
        let result = try await uploader(secrets).upload(fileAt: file, to: destination, originalName: "a b+c#d 微.png")
        print("LIVE s3 presigned host/path ->", result.link.host() ?? "", result.link.path(percentEncoded: true))
        #expect(try await fetch(result.link) == content)
        // The same link with its signature damaged is refused.
        let broken = URL(string: result.link.absoluteString.replacingOccurrences(of: "X-Amz-Signature=", with: "X-Amz-Signature=00"))!
        let (_, response) = try await URLSession.shared.data(from: broken)
        #expect((response as? HTTPURLResponse)?.statusCode != 200)
    }

    // MARK: WebDAV

    @Test func webDAVCreatesNestedFoldersAndTheLinkFetches() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "dav-small.png", megabytes: 1)
        let content = try Data(contentsOf: file)
        let settings = WebDAVSettings(baseURL: URL(string: "http://127.0.0.1:19001/")!, username: "alice", keyPrefix: "n1/n 2/n3")
        let destination = UploadDestination(name: "live dav", fileNaming: .original, configuration: .webDAV(settings))
        try secrets.setSecret("wonderland", field: SecretField.webDAVPassword, of: destination.id)
        let result = try await uploader(secrets).upload(fileAt: file, to: destination, originalName: "微 x+y#z.png")
        print("LIVE dav link ->", result.link.absoluteString)
        let stored = try stored(result, under: "davroot", prefix: "n1/n 2/n3", name: "微 x+y#z.png")
        #expect(try Data(contentsOf: stored) == content)
        let basic = "Basic " + Data("alice:wonderland".utf8).base64EncodedString()
        #expect(try await fetch(result.link, headers: ["Authorization": basic]) == content)

        try secrets.setSecret("nope", field: SecretField.webDAVPassword, of: destination.id)
        try await expectAuthRejection {
            _ = try await uploader(secrets).upload(fileAt: file, to: destination, originalName: "微 x+y#z.png")
        }
    }

    // MARK: Custom HTTP

    private func importedDestination(_ json: String, secrets: InMemorySecretStore) throws -> UploadDestination {
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        for (field, value) in imported.secrets { try secrets.setSecret(value, field: field, of: imported.destination.id) }
        var destination = imported.destination
        destination.fileNaming = .original
        return destination
    }

    @Test func customHTTPMultipartAndBinaryThroughSxcuFiles() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "http-small.png", megabytes: 1)
        let content = try Data(contentsOf: file)
        let multipart = #"{"Version":"16.1.0","Name":"recv","RequestURL":"http://127.0.0.1:19002/upload","Headers":{"Authorization":"Bearer tok123"},"Body":"MultipartFormData","FileFormName":"image","Arguments":{"album":"live"},"URL":"{json:data.link}"}"#
        let destination = try importedDestination(multipart, secrets: secrets)
        let first = try await uploader(secrets).upload(fileAt: file, to: destination, originalName: "mp 微 x+y#z.png")
        print("LIVE http multipart link ->", first.link.absoluteString)
        #expect(try Data(contentsOf: lab.appending(path: "recv/mp 微 x+y#z.png")) == content)
        #expect(try await fetch(first.link) == content)

        let binary = #"{"Version":"16.1.0","RequestMethod":"PUT","RequestURL":"http://127.0.0.1:19002/put/{filename}","Headers":{"X-Token":"tok123"},"Body":"Binary","URL":"{json:data.link}"}"#
        let second = try importedDestination(binary, secrets: secrets)
        let result = try await uploader(secrets).upload(fileAt: file, to: second, originalName: "bin 微 x+y#z.png")
        print("LIVE http binary link ->", result.link.absoluteString)
        #expect(try Data(contentsOf: lab.appending(path: "recv/bin 微 x+y#z.png")) == content)
        #expect(try await fetch(result.link) == content)

        // A wrong token is the server's error, shown as such.
        try secrets.setSecret("Bearer wrong", field: SecretField.header("Authorization"), of: destination.id)
        try await expectAuthRejection {
            _ = try await uploader(secrets).upload(fileAt: file, to: destination, originalName: "mp 微 x+y#z.png")
        }
    }

    // MARK: Large files

    /// Read footprint and resident memory from the same task_info snapshot, in MiB.
    private struct Reading: Sendable {
        var footprint: Double
        var resident: Double

        static func current() -> Self? {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            guard result == KERN_SUCCESS, info.phys_footprint > 0, info.resident_size > 0 else { return nil }
            return Self(footprint: Double(info.phys_footprint) / 1_048_576, resident: Double(info.resident_size) / 1_048_576)
        }
    }

    private struct Memory: Sendable {
        let baseline: Reading
        var peak: Reading
        var samples = 0
        var footprintGrowth: Double { peak.footprint - baseline.footprint }
        var summary: String {
            String(format: "footprint %.0f -> peak %.0f MB, resident %.0f -> peak %.0f MB", baseline.footprint, peak.footprint, baseline.resident, peak.resident)
        }

        mutating func include(_ reading: Reading) {
            samples += 1
            peak.footprint = max(peak.footprint, reading.footprint)
            peak.resident = max(peak.resident, reading.resident)
        }
    }

    /// Require a valid sample during the transfer in addition to the two endpoint readings.
    private func sampled<T: Sendable>(_ body: () async throws -> T) async throws -> (T, Memory) {
        let baseline = try #require(Reading.current())
        let sampler = Task.detached {
            var memory = Memory(baseline: baseline, peak: baseline)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { break }
                if let reading = Reading.current(), !Task.isCancelled { memory.include(reading) }
            }
            return memory
        }
        let value: T
        do { value = try await body() }
        catch {
            sampler.cancel()
            _ = await sampler.value
            throw error
        }
        sampler.cancel()
        let final = Reading.current()
        var memory = await sampler.value
        try #require(memory.samples > 0)
        memory.include(try #require(final))
        return (value, memory)
    }

    @Test func aLargeFileUploadsToS3WithFlatMemory() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "big.bin", megabytes: 230)
        let up = try uploader(secrets)
        let destination = try s3Destination(secrets, prefix: "big")
        let started = Date()
        let (result, memory) = try await sampled { try await up.upload(fileAt: file, to: destination, originalName: "big.bin") }
        print(String(format: "LIVE big s3 (230 MB): %.1fs, ", Date().timeIntervalSince(started)) + memory.summary)
        let stored = try stored(result, under: "s3root/bk", prefix: "big", name: "big.bin")
        #expect(try FileManager.default.attributesOfItem(atPath: stored.path(percentEncoded: false))[.size] as? Int == (230 << 20) + 3)
        #expect(memory.footprintGrowth < 60, "footprint grew by \(memory.footprintGrowth) MB")
    }

    @Test func aLargeMultipartUploadKeepsMemoryFlatAndCancelsCleanly() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "big2.bin", megabytes: 230)
        let json = #"{"Version":"16.1.0","RequestURL":"http://127.0.0.1:19002/upload","Headers":{"Authorization":"Bearer tok123"},"Body":"MultipartFormData","FileFormName":"f","URL":"{json:data.link}"}"#
        let destination = try importedDestination(json, secrets: secrets)
        let up = try uploader(secrets)
        let temp = lab.appending(path: "tmp")

        let started = Date()
        let (_, memory) = try await sampled { try await up.upload(fileAt: file, to: destination, originalName: "big2.bin") }
        print(String(format: "LIVE big multipart (230 MB): %.1fs, ", Date().timeIntervalSince(started)) + memory.summary)
        #expect(memory.footprintGrowth < 60, "footprint grew by \(memory.footprintGrowth) MB")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path(percentEncoded: false)).isEmpty)

        let huge = try makeFile(name: "huge.bin", megabytes: 900)
        try await cancelMidway(up, file: huge, to: destination, temp: temp, label: "multipart, 900 MB")
    }

    @Test func cancellingMidwayStopsAnS3UploadWithoutPublishingAnObject() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "huge.bin", megabytes: 900)
        let up = try uploader(secrets)
        let prefix = "cancel-\(UUID().uuidString.lowercased())"
        try await cancelMidway(up, file: file, to: try s3Destination(secrets, prefix: prefix), temp: lab.appending(path: "tmp"), label: "s3, 900 MB")
        // The backing folder shows completed objects only. The stub tests verify the abort request.
        #expect(try completedObjects(named: "cancelled.bin", prefix: prefix).isEmpty)
    }

    // MARK: Multipart and delete

    @Test func aMultipartObjectIsByteIdenticalAndItsLinkFetches() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "mp-identical.bin", megabytes: 135)
        let up = try uploader(secrets)
        let destination = try s3Destination(secrets, style: .presigned, prefix: "mp")
        let progress = Mutex<[Double]>([])
        let result = try await up.upload(fileAt: file, to: destination, originalName: "mp-identical.bin") { fraction in progress.withLock { $0.append(fraction) } }
        let stored = try stored(result, under: "s3root/bk", prefix: "mp", name: "mp-identical.bin")
        let mine = try await SigV4Signer.sha256(ofFileAt: file)
        let theirs = try await SigV4Signer.sha256(ofFileAt: stored)
        #expect(mine == theirs)
        let link = result.link
        try #require(link.scheme == "http" && link.host() == "127.0.0.1" && link.port == 19000)
        let (download, response) = try await URLSession.shared.download(from: link)
        defer { try? FileManager.default.removeItem(at: download) }
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try await SigV4Signer.sha256(ofFileAt: download) == mine)

        let fractions = progress.withLock { $0 }
        try #require(!fractions.isEmpty)
        #expect(fractions.count <= 101)
        #expect(fractions == fractions.sorted())
        #expect(fractions.last == 1 && fractions.filter { $0 == 1 }.count == 1)

        let before = try completedObjects(named: "mp-identical.bin", prefix: "mp")
        try #require(before.contains(stored.standardizedFileURL))
        try secrets.setSecret("WRONGSECRET", field: SecretField.s3SecretAccessKey, of: destination.id)
        try await expectAuthRejection {
            _ = try await up.upload(fileAt: file, to: destination, originalName: "mp-identical.bin")
        }
        #expect(try completedObjects(named: "mp-identical.bin", prefix: "mp") == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.appending(path: "tmp").path(percentEncoded: false)).isEmpty)
    }

    @Test func deletingFromS3RemovesTheObjectAndAGoneObjectIsFine() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "del-s3.png", megabytes: 1)
        let up = try uploader(secrets)
        let destination = try s3Destination(secrets, prefix: "del dir")
        let result = try await up.upload(fileAt: file, to: destination, originalName: "to remove 微.png")
        let stored = try stored(result, under: "s3root/bk", prefix: "del dir", name: "to remove 微.png")
        #expect(FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)))
        let record = UploadRecord(captureID: nil, date: .now, fileName: result.fileName, destination: destination, result: result)
        try await up.delete(record, from: destination)
        #expect(!FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)))
        print("LIVE s3 delete: object removed")
        try await up.delete(record, from: destination)
        try secrets.setSecret("WRONGSECRET", field: SecretField.s3SecretAccessKey, of: destination.id)
        try await expectAuthRejection { try await up.delete(record, from: destination) }
    }

    @Test func deletingFromWebDAVRemovesTheFile() async throws {
        let secrets = InMemorySecretStore()
        let file = try makeFile(name: "del-dav.png", megabytes: 1)
        let settings = WebDAVSettings(baseURL: URL(string: "http://127.0.0.1:19001/")!, username: "alice", keyPrefix: "del/d 2")
        let destination = UploadDestination(name: "live dav", fileNaming: .original, configuration: .webDAV(settings))
        try secrets.setSecret("wonderland", field: SecretField.webDAVPassword, of: destination.id)
        let up = try uploader(secrets)
        let result = try await up.upload(fileAt: file, to: destination, originalName: "gone 微.png")
        let stored = try stored(result, under: "davroot", prefix: "del/d 2", name: "gone 微.png")
        #expect(FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)))
        let record = UploadRecord(captureID: nil, date: .now, fileName: result.fileName, destination: destination, result: result)
        try await up.delete(record, from: destination)
        #expect(!FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)))
        print("LIVE webdav delete: file removed")
        try await up.delete(record, from: destination)
    }

    /// Cancels once 5% has been sent and checks the transfer stopped, with no temporary file and no lease left.
    private func cancelMidway(_ up: Uploader, file: URL, to destination: UploadDestination, temp: URL, label: String) async throws {
        let fraction = Mutex<Double>(0)
        let task = Task { try await up.upload(fileAt: file, to: destination, originalName: "cancelled.bin") { value in fraction.withLock { $0 = value } } }
        let deadline = ContinuousClock.now + .seconds(120)
        do {
            while fraction.withLock({ $0 }) < 0.05, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        } catch {
            task.cancel()
            _ = await task.result
            throw error
        }
        let sent = fraction.withLock { $0 }
        #expect(up.resources.snapshot[.upload] == 1)
        let cancelledAt = Date()
        task.cancel()
        do { _ = try await task.value; Issue.record("the upload was not cancelled") }
        catch is CancellationError { print(String(format: "LIVE cancel %@: at %.0f%%, stopped in %.0f ms", label, sent * 100, Date().timeIntervalSince(cancelledAt) * 1000)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path(percentEncoded: false)).isEmpty)
        #expect(up.resources.isIdle)
        #expect(sent >= 0.05 && sent < 1)
    }
}
