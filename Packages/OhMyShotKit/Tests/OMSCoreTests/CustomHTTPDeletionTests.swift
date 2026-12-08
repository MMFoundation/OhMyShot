import Foundation
import Synchronization
import Testing
@testable import OMSCore

/// A custom server's own deletion request: the credential read from the upload's answer, the address made from it,
/// and the request sent for it with the destination's headers.
struct CustomHTTPDeletionTests {
    private struct Rig {
        let uploader: Uploader
        let secrets: InMemorySecretStore
        let resources: ActiveResources
        let file: URL
    }

    private func rig() throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OMSDeletionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "shot.png")
        try Data((0..<512).map { UInt8($0 % 251) }).write(to: file)
        let secrets = InMemorySecretStore(), resources = ActiveResources()
        let uploader = Uploader(secrets: secrets, resources: resources, sessionConfiguration: StubURLProtocol.configuration, temporaryDirectory: directory)
        return Rig(uploader: uploader, secrets: secrets, resources: resources, file: file)
    }

    private func host() -> String { "\(UUID().uuidString.lowercased()).test" }

    /// A server on \`host\` that takes the file as the whole body, with an API key in a header and an album in the query.
    private func destination(host: String, deletion: CustomHTTPSettings.DeletionRequest?, secrets: InMemorySecretStore) throws -> UploadDestination {
        let settings = CustomHTTPSettings(
            requestURL: "https://\(host)/upload", parameterNames: ["album"], headerNames: ["X-API-Key"], bodyType: .binary,
            urlTemplate: "{json:data.link}", errorMessageTemplate: "{json:error}", deletionRequest: deletion
        )
        let target = UploadDestination(name: "Host", fileNaming: .original, configuration: .customHTTP(settings))
        try secrets.setSecret("key-fixture", field: SecretField.header("X-API-Key"), of: target.id)
        try secrets.setSecret("holiday", field: SecretField.parameter("album"), of: target.id)
        return target
    }

    private func record(of result: UploadResult, to destination: UploadDestination) -> UploadRecord {
        UploadRecord(captureID: nil, date: .now, fileName: result.fileName, destination: destination, result: result)
    }

    // MARK: The credential

    @Test func theCredentialIsReadFromTheAnswerByItsPath() async throws {
        let rig = try rig()
        let host = host()
        let link = #""link":"https://i.test/a.png""#
        for (path, answer, key) in [
            ("data.delete_hash", #"{"data":{\#(link),"delete_hash":"h4sh"}}"#, "h4sh"),
            (".image_id", #"{"data":{\#(link)},"image_id":"img-1"}"#, "img-1"),
            ("$.data['id']", #"{"data":{\#(link),"id":"x9"}}"#, "x9"),
            ("files[0].id", #"{"data":{\#(link)},"files":[{"id":"first"},{"id":"last"}]}"#, "first"),
            ("files[-1].id", #"{"data":{\#(link)},"files":[{"id":"first"},{"id":"last"}]}"#, "last"),
            ("data.id", #"{"data":{\#(link),"id":4217}}"#, "4217"),
            ("data.id", #"{"data":{\#(link),"id":"  padded  "}}"#, "padded"),
            ("", #"{"data":{\#(link)}}"#, "https://i.test/a.png"),
        ] {
            let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete/{key}", credentialPath: path), secrets: rig.secrets)
            StubURLProtocol.install(host: host) { _ in (200, [:], answer) }
            let result = try await rig.uploader.upload(fileAt: rig.file, to: target)
            #expect(result.deletionCredential == DeletionCredential(key: key, origin: URL(string: "https://\(host)")), "\(path)")
            #expect(record(of: result, to: target).removal == .request, "\(path)")
        }
    }

    @Test func anAnswerWithoutTheCredentialStillUploadsAndSaysWhyItCantBeDeleted() async throws {
        let rig = try rig()
        let host = host()
        let link = #""link":"https://i.test/a.png""#
        let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete/{key}", credentialPath: "data.delete_hash"), secrets: rig.secrets)
        for answer in [
            #"{"data":{\#(link)}}"#,
            #"{"data":{\#(link),"delete_hash":null}}"#,
            #"{"data":{\#(link),"delete_hash":""}}"#,
            #"{"data":{\#(link),"delete_hash":true}}"#,
            #"{"data":{\#(link),"delete_hash":{"id":"1"}}}"#,
            #"{"data":{\#(link),"delete_hash":["1"]}}"#,
            #"{"data":{\#(link),"delete_hash":".."}}"#,
            // The server echoed the API key the upload carried: it is no deletion credential, and isn't kept.
            #"{"data":{\#(link),"delete_hash":"key-fixture"}}"#,
        ] {
            StubURLProtocol.install(host: host) { _ in (200, [:], answer) }
            let result = try await rig.uploader.upload(fileAt: rig.file, to: target)
            #expect(result.link.absoluteString == "https://i.test/a.png")
            #expect(result.deletionCredential == DeletionCredential(key: nil, origin: URL(string: "https://\(host)")), "\(answer)")
            let uploaded = record(of: result, to: target)
            #expect(uploaded.removal == nil)
            await #expect(throws: UploadError.deletionCredentialMissing) { try await rig.uploader.delete(uploaded, from: target) }
            #expect(StubURLProtocol.requests(host: host).allSatisfy { $0.url.path() == "/upload" })
        }
        #expect(!(UploadError.deletionCredentialMissing.errorDescription ?? "").isEmpty)
        #expect(rig.resources.isIdle)
    }

    @Test func aDestinationWithoutADeletionRequestKeepsNoCredential() async throws {
        let rig = try rig()
        let host = host()
        let target = try destination(host: host, deletion: nil, secrets: rig.secrets)
        StubURLProtocol.install(host: host) { _ in (200, [:], #"{"data":{"link":"https://i.test/a.png","delete_hash":"h"}}"#) }
        let result = try await rig.uploader.upload(fileAt: rig.file, to: target)
        #expect(result.deletionCredential == nil)
        let uploaded = record(of: result, to: target)
        #expect(uploaded.removal == nil)
        await #expect(throws: UploadError.self) { try await rig.uploader.delete(uploaded, from: target) }
        #expect(StubURLProtocol.requests(host: host).count == 1)
    }

    // MARK: The address

    @Test func theCredentialIsPercentEncodedIntoTheAddress() throws {
        let path = CustomHTTPSettings.DeletionRequest(urlTemplate: "https://api.test/v1/delete/{key}")
        #expect(try path.address(for: "a/b c?&=#ü+%").absoluteString == "https://api.test/v1/delete/a%2Fb%20c%3F%26%3D%23%C3%BC%2B%25")
        #expect(try path.address(for: "../../admin").absoluteString == "https://api.test/v1/delete/..%2F..%2Fadmin")
        let query = CustomHTTPSettings.DeletionRequest(urlTemplate: " https://api.test/delete?url={key}&kind=image ")
        #expect(try query.address(for: "https://i.test/a b.png").absoluteString == "https://api.test/delete?url=https%3A%2F%2Fi.test%2Fa%20b.png&kind=image")
        #expect(query.origin == URL(string: "https://api.test"))
        let twice = CustomHTTPSettings.DeletionRequest(urlTemplate: "https://api.test:8443/{key}/remove?id={key}")
        #expect(try twice.address(for: "k 1").absoluteString == "https://api.test:8443/k%201/remove?id=k%201")
        #expect(twice.origin == URL(string: "https://api.test:8443"))
    }

    @Test func theServersAnswerNeverChoosesWhereTheRequestGoes() {
        // The credential is percent-encoded, so it can't be the address or name its server: the person writes those.
        for template in ["{key}", "https://{key}.api.test/delete", "https://api.test{key}/delete", "{key}/delete", "https://api.test:{key}/delete"] {
            let request = CustomHTTPSettings.DeletionRequest(urlTemplate: template)
            #expect(throws: UploadError.self, "\(template)") { try request.address(for: "https://evil.test/x") }
            #expect(throws: UploadError.self, "\(template)") { try request.address(for: "8080") }
            #expect(request.issue != nil, "\(template)")
        }
        for template in ["ftp://api.test/{key}", "https://user:pass@api.test/{key}", "https://api.test/{key}#top", "https://api.test/{key}?token={token}"] {
            let request = CustomHTTPSettings.DeletionRequest(urlTemplate: template)
            #expect(throws: UploadError.self, "\(template)") { try request.address(for: "abc") }
            #expect(request.issue != nil, "\(template)")
        }
    }

    @Test func aDeletionRequestIsCheckedAsItIsSetUp() {
        func issue(_ template: String, _ path: String = "") -> String? {
            CustomHTTPSettings.DeletionRequest(urlTemplate: template, credentialPath: path).issue
        }
        #expect(issue("https://api.test/delete/{key}") == nil)
        #expect(issue("https://api.test/delete/{key}", ".image_id") == nil)
        #expect(issue("https://api.test/delete?hash={key}", "data.files[0]['delete hash']") == nil)
        let address = issue("https://api.test/delete")
        #expect(address != nil)
        #expect(issue("{key}") == address)
        #expect(issue("api.test/delete/{key}") == address)
        // PicOne's {token} has no counterpart: a token goes in a header, which the request carries.
        let token = issue("https://api.test/delete/{key}?token={token}")
        #expect(token != nil && token != address)
        #expect(issue("https://api.test/delete/{json:id}") == token)
        #expect(issue("https://api.test/delete/{key}", "items[*].id") == ShareXTemplateError.unsupportedJSONPath("items[*].id").localizedDescription)
        #expect(issue("https://api.test/delete/{key}", "{json:data.id}") == ShareXTemplateError.unsupportedJSONPath("{json:data.id}").localizedDescription)
    }

    // MARK: The request

    @Test func theRequestCarriesTheMethodAndTheHeadersAndNothingElse() async throws {
        let rig = try rig()
        let uploadHost = host(), deleteHost = host()
        for method in CustomHTTPSettings.DeletionRequest.Method.allCases {
            let target = try destination(
                host: uploadHost, deletion: .init(method: method, urlTemplate: "https://\(deleteHost)/api/v1/delete/{key}?confirm=1", credentialPath: "image_id"),
                secrets: rig.secrets
            )
            StubURLProtocol.install(host: uploadHost) { _ in (200, [:], #"{"data":{"link":"https://i.test/a.png"},"image_id":"id 7/8"}"#) }
            StubURLProtocol.install(host: deleteHost) { _ in (204, [:], "") }
            let uploaded = record(of: try await rig.uploader.upload(fileAt: rig.file, to: target), to: target)
            try await rig.uploader.delete(uploaded, from: target)

            let seen = try #require(StubURLProtocol.requests(host: deleteHost).first)
            #expect(StubURLProtocol.requests(host: deleteHost).count == 1)
            #expect(seen.method == method.rawValue)
            #expect(seen.url.absoluteString == "https://\(deleteHost)/api/v1/delete/id%207%2F8?confirm=1")
            #expect(seen.headers["X-API-Key"] == "key-fixture")
            // The upload's query parameters and its file are not part of a deletion.
            #expect(!seen.url.absoluteString.contains("holiday"))
            #expect(seen.body.isEmpty)
        }
        #expect(rig.resources.isIdle)
    }

    @Test func theFilesOwnLinkCanBeTheCredential() async throws {
        let rig = try rig()
        let host = host()
        let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete?url={key}"), secrets: rig.secrets)
        StubURLProtocol.install(host: host) { seen in
            seen.url.path() == "/upload" ? (200, [:], #"{"data":{"link":"https://cdn.test/s/a.png?v=2&x=y"}}"#) : (200, [:], #"{"ok":true}"#)
        }
        let uploaded = record(of: try await rig.uploader.upload(fileAt: rig.file, to: target), to: target)
        #expect(uploaded.deletionCredential?.key == "https://cdn.test/s/a.png?v=2&x=y")
        try await rig.uploader.delete(uploaded, from: target)
        let deletion = try #require(StubURLProtocol.requests(host: host).last)
        #expect(deletion.method == "DELETE")
        #expect(deletion.url.absoluteString == "https://\(host)/delete?url=https%3A%2F%2Fcdn.test%2Fs%2Fa.png%3Fv%3D2%26x%3Dy")
    }

    @Test func httpFailuresBecomeTheUsualSentences() async throws {
        let rig = try rig()
        let host = host()
        let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete/{key}", credentialPath: "id"), secrets: rig.secrets)
        let uploaded = record(
            of: UploadResult(link: URL(string: "https://i.test/a.png")!, fileName: "a.png",
                             deletionCredential: DeletionCredential(key: "abc", origin: URL(string: "https://\(host)"))),
            to: target
        )
        for (status, body, expected) in [
            (401, #"{"error":"bad key"}"#, UploadError.authRejected(detail: "bad key")),
            (403, "", UploadError.authRejected(detail: nil)),
            // A 404 is not taken for "already gone": the address may be wrong, and the file still there.
            (404, #"{"error":"no such image"}"#, UploadError.server(status: 404, message: "no such image")),
            (500, "oops", UploadError.server(status: 500, message: nil)),
        ] {
            StubURLProtocol.install(host: host) { _ in (status, [:], body) }
            await #expect(throws: expected, "\(status)") { try await rig.uploader.delete(uploaded, from: target) }
        }
        // A redirect isn't followed, and doesn't count as a deletion.
        StubURLProtocol.install(host: host) { _ in (302, [:], "") }
        do {
            try await rig.uploader.delete(uploaded, from: target)
            Issue.record("A redirect counted as a deletion.")
        } catch UploadError.invalidConfiguration(_) {}
        #expect(StubURLProtocol.requests(host: host).map(\.url.absoluteString) == ["https://\(host)/delete/abc"])
        #expect(rig.resources.isIdle)
    }

    @Test func nothingIsSentWhenTheDestinationNoLongerMatchesTheUpload() async throws {
        let rig = try rig()
        let host = host()
        let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete/{key}"), secrets: rig.secrets)
        StubURLProtocol.install(host: host) { _ in (204, [:], "") }
        let uploaded = record(
            of: UploadResult(link: URL(string: "https://i.test/a.png")!, fileName: "a.png",
                             deletionCredential: DeletionCredential(key: "abc", origin: URL(string: "https://\(host)"))),
            to: target
        )
        func changed(_ deletion: CustomHTTPSettings.DeletionRequest?) -> UploadDestination {
            guard case .customHTTP(var settings) = target.configuration else { return target }
            settings.deletionRequest = deletion
            var destination = target
            destination.configuration = .customHTTP(settings)
            return destination
        }
        // Sent to another server now, the credential could name another file there.
        await #expect(throws: UploadError.storageChanged) { try await rig.uploader.delete(uploaded, from: changed(.init(urlTemplate: "https://other.test/delete/{key}"))) }
        var elsewhere = target
        elsewhere.id = UUID()
        await #expect(throws: UploadError.storageChanged) { try await rig.uploader.delete(uploaded, from: elsewhere) }
        await #expect(throws: UploadError.self) { try await rig.uploader.delete(uploaded, from: changed(nil)) }
        await #expect(throws: UploadError.self) { try await rig.uploader.delete(uploaded, from: changed(.init(urlTemplate: "https://\(host)/delete/{key}?t={token}"))) }
        let s3 = UploadDestination(id: target.id, name: "Host", configuration: .s3(S3Settings(endpoint: URL(string: "https://\(host)")!, bucket: "b")))
        await #expect(throws: UploadError.self) { try await rig.uploader.delete(uploaded, from: s3) }
        rig.secrets.removeSecret(SecretField.header("X-API-Key"), of: target.id)
        await #expect(throws: UploadError.secretMissing(field: SecretField.header("X-API-Key"))) { try await rig.uploader.delete(uploaded, from: target) }
        #expect(StubURLProtocol.requests(host: host).isEmpty)
        // A path fixed on the same server still deletes what was uploaded before.
        try rig.secrets.setSecret("key-fixture", field: SecretField.header("X-API-Key"), of: target.id)
        try await rig.uploader.delete(uploaded, from: changed(.init(method: .post, urlTemplate: "https://\(host)/api/v2/files/{key}/delete")))
        #expect(StubURLProtocol.requests(host: host).map { "\($0.method) \($0.url.path())" } == ["POST /api/v2/files/abc/delete"])
    }

    @Test func aTestUploadIsDeletedWithTheRequest() async throws {
        let rig = try rig()
        let host = host()
        let target = try destination(host: host, deletion: .init(urlTemplate: "https://\(host)/delete/{key}", credentialPath: "data.id"), secrets: rig.secrets)
        StubURLProtocol.install(host: host) { seen in
            seen.url.path() == "/upload" ? (200, [:], #"{"data":{"link":"https://i.test/t.png","id":"t1"}}"#) : (200, [:], "")
        }
        _ = try await rig.uploader.testUpload(to: target)
        #expect(StubURLProtocol.requests(host: host).map { "\($0.method) \($0.url.path())" } == ["POST /upload", "DELETE /delete/t1"])

        StubURLProtocol.install(host: host) { _ in (200, [:], #"{"data":{"link":"https://i.test/t.png"}}"#) }
        do {
            _ = try await rig.uploader.testUpload(to: target)
            Issue.record("A probe whose answer had no credential was reported removed.")
        } catch let failure as Uploader.TestCleanupFailure {
            #expect(failure.uploaded.link.absoluteString == "https://i.test/t.png")
            #expect(failure.reason == UploadError.deletionCredentialMissing.localizedDescription)
        }
        #expect(StubURLProtocol.requests(host: host).map(\.method) == ["POST"])

        let keeps = try destination(host: host, deletion: nil, secrets: rig.secrets)
        StubURLProtocol.install(host: host) { _ in (200, [:], #"{"data":{"link":"https://i.test/t.png","id":"t1"}}"#) }
        _ = try await rig.uploader.testUpload(to: keeps)
        #expect(StubURLProtocol.requests(host: host).map(\.method) == ["POST"])
    }

    @Test func aDeletionNeverFollowsARedirect() async throws {
        let target = host()
        RedirectingURLProtocol.install(from: "redirect-\(target)", to: URL(string: "https://\(target)/landed")!)
        StubURLProtocol.install(host: target) { _ in (204, [:], "") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingURLProtocol.self, StubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        for method in ["GET", "POST", "DELETE"] {
            var request = URLRequest(url: URL(string: "https://redirect-\(target)/delete/abc")!)
            request.httpMethod = method
            let stopped = try await Transport(session: session, progress: nil, followsRedirects: false).send(request)
            #expect(stopped.status == 302, "\(method)")
            #expect(StubURLProtocol.requests(host: target).isEmpty, "\(method)")
        }
        // An upload's transport still follows one, which is what the deletion's must not do.
        let followed = try await Transport(session: session, progress: nil).send(URLRequest(url: URL(string: "https://redirect-\(target)/view")!))
        #expect(followed.status == 204)
        #expect(StubURLProtocol.requests(host: target).map { $0.url.path() } == ["/landed"])
    }

    // MARK: Import

    @Test func aShareXDeletionURLStaysALinkToOpen() throws {
        // ShareX opens DeletionURL in the browser and sends it nothing; many such addresses ask to confirm on a page,
        // so a request sent there would answer 200 and delete nothing.
        let imported = try ShareXImporter.importUploader(from: Data(ShareXImporterTests.imgur.utf8))
        guard case .customHTTP(let settings) = imported.destination.configuration else { Issue.record("not custom HTTP"); return }
        #expect(settings.deletionURLTemplate == "https://example.com/delete/{json:data.deletehash}")
        #expect(settings.deletionRequest == nil)
        let draft = UploadDestinationDraft(destination: imported.destination, storedSecrets: Set(imported.destination.secretFields))
        #expect(draft.deletionRequestURL.isEmpty && !draft.sendsDeletionRequest)
        #expect(draft.build()?.destination == imported.destination)
    }
}

/// Answers every request to a host with a redirect to an address elsewhere, as a server moved or a hostile one would.
private final class RedirectingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let targets = Mutex<[String: URL]>([:])

    static func install(from host: String, to target: URL) {
        targets.withLock { $0[host] = target }
    }

    override class func canInit(with request: URLRequest) -> Bool { targets.withLock { $0[request.url?.host() ?? ""] != nil } }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let target = Self.targets.withLock({ $0[url.host() ?? ""] }) else { return }
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
        var next = request
        next.url = target
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// How a deletion request is kept: in the destination, in the editor, and in each upload's record.
@MainActor
struct CustomHTTPDeletionStorageTests {
    private let request = CustomHTTPSettings.DeletionRequest(method: .get, urlTemplate: "https://api.test/delete/{key}", credentialPath: "data.hash")

    @Test func settingsAndRecordsWithoutDeletionDecodeAndEncodeAsBefore() throws {
        let plain = CustomHTTPSettings(requestURL: "https://up.test/upload", urlTemplate: "{json:url}")
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!plainJSON.contains("deletionRequest"))
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request))) as? [String: Any])
        #expect(fields["deletionRequest"] != nil)
        fields.removeValue(forKey: "deletionRequest")
        #expect(try JSONDecoder().decode(CustomHTTPSettings.self, from: JSONSerialization.data(withJSONObject: fields)).deletionRequest == nil)

        let destination = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request)))
        #expect(try JSONDecoder().decode(UploadDestination.self, from: JSONEncoder().encode(destination)) == destination)

        let kept = UploadRecord(captureID: UUID(), date: .now, fileName: "a.png", destination: destination, result: UploadResult(
            link: URL(string: "https://i.test/a.png")!, fileName: "a.png", deletionCredential: DeletionCredential(key: "h4sh", origin: request.origin)
        ))
        #expect(try JSONDecoder().decode(UploadRecord.self, from: JSONEncoder().encode(kept)) == kept)
        let missing = UploadRecord(captureID: nil, date: .now, fileName: "a.png", destination: destination, result: UploadResult(
            link: URL(string: "https://i.test/a.png")!, fileName: "a.png", deletionCredential: DeletionCredential(key: nil, origin: request.origin)
        ))
        let missingAgain = try JSONDecoder().decode(UploadRecord.self, from: JSONEncoder().encode(missing))
        #expect(missingAgain == missing && missingAgain.removal == nil)

        // A record from before deletion credentials existed.
        let none = UploadRecord(captureID: nil, date: .now, fileName: "a.png", destination: destination,
                                result: UploadResult(link: URL(string: "https://i.test/a.png")!, deletionURL: URL(string: "https://i.test/del/1"), fileName: "a.png"))
        let noneJSON = try JSONEncoder().encode(none)
        #expect(!String(decoding: noneJSON, as: UTF8.self).contains("deletionCredential"))
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        old.removeValue(forKey: "deletionCredential")
        let legacy = try JSONDecoder().decode(UploadRecord.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy.deletionCredential == nil && legacy.link == kept.link && legacy.removal == nil)
    }

    @Test func recordsKeepTheirCredentialAcrossARelaunch() {
        let file = FileManager.default.temporaryDirectory.appending(path: "OMSDeletionRecords-\(UUID().uuidString)/Uploads.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let destination = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request)))
        // Whole seconds, as the file keeps dates.
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let record = UploadRecord(captureID: UUID(), date: date, fileName: "a.png", destination: destination, result: UploadResult(
            link: URL(string: "https://i.test/a.png")!, fileName: "a.png", deletionCredential: DeletionCredential(key: "h4sh", origin: request.origin)
        ))
        UploadRecordStore(fileURL: file).add(record)
        let again = UploadRecordStore(fileURL: file)
        #expect(again.records == [record])
        #expect(again.removable(for: record.captureID!)?.deletionCredential?.key == "h4sh")
    }

    @Test func deletingAFileForgetsEveryUploadWithItsCredential() {
        let store = UploadRecordStore(fileURL: nil)
        let destination = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request)))
        let other = UploadDestination(name: "Other", configuration: destination.configuration)
        func record(_ key: String?, to target: UploadDestination = destination, link: URL? = nil) -> UploadRecord {
            UploadRecord(captureID: UUID(), date: .now, fileName: "a.png", destination: target, result: UploadResult(
                link: URL(string: "https://i.test/a.png")!, deletionURL: link, fileName: "a.png", deletionCredential: DeletionCredential(key: key, origin: request.origin)
            ))
        }
        let first = record("same"), second = record("same"), different = record("else"), elsewhere = record("same", to: other), none = record(nil)
        for item in [first, second, different, elsewhere, none] { store.add(item) }
        #expect(Set(store.forgetDeleted(second).map(\.id)) == [first.id, second.id])
        #expect(Set(store.records.map(\.id)) == [different.id, elsewhere.id, none.id])
        #expect(store.forgetDeleted(none).map(\.id) == [none.id])

        // A credential is deleted with a request; without one, a deletion link is opened, if the server gave one.
        let address = URL(string: "https://i.test/del/1")!
        #expect(record("k", link: address).removal == .request)
        #expect(record(nil, link: address).removal == .openAddress(address))
        #expect(record(nil).removal == nil)
    }

    @Test func aRecordWrittenOutNeverShowsItsCredential() {
        let destination = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request)))
        func record(_ key: String?) -> UploadRecord {
            UploadRecord(captureID: nil, date: .now, fileName: "a.png", destination: destination, result: UploadResult(
                link: URL(string: "https://i.test/a.png")!, fileName: "a.png", deletionCredential: DeletionCredential(key: key, origin: request.origin)
            ))
        }
        let kept = record("s3cr3t-h4sh")
        #expect(!String(describing: kept).contains("s3cr3t-h4sh"))
        #expect("\(kept.deletionCredential!)" == "kept")
        #expect("\(record(nil).deletionCredential!)" == "missing")
    }

    @Test func anUploadWithoutItsCredentialDoesNotHideAnOlderOneThatCanBeDeleted() {
        let store = UploadRecordStore(fileURL: nil)
        let destination = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(requestURL: "https://up.test/upload", deletionRequest: request)))
        let capture = UUID()
        func record(_ key: String?, secondsAgo: TimeInterval) -> UploadRecord {
            UploadRecord(captureID: capture, date: .now.addingTimeInterval(-secondsAgo), fileName: "a.png", destination: destination, result: UploadResult(
                link: URL(string: "https://i.test/a.png")!, fileName: "a.png", deletionCredential: DeletionCredential(key: key, origin: request.origin)
            ))
        }
        let older = record("h4sh", secondsAgo: 60), newer = record(nil, secondsAgo: 0)
        store.add(older)
        store.add(newer)
        #expect(store.latest(for: capture)?.id == newer.id)
        #expect(store.removable(for: capture)?.id == older.id)
    }

    @Test func theEditorSetsUpTheRequestAndChecksIt() throws {
        var draft = UploadDestinationDraft(kind: .customHTTP)
        draft.requestURL = "https://up.test/upload"
        draft.deletionCredentialPath = "data.hash"
        #expect(!draft.sendsDeletionRequest)
        // Without an address there is no request, and the credential path goes with it.
        guard case .customHTTP(let none)? = draft.build()?.destination.configuration else { Issue.record("no destination"); return }
        #expect(none.deletionRequest == nil)

        draft.deletionRequestURL = "  https://api.test/delete/{key}  "
        draft.deletionMethod = .post
        draft.deletionCredentialPath = " .image_id "
        #expect(draft.sendsDeletionRequest && draft.firstIssue() == nil)
        let built = try #require(draft.build())
        guard case .customHTTP(let settings) = built.destination.configuration else { Issue.record("not custom HTTP"); return }
        #expect(settings.deletionRequest == .init(method: .post, urlTemplate: "https://api.test/delete/{key}", credentialPath: ".image_id"))
        #expect(built.secrets.isEmpty)

        let reopened = UploadDestinationDraft(destination: built.destination, storedSecrets: [])
        #expect(reopened.deletionMethod == .post && reopened.deletionRequestURL == "https://api.test/delete/{key}" && reopened.deletionCredentialPath == ".image_id")
        #expect(reopened.build()?.destination == built.destination)

        for (address, path) in [("https://api.test/delete", ""), ("{key}", ""), ("https://api.test/{key}?token={token}", ""), ("https://api.test/{key}", "a..b")] {
            var broken = draft
            broken.deletionRequestURL = address
            broken.deletionCredentialPath = path
            #expect(broken.firstIssue() != nil, "\(address) \(path)")
            #expect(broken.build() == nil)
        }
        var s3 = UploadDestinationDraft(kind: .amazonS3)
        s3.deletionRequestURL = "https://api.test/delete/{key}"
        #expect(!s3.sendsDeletionRequest)
    }

    @Test func aBrokenRequestIsNotSavedAndAGoodOneIsSavedWithoutSecrets() throws {
        let suite = "OMSDeletionStore-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let broken = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(
            requestURL: "https://up.test/upload", deletionRequest: .init(urlTemplate: "{key}", credentialPath: "data.url")
        )))
        #expect(throws: UploadError.self) { try store.save(broken) }
        #expect(store.destinations.isEmpty)

        let good = UploadDestination(name: "Host", configuration: .customHTTP(CustomHTTPSettings(
            requestURL: "https://up.test/upload", headerNames: ["X-API-Key"], deletionRequest: request
        )))
        try store.save(good, secrets: [SecretField.header("X-API-Key"): "key-fixture"])
        let saved = String(decoding: try #require(defaults.data(forKey: "uploadDestinations")), as: UTF8.self)
        #expect(saved.contains("data.hash") && !saved.contains("key-fixture"))
        #expect(UploadDestinationStore(defaults: defaults, secrets: secrets).destinations == [good])
    }
}
