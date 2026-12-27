import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import OMSCore

struct UploaderMultipartTests {
    /// A file of 2,500 bytes uploaded in parts of 1,024: three parts, the last one short.
    private func rig(size: Int = 2500) throws -> UploadTestRig {
        try UploadTestRig(size: size, multipart: true)
    }

    private func s3(_ host: String, rig: UploadTestRig, settings: S3Settings? = nil) throws -> UploadDestination {
        let target = UploadDestination(
            name: "Test", fileNaming: .original,
            configuration: .s3(settings ?? S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk", keyPrefix: "videos", acl: "public-read"))
        )
        try rig.secrets.setSecret("AKIDEXAMPLE", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("secret", field: SecretField.s3SecretAccessKey, of: target.id)
        return target
    }

    private static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: Multipart

    @Test func aLargeFileGoesInPartsAndIsCompletedInOrder() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "mp-a.test"
        let target = try s3(host, rig: rig)
        StubURLProtocol.install(host: host) { seen in
            let query = seen.url.query() ?? ""
            switch (seen.method, query) {
            case ("POST", "uploads="):
                return (200, [:], "<InitiateMultipartUploadResult><Bucket>bk</Bucket><Key>k</Key><UploadId>up-1</UploadId></InitiateMultipartUploadResult>")
            case ("PUT", _):
                let number = query.split(separator: "&").first { $0.hasPrefix("partNumber=") }.map { String($0.dropFirst(11)) } ?? "?"
                return (200, ["ETag": "\"etag-\(number)\""], "")
            case ("POST", _):
                return (200, [:], "<CompleteMultipartUploadResult><Location>x</Location></CompleteMultipartUploadResult>")
            default:
                return (500, [:], "")
            }
        }

        let progress = Mutex<[Double]>([])
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "big.mov") { fraction in
            progress.withLock { $0.append(fraction) }
        }

        let seen = StubURLProtocol.requests(host: host)
        try #require(seen.map(\.method) == ["POST", "PUT", "PUT", "PUT", "POST"])
        // Each part is the next piece of the file, and its signed hash is that piece's.
        let parts = seen.filter { $0.method == "PUT" }
        #expect(parts.reduce(Data()) { $0 + $1.body } == rig.content)
        #expect(parts.map(\.body.count) == [1024, 1024, 452])
        for part in parts { #expect(part.headers["x-amz-content-sha256"] == Self.hex(part.body)) }
        #expect(parts.allSatisfy { $0.url.query()?.contains("uploadId=up-1") == true })
        #expect(parts.allSatisfy { $0.headers["x-amz-acl"] == nil })
        // The object's type and ACL are asked for once, when it is created.
        #expect(seen[0].headers["x-amz-acl"] == "public-read")
        #expect(seen[0].headers["Content-Type"] == "video/quicktime")
        let complete = String(decoding: seen[4].body, as: UTF8.self)
        #expect(complete == "<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>\"etag-1\"</ETag></Part><Part><PartNumber>2</PartNumber><ETag>\"etag-2\"</ETag></Part><Part><PartNumber>3</PartNumber><ETag>\"etag-3\"</ETag></Part></CompleteMultipartUpload>")
        #expect(seen[4].headers["x-amz-content-sha256"] == Self.hex(seen[4].body))
        #expect(seen[4].headers["Authorization"]?.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date,") == true)

        let directory = result.link.deletingLastPathComponent().lastPathComponent
        #expect(UUID(uuidString: directory) != nil)
        #expect(result.link.absoluteString == "https://mp-a.test/bk/videos/\(directory)/big.mov")
        #expect(result.remoteKey == "videos/\(directory)/big.mov")
        #expect(seen.allSatisfy { $0.url.path() == result.link.path() })
        #expect(progress.withLock { $0.last } == 1)
        #expect(progress.withLock { $0.count } <= 101)
        // Parts were copied to files and removed; the session and the lease are gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
        #expect(rig.resources.isIdle)
    }

    @Test func aFileUnderTheThresholdStillGoesInOneRequest() async throws {
        let rig = try rig(size: 900)
        defer { rig.cleanup() }
        let host = "mp-b.test"
        let target = try s3(host, rig: rig)
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }
        _ = try await rig.uploader.upload(fileAt: rig.file, to: target)
        #expect(StubURLProtocol.requests(host: host).map(\.method) == ["PUT"])
    }

    @Test(arguments: [2048, 2049, 2068, 2069, 2500])
    func fileProgressReachesOneExactlyOnceEvenForAShortFinalPart(size: Int) async throws {
        let rig = try rig(size: size)
        defer { rig.cleanup() }
        let host = "mp-progress-\(size).test"
        let target = try s3(host, rig: rig)
        let progress = Mutex<[Double]>([])
        StubURLProtocol.install(host: host) { seen in
            if seen.url.query() == "uploads=" { return (200, [:], "<UploadId>parts</UploadId>") }
            if seen.method == "PUT" { return (200, ["ETag": "part"], "") }
            if seen.method == "POST" {
                return (200, [:], "<CompleteMultipartUploadResult><!-- <Error> --></CompleteMultipartUploadResult>")
            }
            return (500, [:], "")
        }
        _ = try await rig.uploader.upload(fileAt: rig.file, to: target) { fraction in
            progress.withLock { $0.append(fraction) }
        }
        let fractions = progress.withLock { $0 }
        #expect(fractions == fractions.sorted())
        #expect(fractions.last == 1)
        #expect(fractions.filter { $0 == 1 }.count == 1)
        let requests = StubURLProtocol.requests(host: host)
        #expect(requests.filter { $0.method == "PUT" }.count == (size + 1023) / 1024)
        #expect(requests.last?.method == "POST")
    }

    @Test func aFailedPartAbortsTheUploadSoTheServerKeepsNothing() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "mp-c.test"
        let target = try s3(host, rig: rig)
        StubURLProtocol.install(host: host) { seen in
            let query = seen.url.query() ?? ""
            if seen.method == "POST", query == "uploads=" { return (200, [:], "<UploadId>up-2</UploadId>") }
            if seen.method == "PUT", query.contains("partNumber=2") { return (500, [:], "<Error><Code>InternalError</Code><Message>try later</Message></Error>") }
            if seen.method == "PUT" { return (200, ["ETag": "\"e\""], "") }
            return (204, [:], "")
        }
        await #expect(throws: UploadError.server(status: 500, message: "try later")) {
            try await rig.uploader.upload(fileAt: rig.file, to: target)
        }
        let seen = StubURLProtocol.requests(host: host)
        let abort = try #require(seen.last)
        #expect(abort.method == "DELETE")
        #expect(abort.url.query() == "uploadId=up-2")
        #expect(seen.filter { $0.method == "PUT" }.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
        #expect(rig.resources.isIdle)
    }

    @Test func cancellingAbortsTheUploadToo() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "mp-d.test"
        let target = try s3(host, rig: rig)
        // The abort must reach storage while the second part is still unanswered.
        let secondPart = UploadResponseGate { $0.method == "PUT" && $0.url.query()?.contains("partNumber=2") == true }
        defer { secondPart.open() }
        secondPart.install(host: host) { seen in
            let query = seen.url.query() ?? ""
            if seen.method == "POST", query == "uploads=" { return (200, [:], "<UploadId>up-3</UploadId>") }
            if seen.method == "PUT" { return (200, ["ETag": "\"e\""], "") }
            return (204, [:], "")
        }
        let task = Task { try await rig.uploader.upload(fileAt: rig.file, to: target) }
        do {
            try await requireEventually { secondPart.waitingCount == 1 }
            task.cancel()
            try await requireEventually { StubURLProtocol.requests(host: host).last?.method == "DELETE" }
        } catch {
            task.cancel()
            secondPart.open()
            _ = await task.result
            throw error
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let abort = try #require(StubURLProtocol.requests(host: host).last)
        #expect(abort.method == "DELETE")
        #expect(abort.url.query() == "uploadId=up-3")
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
        #expect(rig.resources.isIdle)
    }

    @Test(arguments: [
        "<Error><Code>InternalError</Code><Message>no luck</Message></Error>",
        "<Error xmlns=\"urn:s3\"><Code>InternalError</Code><Message>no luck</Message></Error>",
        "<Error ><Message>no luck</Message></Error>",
        "<Error id=\"truncated\"><Message>no luck</Message>",
        " \n<?xml version=\"1.0\"?><s:Error xmlns:s=\"urn:s3\" id=\"x\"><Message>no luck</Message></s:Error>"
    ])
    func anErrorInsideAnOkCompleteIsAFailure(body: String) async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "\(UUID().uuidString.lowercased()).test"
        let target = try s3(host, rig: rig)
        StubURLProtocol.install(host: host) { seen in
            let query = seen.url.query() ?? ""
            if seen.method == "POST", query == "uploads=" { return (200, [:], "<UploadId>up-4</UploadId>") }
            if seen.method == "PUT" { return (200, ["ETag": "\"e\""], "") }
            if seen.method == "POST" { return (200, [:], body) }
            return (204, [:], "")
        }
        let progress = Mutex<[Double]>([])
        await #expect(throws: UploadError.server(status: 500, message: "no luck")) {
            try await rig.uploader.upload(fileAt: rig.file, to: target) { fraction in
                progress.withLock { $0.append(fraction) }
            }
        }
        #expect(progress.withLock { $0.last } == 1)
        #expect(StubURLProtocol.requests(host: host).last?.method == "DELETE")
    }

    @Test func s3ErrorFieldsNeedBothMatchingTags() {
        let damaged = Uploader.s3Error(in: "</Code><Code>missing end<Message>message</Message>")
        #expect(damaged.code == nil && damaged.message == "message")
        let absent = Uploader.s3Error(in: "not XML")
        #expect(absent.code == nil && absent.message == nil)
    }

    @Test func partsGrowSoAHugeFileStaysUnderTenThousand() {
        // The rule the uploader uses: at least the configured size, and a multiple of a megabyte that fits.
        let size: Int64 = 400 * 1024 * 1024 * 1024
        let partSize = max(Int64(16 * 1024 * 1024), (size / 9_000 + 1_048_575) / 1_048_576 * 1_048_576)
        #expect((size + partSize - 1) / partSize <= 10_000)
        #expect(partSize % 1_048_576 == 0)
    }

    // MARK: Delete

    @Test func s3DeleteIsASignedDeleteOfTheStoredKey() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "del-a.test"
        let target = try s3(host, rig: rig)
        StubURLProtocol.install(host: host) { _ in (204, [:], "") }
        let record = UploadRecord(
            captureID: nil, date: .now, fileName: "a b.png", destination: target,
            result: UploadResult(link: URL(string: "https://x.test/a")!, fileName: "a b.png", remoteKey: "videos/a b+c.png")
        )
        try await rig.uploader.delete(record, from: target)
        let seen = try #require(StubURLProtocol.requests(host: host).first)
        #expect(seen.method == "DELETE")
        #expect(seen.url.absoluteString == "https://del-a.test/bk/videos/a%20b%2Bc.png")
        #expect(seen.headers["x-amz-content-sha256"] == SigV4Signer.emptyPayloadHash)
        #expect(seen.headers["x-amz-acl"] == nil)
        #expect(seen.headers["Authorization"]?.contains("Credential=AKIDEXAMPLE/") == true)
        #expect(rig.resources.isIdle)
    }

    @Test func aFileAlreadyGoneCountsAsDeletedButAWrongKeyDoesNot() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "del-b.test"
        let target = try s3(host, rig: rig)
        let record = UploadRecord(
            captureID: nil, date: .now, fileName: "a.png", destination: target,
            result: UploadResult(link: URL(string: "https://x.test/a")!, fileName: "a.png", remoteKey: "a.png")
        )
        StubURLProtocol.install(host: host) { _ in (404, [:], "<Error><Code>NoSuchKey</Code><Message>gone</Message></Error>") }
        try await rig.uploader.delete(record, from: target)
        StubURLProtocol.install(host: host) { _ in (403, [:], "<Error><Code>AccessDenied</Code><Message>no</Message></Error>") }
        await #expect(throws: UploadError.authRejected(detail: "no")) { try await rig.uploader.delete(record, from: target) }
        StubURLProtocol.install(host: host) { _ in (404, [:], "<Error><Code>NoSuchBucket</Code><Message>none</Message></Error>") }
        await #expect(throws: UploadError.notFound(detail: "none")) { try await rig.uploader.delete(record, from: target) }
    }

    @Test func webDAVDeleteSendsBasicAuthToTheStoredPath() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let host = "del-c.test"
        let target = UploadDestination(name: "Dav", configuration: .webDAV(WebDAVSettings(baseURL: URL(string: "https://\(host)/dav/me")!, username: "u", keyPrefix: "a/b c")))
        try rig.secrets.setSecret("pw", field: SecretField.webDAVPassword, of: target.id)
        let record = UploadRecord(
            captureID: nil, date: .now, fileName: "x.png", destination: target,
            result: UploadResult(link: URL(string: "https://x.test/a")!, fileName: "x.png", remoteKey: "a/b c/x.png")
        )
        StubURLProtocol.install(host: host) { _ in (204, [:], "") }
        try await rig.uploader.delete(record, from: target)
        let seen = try #require(StubURLProtocol.requests(host: host).first)
        #expect(seen.method == "DELETE")
        #expect(seen.url.absoluteString == "https://del-c.test/dav/me/a/b%20c/x.png")
        #expect(seen.headers["Authorization"] == "Basic " + Data("u:pw".utf8).base64EncodedString())
        // Gone already is fine; a refusal is not.
        StubURLProtocol.install(host: host) { _ in (404, [:], "") }
        try await rig.uploader.delete(record, from: target)
        StubURLProtocol.install(host: host) { _ in (401, [:], "") }
        await #expect(throws: UploadError.authRejected(detail: nil)) { try await rig.uploader.delete(record, from: target) }
    }

    @Test func recordsWithoutAStoredKeyCantBeDeletedByRequest() async throws {
        let rig = try rig()
        defer { rig.cleanup() }
        let uploadHost = "\(UUID().uuidString.lowercased()).test"
        let browserHost = "\(UUID().uuidString.lowercased()).test"
        for host in [uploadHost, browserHost] { StubURLProtocol.install(host: host) { _ in (204, [:], "") } }
        let target = UploadDestination(name: "Custom", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://\(uploadHost)/up")))
        let address = URL(string: "https://\(browserHost)/del")!
        let record = UploadRecord(
            captureID: nil, date: .now, fileName: "x.png", destination: target,
            result: UploadResult(link: URL(string: "https://\(browserHost)/a")!, deletionURL: address, fileName: "x.png")
        )
        try await expectInvalidDeletion(record, from: target, using: rig.uploader)
        #expect(record.removal == .openAddress(address))
        #expect(StubURLProtocol.requests(host: uploadHost).isEmpty)
        #expect(StubURLProtocol.requests(host: browserHost).isEmpty)
    }
}
