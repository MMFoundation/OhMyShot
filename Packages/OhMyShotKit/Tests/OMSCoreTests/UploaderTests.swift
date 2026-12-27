import Foundation
import ImageIO
import Synchronization
import Testing
@testable import OMSCore

/// Answers requests to a test's own host name, so tests that run in parallel do not meet each other's.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data
    }

    typealias Handler = @Sendable (Seen) -> (status: Int, headers: [String: String], body: String)

    private static let handlers = Mutex<[String: (gate: UploadResponseGate?, handler: Handler)]>([:])
    private static let log = Mutex<[String: [Seen]]>([:])
    private var stopped = false

    static func install(host: String, gate: UploadResponseGate? = nil, handler: @escaping Handler) {
        handlers.withLock { $0[host] = (gate, handler) }
        log.withLock { $0[host] = [] }
    }

    static func requests(host: String) -> [Seen] { log.withLock { $0[host] ?? [] } }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }

    // This protocol is local to the injected session. Unregistered hosts must never reach the network.
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            appendRequestBody(from: stream, to: &body)
        } else if let data = request.httpBody {
            body = data
        }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let seen = Seen(method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:], body: body)
        let host = url.host() ?? ""
        Self.log.withLock { $0[host, default: []].append(seen) }
        guard let route = Self.handlers.withLock({ $0[host] }) else {
            Issue.record("Unexpected upload host")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let answer = route.handler(seen)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        let respond: @Sendable () -> Void = { [weak self] in
            guard let self, !stopped else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            guard !stopped else { return }
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            guard !stopped else { return }
            client?.urlProtocolDidFinishLoading(self)
        }
        if route.gate?.hold(seen, respond: respond) != true { respond() }
    }

    override func stopLoading() { stopped = true }
}

struct UploadTestRig: Sendable {
    let uploader: Uploader
    let secrets = InMemorySecretStore()
    let resources = ActiveResources()
    let temporary: URL
    let file: URL
    let content: Data

    init(size: Int = 4096, multipart: Bool = false) throws {
        let directory = URL.temporaryDirectory.appending(path: "OMSUploadTests-\(UUID())")
        file = directory.appending(path: multipart ? "big.mov" : "shot.png")
        content = Data((0..<size).map { UInt8(($0 * (multipart ? 7 : 1)) % 251) })
        temporary = directory.appending(path: "tmp")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            try content.write(to: file)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        if multipart {
            uploader = Uploader(secrets: secrets, resources: resources, sessionConfiguration: StubURLProtocol.configuration,
                                temporaryDirectory: temporary, multipartThreshold: 1000, multipartPartSize: 1024)
        } else {
            uploader = Uploader(secrets: secrets, resources: resources, sessionConfiguration: StubURLProtocol.configuration, temporaryDirectory: temporary)
        }
    }

    func cleanup() {
        do { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        catch { Issue.record(error) }
    }
}

func expectInvalidDeletion(_ record: UploadRecord, from target: UploadDestination, using uploader: Uploader,
                           sourceLocation: SourceLocation = #_sourceLocation) async throws {
    do {
        try await uploader.delete(record, from: target)
        Issue.record("A deletion without matching storage or request metadata succeeded", sourceLocation: sourceLocation)
    } catch UploadError.invalidConfiguration {}
}

/// Hold matching responses without blocking URLSession's shared protocol thread.
final class UploadResponseGate: Sendable {
    private typealias Pending = (loop: CFRunLoop, respond: @Sendable () -> Void)
    private let pending = Mutex<[Pending]?>([]) // nil once opened
    private let matches: @Sendable (StubURLProtocol.Seen) -> Bool

    init(matching matches: @escaping @Sendable (StubURLProtocol.Seen) -> Bool = { _ in true }) {
        self.matches = matches
    }

    var waitingCount: Int { pending.withLock { $0?.count ?? 0 } }

    fileprivate func hold(_ request: StubURLProtocol.Seen, respond: @escaping @Sendable () -> Void) -> Bool {
        guard matches(request) else { return false }
        return pending.withLock {
            guard $0 != nil else { return false }
            $0?.append((CFRunLoopGetCurrent(), respond))
            return true
        }
    }

    func open() {
        pending.withLock { pending in
            guard let responses = pending else { return }
            pending = nil
            // Serialize delivery with stopLoading on the protocol's original run loop.
            for (loop, respond) in responses {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, respond)
                CFRunLoopWakeUp(loop)
            }
        }
    }

    func install(host: String, handler: @escaping StubURLProtocol.Handler = { _ in (200, [:], "") }) {
        StubURLProtocol.install(host: host, gate: self, handler: handler)
    }
}

struct UploaderTests {
    private func destination(_ configuration: UploadDestination.Configuration, naming: FileNaming = .original) -> UploadDestination {
        UploadDestination(name: "Test", fileNaming: naming, configuration: configuration)
    }

    @Test func duplicateLegacyHeadersBlockBothRequestsBeforeAnyTraffic() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "duplicate-headers.test"
        let deletion = CustomHTTPSettings.DeletionRequest(urlTemplate: "https://\(host)/delete/{key}")
        let target = destination(.customHTTP(.init(
            requestURL: "https://\(host)/upload", headerNames: ["X-Label", "x-label"], bodyType: .binary, deletionRequest: deletion
        )))
        for field in target.secretFields { try rig.secrets.setSecret("fixture", field: field, of: target.id) }
        let result = UploadResult(link: URL(string: "https://\(host)/picture")!, fileName: "a.png",
                                  deletionCredential: .init(key: "picture", origin: deletion.origin))
        let record = UploadRecord(captureID: nil, date: .now, fileName: result.fileName, destination: target, result: result)
        StubURLProtocol.install(host: host) { _ in (200, [:], "https://\(host)/picture") }
        let expected = UploadError.invalidConfiguration("Two rows have the same name.")
        await #expect(throws: expected) { try await rig.uploader.upload(fileAt: rig.file, to: target) }
        await #expect(throws: expected) { try await rig.uploader.delete(record, from: target) }
        var repeated = target
        repeated.configuration = .customHTTP(.init(requestURL: "https://\(host)/upload", parameterNames: ["tag", "tag"],
                                                   bodyType: .binary, deletionRequest: deletion))
        try rig.secrets.setSecret("fixture", field: SecretField.parameter("tag"), of: repeated.id)
        await #expect(throws: UploadError.invalidConfiguration(CustomHTTPSettings.duplicateParameterIssue)) {
            try await rig.uploader.upload(fileAt: rig.file, to: repeated)
        }
        // Deletion uses the headers but sends no upload query.
        #expect(try repeated.deletionAddress(for: record).path == "/delete/picture")
        #expect(StubURLProtocol.requests(host: host).isEmpty)
    }

    @Test func onlyTransportErrorsAreMapped() {
        #expect(UploadError.from(UploadError.fileUnreadable, host: "h") as? UploadError == .fileUnreadable)
        #expect(UploadError.from(CancellationError(), host: "h") is CancellationError)
        #expect(UploadError.from(URLError(.cancelled), host: "h") is CancellationError)
        #expect(UploadError.from(URLError(.timedOut), host: "h") as? UploadError == .unreachable(host: "h"))
    }

    // MARK: S3

    @Test func s3SignsTheBodyAndTheKeyAsItIsSent() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-a.test"
        var settings = S3Settings(endpoint: URL(string: "https://\(host)")!, region: "auto", bucket: "my-bucket", keyPrefix: "/shots/2026/", publicBaseURL: URL(string: "https://img.example.com/"))
        settings.acl = "public-read"
        let target = destination(.s3(settings))
        try rig.secrets.setSecret("AKIDEXAMPLE", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("secret", field: SecretField.s3SecretAccessKey, of: target.id)
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }

        let name = "CleanShot 2026-10-16 at 14.02.11 微信+a#b.png"
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: name)

        let seen = try #require(StubURLProtocol.requests(host: host).first)
        #expect(seen.method == "PUT")
        #expect(seen.body == rig.content)
        let absolute = seen.url.absoluteString
        let directory = seen.url.deletingLastPathComponent().lastPathComponent
        #expect(UUID(uuidString: directory) != nil)
        #expect(absolute == "https://s3-a.test/my-bucket/shots/2026/\(directory)/CleanShot%202026-10-16%20at%2014.02.11%20%E5%BE%AE%E4%BF%A1%2Ba%23b.png")
        #expect(seen.headers["x-amz-content-sha256"]?.count == 64)
        #expect(seen.headers["x-amz-acl"] == "public-read")
        let authorization = try #require(seen.headers["Authorization"])
        #expect(authorization.contains("Credential=AKIDEXAMPLE/"))
        #expect(authorization.contains("/auto/s3/aws4_request"))
        #expect(authorization.contains("SignedHeaders=host;x-amz-acl;x-amz-content-sha256;x-amz-date,"))
        #expect(seen.headers["Content-Type"] == "image/png")

        // The link encodes the key the way it was stored, under the public base.
        #expect(result.link.absoluteString == "https://img.example.com/shots/2026/\(directory)/CleanShot%202026-10-16%20at%2014.02.11%20%E5%BE%AE%E4%BF%A1%2Ba%23b.png")
        #expect(result.remoteKey == "shots/2026/\(directory)/\(name)")
        #expect(result.fileName == name)
        #expect(rig.resources.isIdle)
    }

    @Test func s3VirtualHostedAddressAndRandomNames() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-b.test"
        let target = destination(.s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk", usesPathStyle: false)), naming: .random)
        try rig.secrets.setSecret("a", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("b", field: SecretField.s3SecretAccessKey, of: target.id)
        StubURLProtocol.install(host: "bk.\(host)") { _ in (200, [:], "") }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "Private name.png")
        #expect(!result.fileName.contains("Private"))
        #expect(result.fileName.hasSuffix(".png"))
        #expect(result.fileName.count == 14)
        #expect(result.link.host() == "bk.\(host)")
        #expect(result.link.path() == "/\(result.fileName)")
    }

    @Test func s3PresignedLinkExpiresAndIsCappedAtSevenDays() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-c.test"
        let settings = S3Settings(endpoint: URL(string: "https://\(host)")!, region: "us-east-1", bucket: "bk", linkStyle: .presigned, presignedExpiry: 30 * 86_400)
        let target = destination(.s3(settings))
        try rig.secrets.setSecret("a", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("b", field: SecretField.s3SecretAccessKey, of: target.id)
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target)
        let query = try #require(result.link.query())
        #expect(query.contains("X-Amz-Expires=604800"))
        #expect(query.contains("X-Amz-Signature="))
        #expect(result.expiresAt != nil)
    }

    /// A link's life is held within what SigV4 allows wherever it is read: signed for, and shown in whole days.
    @Test func aPresignedLinksLifeIsHeldWithinSevenDays() {
        var settings = S3Settings(endpoint: URL(string: "https://s3.test")!, bucket: "bk", presignedExpiry: 30 * 86_400)
        #expect(settings.presignedLifetime == 7 * 86_400 && settings.presignedDays == 7)
        settings.presignedExpiry = 3600
        #expect(settings.presignedLifetime == 3600 && settings.presignedDays == 1)
        settings.presignedExpiry = 0
        #expect(settings.presignedLifetime == 1 && settings.presignedDays == 1)
        settings.presignedDays = 9
        #expect(settings.presignedExpiry == 7 * 86_400)
        settings.presignedDays = 0
        #expect(settings.presignedExpiry == 86_400)
        #expect(S3Settings.presignedDayRange == 1...7)
    }

    @Test func s3ErrorsBecomeTheRightSentences() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-d.test"
        let target = destination(.s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk")))
        try rig.secrets.setSecret("a", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("b", field: SecretField.s3SecretAccessKey, of: target.id)
        for (status, code, expected) in [
            (403, "SignatureDoesNotMatch", UploadError.authRejected(detail: "bad")),
            (404, "NoSuchBucket", UploadError.notFound(detail: "bad")),
            (403, "RequestTimeTooSkewed", UploadError.clockSkew),
            (500, "InternalError", UploadError.server(status: 500, message: "bad")),
        ] {
            StubURLProtocol.install(host: host) { _ in (status, [:], "<Error><Code>\(code)</Code><Message>bad</Message></Error>") }
            await #expect(throws: expected) { try await rig.uploader.upload(fileAt: rig.file, to: target) }
        }
        #expect(rig.resources.isIdle)
    }

    @Test func aMissingSecretIsReportedBeforeAnythingIsSent() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-e.test"
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }
        let target = destination(.s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk")))
        await #expect(throws: UploadError.secretMissing(field: SecretField.s3AccessKeyID)) {
            try await rig.uploader.upload(fileAt: rig.file, to: target)
        }
        #expect(StubURLProtocol.requests(host: host).isEmpty)
    }

    // MARK: WebDAV

    @Test func webDAVMakesMissingFoldersOnAConflictAndTriesAgain() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "dav-a.test"
        let settings = WebDAVSettings(baseURL: URL(string: "https://\(host)/dav/me")!, username: "u", publicBaseURL: URL(string: "https://pub.example.com/s"), keyPrefix: "a/b c")
        let target = destination(.webDAV(settings))
        try rig.secrets.setSecret("pw", field: SecretField.webDAVPassword, of: target.id)
        let collections = Mutex(0)
        StubURLProtocol.install(host: host) { seen in
            if seen.method == "MKCOL" {
                let attempt = collections.withLock { $0 += 1; return $0 }
                if attempt == 1 { return (409, [:], "") }
                if attempt == 2 { return (405, [:], "") }
            }
            return (201, [:], "")
        }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "x y.png")
        let seen = StubURLProtocol.requests(host: host)
        try #require(seen.map(\.method) == ["MKCOL", "MKCOL", "MKCOL", "MKCOL", "PUT"])
        let directory = seen[0].url.lastPathComponent
        #expect(UUID(uuidString: directory) != nil)
        #expect(seen[1].url.path(percentEncoded: true) == "/dav/me/a/")
        #expect(seen[2].url.path(percentEncoded: true) == "/dav/me/a/b%20c/")
        #expect(seen[3].url == seen[0].url)
        #expect(seen[4].url.path(percentEncoded: true) == "/dav/me/a/b%20c/\(directory)/x%20y.png")
        #expect(seen[4].body == rig.content)
        #expect(seen[4].headers["If-None-Match"] == "*")
        #expect(seen[0].headers["Authorization"] == "Basic " + Data("u:pw".utf8).base64EncodedString())
        #expect(result.link.absoluteString == "https://pub.example.com/s/a/b%20c/\(directory)/x%20y.png")
        #expect(result.remoteKey == "a/b c/\(directory)/x y.png")
    }

    @Test func webDAVLinkFallsBackToTheFileAddressAndWrongPasswordsAreRejected() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "dav-b.test"
        let target = destination(.webDAV(WebDAVSettings(baseURL: URL(string: "http://\(host):8080/dav/")!, username: "u")))
        try rig.secrets.setSecret("pw", field: SecretField.webDAVPassword, of: target.id)
        StubURLProtocol.install(host: host) { _ in (204, [:], "") }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "p.png")
        let directory = result.link.deletingLastPathComponent().lastPathComponent
        #expect(UUID(uuidString: directory) != nil)
        #expect(result.link.absoluteString == "http://\(host):8080/dav/\(directory)/p.png")
        StubURLProtocol.install(host: host) { _ in (401, [:], "") }
        await #expect(throws: UploadError.authRejected(detail: nil)) { try await rig.uploader.upload(fileAt: rig.file, to: target) }
    }

    @Test func randomWebDAVNamesStayDirectlyInTheConfiguredFolder() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "dav-random-name.test"
        let target = destination(.webDAV(.init(baseURL: URL(string: "https://\(host)/dav")!, username: "u", keyPrefix: "shots")), naming: .random)
        try rig.secrets.setSecret("pw", field: SecretField.webDAVPassword, of: target.id)
        let puts = Mutex(0)
        StubURLProtocol.install(host: host) { request in
            if request.method == "PUT" {
                let attempt = puts.withLock { $0 += 1; return $0 }
                if attempt == 1 { return (409, [:], "") }
            }
            return (201, [:], "")
        }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "private.png")
        let seen = StubURLProtocol.requests(host: host)
        #expect(seen.map(\.method) == ["PUT", "MKCOL", "PUT"])
        #expect(result.fileName != "private.png" && result.fileName.count == 14)
        #expect(result.remoteKey == "shots/\(result.fileName)")
        #expect(result.link.path() == "/dav/shots/\(result.fileName)")
    }

    @Test(arguments: [403, 405, 409])
    func originalNameNeverFallsBackToTheSharedWebDAVFolder(status: Int) async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "dav-create-\(status).test"
        let target = destination(.webDAV(.init(baseURL: URL(string: "https://\(host)/dav/")!, username: "u", keyPrefix: "shots")))
        try rig.secrets.setSecret("pw", field: SecretField.webDAVPassword, of: target.id)
        StubURLProtocol.install(host: host) { _ in (status, [:], "") }
        await #expect(throws: UploadError.self) { try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "a.png") }
        let seen = StubURLProtocol.requests(host: host)
        #expect(!seen.isEmpty && seen.allSatisfy { $0.method == "MKCOL" })
    }

    @Test(arguments: [false, true])
    func concurrentUploadsKeepTheSameLeafNameButSeparateObjectsAndDeletion(webDAV: Bool) async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = webDAV ? "dav-same-name.test" : "s3-same-name.test"
        let endpoint = URL(string: "https://\(host)")!
        let target = destination(webDAV
            ? .webDAV(.init(baseURL: endpoint, username: "u", keyPrefix: "shots"))
            : .s3(.init(endpoint: endpoint, bucket: "bk", keyPrefix: "shots")))
        for field in target.secretFields { try rig.secrets.setSecret("credential", field: field, of: target.id) }
        let objects = Mutex<[URL: Data]>([:])
        StubURLProtocol.install(host: host) { seen in
            switch seen.method {
            case "MKCOL": return (201, [:], "")
            case "PUT":
                objects.withLock { $0[seen.url] = seen.body }
                return (201, [:], "")
            case "DELETE":
                _ = objects.withLock { $0.removeValue(forKey: seen.url) }
                return (204, [:], "")
            default: return (500, [:], "")
            }
        }
        let second = rig.file.deletingLastPathComponent().appending(path: "other.png")
        let firstBytes = try Uploader.testPicture()
        try firstBytes.write(to: rig.file)
        let source = try #require(CGImageSourceCreateWithData(firstBytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let crop = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 40, height: 25)))
        let secondBytes = try ImageExporter.encoded(crop, as: .png)
        try secondBytes.write(to: second)
        let name = "同名 +.png"
        async let a = rig.uploader.upload(fileAt: rig.file, to: target, originalName: name)
        async let b = rig.uploader.upload(fileAt: second, to: target, originalName: name)
        let (one, two) = try await (a, b)
        #expect(one.link != two.link && one.remoteKey != two.remoteKey)
        #expect(one.fileName == name && two.fileName == name)
        #expect(objects.withLock { $0[one.link] } == firstBytes)
        #expect(objects.withLock { $0[two.link] } == secondBytes)
        let record = UploadRecord(captureID: nil, date: .now, fileName: name, destination: target, result: one)
        try await rig.uploader.delete(record, from: target)
        #expect(objects.withLock { $0[one.link] } == nil)
        #expect(objects.withLock { $0[two.link] } == secondBytes)
    }

    // MARK: Custom HTTP

    @Test func multipartUploadSendsTheArgumentsThenTheFileAndReadsTheLink() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "http-a.test"
        let json = #"""
        {"Version":"16.1.0","RequestURL":"https://http-a.test/up/{filename}?x=1","Headers":{"Authorization":"Bearer TOK"},
         "Body":"MultipartFormData","FileFormName":"image","Arguments":{"album":"A {random:one|two}"},
         "URL":"{json:data.link}","ThumbnailURL":"{json:data.thumb}","DeletionURL":"https://http-a.test/del/{json:data.id}","ErrorMessage":"{json:error}"}
        """#
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        for (field, value) in imported.secrets { try rig.secrets.setSecret(value, field: field, of: imported.destination.id) }
        var target = imported.destination
        target.fileNaming = .original
        StubURLProtocol.install(host: host) { _ in (200, [:], #"{"data":{"link":"https://i.example.com/a.png","thumb":"https://i.example.com/at.png","id":"d9"}}"#) }

        let result = try await rig.uploader.upload(fileAt: rig.file, to: target, originalName: "my shot.png")
        let seen = try #require(StubURLProtocol.requests(host: host).first)
        #expect(seen.url.absoluteString == "https://http-a.test/up/my%20shot.png?x=1")
        #expect(seen.headers["Authorization"] == "Bearer TOK")
        let contentType = try #require(seen.headers["Content-Type"])
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let body = seen.body
        let text = String(decoding: body, as: UTF8.self)
        let albumAt = try #require(text.range(of: "name=\"album\""))
        let fileAt = try #require(text.range(of: "name=\"image\"; filename=\"my shot.png\""))
        #expect(albumAt.lowerBound < fileAt.lowerBound)
        #expect(text.contains("Content-Type: image/png"))
        #expect(text.hasSuffix("\r\n--\(boundary)--\r\n"))
        #expect(body.range(of: rig.content) != nil)
        #expect(result.link.absoluteString == "https://i.example.com/a.png")
        #expect(result.thumbnailURL?.absoluteString == "https://i.example.com/at.png")
        #expect(result.deletionURL?.absoluteString == "https://http-a.test/del/d9")
        // The form's temporary copy is gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
    }

    @Test func binaryPutSendsTheFileAsIsAndTheWholeAnswerIsTheLink() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "http-b.test"
        let json = #"{"Version":"16.1.0","RequestMethod":"PUT","RequestURL":"https://http-b.test/f/{filename}","Body":"Binary","Headers":{"X-Token":"t"}}"#
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        for (field, value) in imported.secrets { try rig.secrets.setSecret(value, field: field, of: imported.destination.id) }
        StubURLProtocol.install(host: host) { _ in (200, [:], "https://http-b.test/view/1\n") }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: imported.destination)
        let seen = try #require(StubURLProtocol.requests(host: host).first)
        #expect(seen.method == "PUT")
        #expect(seen.body == rig.content)
        #expect(seen.headers["Content-Type"] == "image/png")
        #expect(result.link.absoluteString == "https://http-b.test/view/1")
    }

    @Test func aServerErrorShowsTheUploadersOwnMessageAndAnAnswerWithoutALinkIsReported() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "http-c.test"
        let json = #"{"Version":"16.1.0","RequestURL":"https://http-c.test/up","Body":"MultipartFormData","FileFormName":"f","URL":"{json:data.link}","ErrorMessage":"{json:error.message}"}"#
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        StubURLProtocol.install(host: host) { _ in (400, [:], #"{"error":{"message":"Invalid image"}}"#) }
        await #expect(throws: UploadError.server(status: 400, message: "Invalid image")) {
            try await rig.uploader.upload(fileAt: rig.file, to: imported.destination)
        }
        StubURLProtocol.install(host: host) { _ in (200, [:], #"{"data":{}}"#) }
        await #expect(throws: UploadError.linkMissing) { try await rig.uploader.upload(fileAt: rig.file, to: imported.destination) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
    }

    // MARK: Names, cancellation, jobs

    @Test func namesAreRandomUnlessAskedForTheOriginal() {
        let url = URL(fileURLWithPath: "/tmp/UUID-1234.PNG")
        let random = UploadNaming.name(for: url, originalName: "CleanShot 2026-10-16 at 14.02.11.png", naming: .random)
        #expect(random.count == 14 && random.hasSuffix(".png"))
        #expect(random.dropLast(4).allSatisfy { $0.isLowercase || $0.isNumber })
        #expect(UploadNaming.name(for: url, originalName: "a/b:c.png", naming: .original) == "a-b:c.png")
        #expect(UploadNaming.name(for: url, originalName: nil, naming: .original) == "UUID-1234.PNG")
        var generator = SystemRandomNumberGenerator()
        #expect(UploadNaming.randomName(extension: "", using: &generator).count == 10)
    }

    @Test func cancellingStopsTheUploadAndLeavesNothingBehind() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "http-d.test"
        let json = #"{"Version":"16.1.0","RequestURL":"https://http-d.test/up","Body":"MultipartFormData","FileFormName":"f"}"#
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        StubURLProtocol.install(host: host) { _ in (200, [:], "https://http-d.test/x") }
        let task = Task { try await rig.uploader.upload(fileAt: rig.file, to: imported.destination) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temporary.path()).isEmpty)
        #expect(rig.resources.isIdle)
    }

    @MainActor
    @Test func aJobReportsItsOutcome() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        let host = "s3-f.test"
        let target = destination(.s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk")))
        try rig.secrets.setSecret("a", field: SecretField.s3AccessKeyID, of: target.id)
        try rig.secrets.setSecret("b", field: SecretField.s3SecretAccessKey, of: target.id)
        StubURLProtocol.install(host: host) { _ in (200, [:], "") }
        let job = UploadJob(fileURL: rig.file, destination: target, uploader: rig.uploader)
        #expect(job.state == .waiting)
        job.start()
        let state = await job.finish()
        guard case .finished(let result) = state else { Issue.record("state \(state)"); return }
        #expect(result.link.host() == host)

        let failing = UploadJob(fileURL: rig.file, destination: destination(.s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "bk"))), uploader: rig.uploader)
        failing.start()
        let failed = await failing.finish()
        #expect(failed == .failed(.secretMissing(field: SecretField.s3AccessKeyID)))
    }

    @Test func plainMetadataNeverLeaksSecretsIntoTheDescriptionOfAnError() {
        let error = UploadError.secretMissing(field: "header:Authorization")
        #expect(!(error.errorDescription ?? "").contains("Bearer"))
        #expect(UploadError.fileTooLarge(limit: 5_000_000).errorDescription?.contains("MB") == true)
    }

    @Test func webDAVRequiresPasswordCustomHTTPToleratesBrokenOptionalTemplatesAndHostWithPortNormalizesCase() async throws {
        let rig = try UploadTestRig()
        defer { rig.cleanup() }
        // Missing WebDAV password must fail explicitly rather than sending "user:".
        let davHost = "dav-missing-pw.test"
        let davTarget = destination(.webDAV(WebDAVSettings(baseURL: URL(string: "https://\(davHost)/dav/")!, username: "u")))
        await #expect(throws: UploadError.secretMissing(field: SecretField.webDAVPassword)) {
            try await rig.uploader.upload(fileAt: rig.file, to: davTarget)
        }

        // Broken optional DeletionURL / ThumbnailURL must not fail an upload whose main URL succeeded.
        let httpHost = "http-optional-broken.test"
        let json = #"{"Version":"16.1.0","RequestURL":"https://http-optional-broken.test/up","Body":"MultipartFormData","FileFormName":"f","URL":"{json:url}","DeletionURL":"{xml:/bad}","ThumbnailURL":"{xml:/bad}"}"#
        let imported = try ShareXImporter.importUploader(from: Data(json.utf8))
        StubURLProtocol.install(host: httpHost) { _ in (200, [:], #"{"url":"https://cdn.example.com/ok.png"}"#) }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: imported.destination)
        #expect(result.link.absoluteString == "https://cdn.example.com/ok.png")
        #expect(result.deletionURL == nil)
        #expect(result.thumbnailURL == nil)

        // Uppercase scheme/host normalizes to lowercase and omits default port :443.
        let normalized = Uploader.hostWithPort(of: URL(string: "HTTPS://S3.EXAMPLE.COM:443/bucket")!)
        #expect(normalized == "s3.example.com")
        #expect(Uploader.hostWithPort(of: URL(string: "HTTP://LOCAL.TEST:8080/a")!) == "local.test:8080")
    }
}
