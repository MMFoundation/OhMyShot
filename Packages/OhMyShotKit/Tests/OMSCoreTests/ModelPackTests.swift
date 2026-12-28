import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import OMSCore

/// Serves a test's files from its own host name: whole, or from a `Range`, cut off, slowly, or wrong.
final class PackStubProtocol: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        var files: [String: Data] = [:]
        /// Answers every request with this status and no body.
        var status: Int?
        /// Sends the whole file with 200 whatever the request asks.
        var ignoresRange = false
        /// The first this many requests for a file whose path ends so send only this many bytes, then the
        /// connection drops.
        var cutsOff: (path: String, requests: Int, after: Int)?
        /// Sends these bytes in place of the file's.
        var corrupt = false
        /// Waits this long between chunks of 1000 bytes.
        var chunkDelay: Duration?
        /// Sends no more than this many bytes of a file until the limit is cleared, so a test sees a download under way.
        var holdsAfter: Int?
    }

    struct Seen: Sendable {
        var path: String
        var range: String?
    }

    private static let behaviors = Mutex<[String: Behavior]>([:])
    private static let log = Mutex<[String: [Seen]]>([:])
    private let stopped = Atomic<Bool>(false)
    private var streaming: Timer?

    static func install(host: String, _ behavior: Behavior) {
        behaviors.withLock { $0[host] = behavior }
        log.withLock { $0[host] = [] }
    }

    static func change(host: String, _ change: (inout Behavior) -> Void) {
        behaviors.withLock { all in if var behavior = all[host] { change(&behavior); all[host] = behavior } }
    }

    static func requests(host: String) -> [Seen] { log.withLock { $0[host] ?? [] } }

    static func configuration() -> URLSessionConfiguration {
        let configuration = ModelPackDownloader.defaultConfiguration()
        configuration.protocolClasses = [PackStubProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!, host = url.host() ?? ""
        let range = request.value(forHTTPHeaderField: "Range")
        let path = url.path(percentEncoded: false)
        let index: Int = Self.log.withLock { log in
            log[host, default: []].append(Seen(path: path, range: range))
            return log[host]!.filter { $0.path == path }.count
        }
        guard let behavior = Self.behaviors.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if let status = behavior.status {
            respond(status: status, headers: [:], body: Data(), cutAfter: nil, delay: nil)
            return
        }
        let name = String(path.dropFirst())
        guard var file = behavior.files[name] else {
            respond(status: 404, headers: [:], body: Data(), cutAfter: nil, delay: nil)
            return
        }
        if behavior.corrupt { file = Data(file.map { $0 ^ 0x5A }) }
        let cut = behavior.cutsOff.flatMap { path.hasSuffix($0.path) && index <= $0.requests ? $0.after : nil }
        if let range, !behavior.ignoresRange, range.hasPrefix("bytes="), let start = Int(range.dropFirst(6).prefix { $0 != "-" }) {
            guard start < file.count else {
                respond(status: 416, headers: ["Content-Range": "bytes */\(file.count)"], body: Data(), cutAfter: nil, delay: nil)
                return
            }
            let body = file.subdata(in: start ..< file.count)
            respond(status: 206, headers: ["Content-Range": "bytes \(start)-\(file.count - 1)/\(file.count)", "Content-Length": "\(body.count)"], body: body, cutAfter: cut, delay: behavior.chunkDelay)
        } else {
            respond(status: 200, headers: ["Content-Length": "\(file.count)"], body: file, cutAfter: cut, delay: behavior.chunkDelay)
        }
    }

    private func respond(status: Int, headers: [String: String], body: Data, cutAfter: Int?, delay: Duration?) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let sent = cutAfter.map { min($0, body.count) } ?? body.count
        guard let delay else {
            client?.urlProtocol(self, didLoad: body.prefix(sent))
            guard cutAfter != nil else { return finish(cut: false) }
            // A connection drops after what it sent has arrived, as one over a network does.
            let drop = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in self?.finish(cut: true) }
            RunLoop.current.add(drop, forMode: .common)
            streaming = drop
            return
        }
        // Chunks on a timer of the loading thread's run loop, where URL loading wants its client told things.
        let offset = Mutex(0)
        let interval = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        let host = request.url?.host() ?? ""
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self, !stopped.load(ordering: .relaxed) else { return timer.invalidate() }
            let chunk = offset.withLock { start -> Range<Int>? in
                let limit = Self.behaviors.withLock { $0[host]?.holdsAfter } ?? sent
                guard start < limit else { return nil }
                let end = min(start + 1000, sent, limit)
                defer { start = end }
                return start..<end
            }
            guard let chunk else { return }
            client?.urlProtocol(self, didLoad: body.subdata(in: chunk))
            if chunk.upperBound >= sent {
                timer.invalidate()
                finish(cut: cutAfter != nil)
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        streaming = timer
    }

    private func finish(cut: Bool) {
        if cut {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stopped.store(true, ordering: .relaxed)
        streaming?.invalidate()
    }
}

struct ModelPackTests {
    private struct Rig {
        let store: ModelPackStore
        let downloader: ModelPackDownloader
        let resources: ActiveResources
        let files: [String: Data]

        func cleanUp() {
            do { try FileManager.default.removeItem(at: store.root) }
            catch { Issue.record(error) }
        }

        /// `files` with the license every pack carries.
        func licensed(_ files: [String: Data]) -> [String: Data] {
            files.merging(["LICENSE.txt": self.files["LICENSE.txt"]!]) { kept, _ in kept }
        }
    }

    private static func bytes(_ count: Int, seed: UInt8) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func rig(space: Int64? = nil, base: URL = FileManager.default.temporaryDirectory) throws -> Rig {
        let root = base.appending(path: "OMSModelPackTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ModelPackStore(root: root)
        let resources = ActiveResources()
        let downloader = ModelPackDownloader(
            store: store, resources: resources, sessionConfiguration: PackStubProtocol.configuration,
            availableSpace: { _ in space ?? 1 << 40 }
        )
        let files = [
            "LICENSE.txt": Data("Apache License 2.0, and what was changed.".utf8),
            "det.mlpackage/Data/weights/weight.bin": Self.bytes(10_000, seed: 3),
            "rec/model 1.bin": Self.bytes(4321, seed: 9),
        ]
        return Rig(store: store, downloader: downloader, resources: resources, files: files)
    }

    private func pack(
        hosts: [String], files: [String: Data], version: String = "1", id: String = "test-pack",
        revision: String = "abc123", readsEarlier: [String]? = nil
    ) -> ModelPack {
        ModelPack(
            id: id, version: version, name: "Test", summary: "For tests.",
            license: .init(name: "Apache-2.0", file: "LICENSE.txt", url: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!),
            original: URL(string: "https://huggingface.co/PaddlePaddle")!, host: "Test Host",
            mirrors: hosts.map { URL(string: "https://\($0)/org/repo/resolve/\(revision)/")! },
            files: files.keys.sorted().map { ModelPack.File(path: $0, size: Int64(files[$0]!.count), sha256: Self.sha(files[$0]!)) },
            readsEarlier: readsEarlier
        )
    }

    private func installPrevious(_ rig: Rig, host: String, changed: [String: Data] = [:]) async throws -> ModelPack {
        var served = rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }
        for (path, data) in changed { served["org/repo/resolve/def456/\(path)"] = data }
        PackStubProtocol.install(host: host, .init(files: served))
        let old = pack(hosts: [host], files: rig.files, version: "1")
        _ = try await rig.downloader.download(old)
        return old
    }

    @Test func aCancelledDownloadLeavesNoFolderBehind() throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let first = pack(hosts: ["h.test"], files: rig.files)
        let staging = rig.store.downloadFolder(of: first)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("part".utf8).write(to: staging.appending(path: "LICENSE.txt"))
        try rig.store.removeDownload(of: first)
        #expect(!FileManager.default.fileExists(atPath: staging.deletingLastPathComponent().path(percentEncoded: false)))
        // An installed version beside the download stays, and so does its folder.
        let installed = rig.store.folder(of: first)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let second = pack(hosts: ["h.test"], files: rig.files, version: "2")
        try FileManager.default.createDirectory(at: rig.store.downloadFolder(of: second), withIntermediateDirectories: true)
        try rig.store.removeDownload(of: second)
        #expect(FileManager.default.fileExists(atPath: installed.path(percentEncoded: false)))
    }

    // MARK: Listing

    @Test func aListingWithAWayOutOfItsFolderIsRefused() {
        let file = ModelPack.File(path: "a.bin", size: 1, sha256: String(repeating: "a", count: 64))
        func listing(_ files: [ModelPack.File], mirror: String = "https://h.test/x/", license: String = "a.bin") -> ModelPack {
            ModelPack(
                id: "p", version: "1", name: "P", summary: "", license: .init(name: "MIT", file: license, url: URL(string: "https://x.test")!),
                original: URL(string: "https://x.test")!, host: "H", mirrors: [URL(string: mirror)!], files: files
            )
        }
        #expect(listing([file]).problem == nil)
        for path in ["/etc/passwd", "../a.bin", "x/../../a.bin", "x//a.bin", "./a.bin", "~/a.bin", ""] {
            #expect(listing([ModelPack.File(path: path, size: 1, sha256: file.sha256), file]).problem != nil, "\(path)")
        }
        #expect(listing([file, file]).problem != nil)
        #expect(listing([ModelPack.File(path: "a.bin", size: 1, sha256: String(repeating: "A", count: 64))]).problem != nil)
        #expect(listing([ModelPack.File(path: "a.bin", size: 0, sha256: file.sha256)]).problem != nil)
        #expect(listing([file], mirror: "http://h.test/x/").problem != nil)
        #expect(listing([file], mirror: "https://h.test/x").problem != nil)
        #expect(listing([file], license: "LICENSE").problem != nil)
    }

    @Test func modelPacksMatchTheReaderArchitecture() throws {
        let packs = ModelPackCatalog.packs
        #expect(packs.contains(ModelPackCatalog.ppocrV6Small))
        #expect(packs.contains(ModelPackCatalog.ppFormulaNetPlusL))
        let vlm = ModelPackCatalog.paddleOCRVL
        #if arch(arm64)
        #expect(packs.contains(vlm))
        #else
        #expect(!packs.contains(vlm))
        let store = try rig().store
        defer { try? FileManager.default.removeItem(at: store.root) }
        let folder = store.folder(of: vlm)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(store.removeUnused(keeping: packs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #endif
    }

    @Test func everyPackTheBuildOffersIsUsable() {
        for pack in ModelPackCatalog.packs + [ModelPackCatalog.ppocrV6Small, ModelPackCatalog.ppFormulaNetPlusL] {
            #expect(pack.problem == nil, "\(pack.id): \(pack.problem ?? "")")
            #expect(pack.mirrors.first?.host() == "huggingface.co", "\(pack.id) comes from Hugging Face first")
        }
        #expect(Set(ModelPackCatalog.packs.map(\.id)).count == ModelPackCatalog.packs.count)
    }

    @Test func theL2PackIsTheOneUploaded() {
        let pack = ModelPackCatalog.ppocrV6Small
        // Every mirror names a fixed revision, so a file never changes under its address.
        #expect(pack.mirrors.allSatisfy { $0.absoluteString.contains("/resolve/787b19abc12b19a2b3faa3258777a330036ef222/") })
        #expect(pack.version == "2")
        #expect(pack.files.count == 11)
        #expect(pack.size == 15_829_753)
        #expect(Set(["det.mlpackage/Manifest.json", "rec.mlpackage/Manifest.json", "head.bin", "characters.txt", "config.json"]).isSubset(of: pack.files.map(\.path)))
    }

    @Test func theFormulaPackIsTheOneUploaded() {
        let pack = ModelPackCatalog.ppFormulaNetPlusL
        #expect(pack.mirrors.allSatisfy { $0.absoluteString.contains("/resolve/a994339cda5fe6ba90170981219395dfb025332b/") })
        #expect(pack.version == "2")
        #expect(pack.files.count == 13)
        #expect(pack.size == 218_602_440)
        #expect(Set(["encoder.mlpackage/Manifest.json", "decoder.mlpackage/Manifest.json", "layout.mlpackage/Manifest.json", "tokens.txt", "config.json"])
            .isSubset(of: pack.files.map(\.path)))
    }

    @Test func aFileIsFetchedByItsPathUnderTheMirror() {
        let pack = pack(hosts: ["h.test"], files: ["rec/model 1.bin": Data([1])])
        #expect(pack.url(of: pack.files[0], at: pack.mirrors[0]).absoluteString == "https://h.test/org/repo/resolve/abc123/rec/model%201.bin")
    }

    @Test func customMirrorRewritesHuggingFaceFirstAndIgnoresInvalidURLs() {
        let hfPack = pack(hosts: ["huggingface.co"], files: ["LICENSE.txt": Data([1])])
        let original = hfPack.mirrors

        // Nil, empty, or invalid / plain-http values are ignored.
        for bad in [nil, "", "   ", "http://hf-mirror.com", "not a url", "https://user:pass@hf-mirror.com", "https://hf-mirror.com?a=1", "https://hf-mirror.com/a/../b"] {
            #expect(hfPack.resolvedMirrors(customMirror: bad) == original, "\(String(describing: bad))")
        }

        // Valid https mirror is tried first, then falls back to huggingface.co.
        let basic = hfPack.resolvedMirrors(customMirror: "https://hf-mirror.com")
        #expect(basic.map(\.absoluteString) == [
            "https://hf-mirror.com/org/repo/resolve/abc123/",
            "https://huggingface.co/org/repo/resolve/abc123/",
        ])

        // Trailing slashes and whitespace / uppercase scheme & host are normalized.
        let normalized = hfPack.resolvedMirrors(customMirror: "  HTTPS://HF-MIRROR.COM///  ")
        #expect(normalized == basic)

        // Path-prefixed mirror preserves its prefix without double slashes.
        let prefixed = hfPack.resolvedMirrors(customMirror: "https://mirror.example.com/hf/")
        #expect(prefixed.map(\.absoluteString) == [
            "https://mirror.example.com/hf/org/repo/resolve/abc123/",
            "https://huggingface.co/org/repo/resolve/abc123/",
        ])

        // Setting huggingface.co itself does not duplicate the entry.
        #expect(hfPack.resolvedMirrors(customMirror: "https://huggingface.co/") == original)

        // Non-HuggingFace mirrors are left untouched.
        let otherPack = pack(hosts: ["other.test"], files: ["LICENSE.txt": Data([1])])
        #expect(otherPack.resolvedMirrors(customMirror: "https://hf-mirror.com") == otherPack.mirrors)
    }

    @Test func customMirrorIsTriedBeforeHuggingFaceDuringDownload() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let mirrorHost = "custom-hf-mirror.test"
        PackStubProtocol.install(host: mirrorHost, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: ["huggingface.co"], files: rig.files)
        let downloader = ModelPackDownloader(
            store: rig.store,
            resources: rig.resources,
            sessionConfiguration: PackStubProtocol.configuration,
            availableSpace: { _ in 1 << 40 },
            customMirror: { "https://\(mirrorHost)/" }
        )

        _ = try await downloader.download(pack)
        #expect(PackStubProtocol.requests(host: mirrorHost).count == pack.files.count)
        #expect(rig.store.receipt(of: pack) != nil)
    }

    @MainActor
    @Test func licenseOrFallbackUsesBundledApache2WhenUnreachable() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-license-offline.test"
        PackStubProtocol.install(host: host, .init(status: 503))
        let pack = pack(hosts: [host], files: rig.files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)

        let offline = try await center.licenseOrFallback(of: pack)
        #expect(offline.isFallback)
        #expect(offline.text.contains("Apache License"))
        #expect(offline.text.contains("SHA-256"))
        // The full generic license through the appendix in App/Acknowledgments.md (Swift Numerics, before its exception).
        let body = try #require(offline.text.split(separator: "\n\n", maxSplits: 1).last)
        #expect(Self.sha(Data(body.utf8)) == "65c6633c2c9effa87f95bfe794d5da07bd3faab2814e4a0a15883e28ec4e543f")

        // Once reachable, the pack's own LICENSE.txt is returned instead of the fallback.
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let live = try await center.licenseOrFallback(of: pack)
        #expect(!live.isFallback)
        #expect(live.text == String(decoding: rig.files["LICENSE.txt"]!, as: UTF8.self))
    }

    // MARK: Downloading

    @Test func aPackComesDownChecksOutAndIsInstalled() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-whole.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        let reports = Mutex<[Int64]>([])
        let receipt = try await rig.downloader.download(pack) { done in reports.withLock { $0.append(done) } }

        #expect(receipt.size == pack.size)
        #expect(rig.store.receipt(of: pack) == receipt)
        for file in pack.files {
            #expect(try Data(contentsOf: rig.store.url(of: file, in: pack)) == rig.files[file.path])
        }
        #expect(!FileManager.default.fileExists(atPath: rig.store.downloadFolder(of: pack).path(percentEncoded: false)))
        let seen = reports.withLock { $0 }
        #expect(seen.last == pack.size)
        #expect(seen.count <= 105)
        #expect(PackStubProtocol.requests(host: host).allSatisfy { $0.range == nil })
        #expect(rig.resources.isIdle)
    }

    @Test func aDownloadCutOffGoesOnFromWhereItStopped() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-cut.test"
        let big = "det.mlpackage/Data/weights/weight.bin"
        let files = rig.licensed([big: rig.files[big]!])
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }, cutsOff: (path: big, requests: 1, after: 3000)))
        let pack = pack(hosts: [host], files: files)

        await #expect(throws: ModelPackError.self) { try await rig.downloader.download(pack) }
        let license = Int64(files["LICENSE.txt"]!.count)
        #expect(rig.store.downloaded(pack) == license + 3000)
        #expect(rig.resources.isIdle)

        _ = try await rig.downloader.download(pack)
        let seen = PackStubProtocol.requests(host: host).filter { $0.path.hasSuffix(big) }
        #expect(seen.map(\.range) == [nil, "bytes=3000-"])
        #expect(try Data(contentsOf: rig.store.url(of: pack.file(big), in: pack)) == files[big])
    }

    @Test func aServerThatIgnoresTheRangeHasTheFileStartedOver() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-norange.test"
        let path = "rec/model 1.bin"
        let files = rig.licensed([path: rig.files[path]!])
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }, ignoresRange: true))
        let pack = pack(hosts: [host], files: files)
        let partial = try leavePartial(of: pack, path, rig: rig, bytes: files[path]!.prefix(1000))

        _ = try await rig.downloader.download(pack)
        #expect(PackStubProtocol.requests(host: host).filter { $0.path.hasSuffix(path) }.map(\.range) == ["bytes=1000-"])
        #expect(try Data(contentsOf: rig.store.url(of: pack.file(path), in: pack)) == files[path])
        #expect(!FileManager.default.fileExists(atPath: partial.path(percentEncoded: false)))
    }

    @Test func aPartialFileThatIsWrongIsCaughtAndFetchedAgain() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-wrongpart.test"
        let path = "rec/model 1.bin"
        let files = rig.licensed([path: rig.files[path]!])
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: files)
        _ = try leavePartial(of: pack, path, rig: rig, bytes: Data(repeating: 7, count: 1000))

        _ = try await rig.downloader.download(pack)
        #expect(PackStubProtocol.requests(host: host).filter { $0.path.hasSuffix(path) }.map(\.range) == ["bytes=1000-", nil])
        #expect(try Data(contentsOf: rig.store.url(of: pack.file(path), in: pack)) == files[path])
    }

    @Test func aFileDamagedTwiceFailsTheDownload() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-damaged.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }, corrupt: true))
        let pack = pack(hosts: [host], files: rig.files)

        await #expect(throws: ModelPackError.damaged(file: pack.files[0].path)) { try await rig.downloader.download(pack) }
        #expect(PackStubProtocol.requests(host: host).count == 2)
        #expect(rig.store.downloaded(pack) == 0)
        #expect(rig.store.receipt(of: pack) == nil)
        #expect(rig.resources.isIdle)
    }

    @Test func theNextMirrorIsTriedWhenOneFails() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let down = "packs-down.test", up = "packs-up.test"
        PackStubProtocol.install(host: down, .init(status: 503))
        PackStubProtocol.install(host: up, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [down, up], files: rig.files)

        _ = try await rig.downloader.download(pack)
        #expect(PackStubProtocol.requests(host: down).count == pack.files.count)
        #expect(PackStubProtocol.requests(host: up).count == pack.files.count)
        #expect(rig.store.receipt(of: pack) != nil)
    }

    @Test func everyMirrorDownIsUnreachable() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-alldown.test"
        PackStubProtocol.install(host: host, .init(status: 404))
        let pack = pack(hosts: [host], files: rig.files)
        await #expect(throws: ModelPackError.unreachable(host: host, reason: "It answered HTTP 404.")) { try await rig.downloader.download(pack) }
    }

    @Test func aDiskTooFullStopsBeforeAnyRequest() async throws {
        let rig = try rig(space: 1000)
        defer { rig.cleanUp() }
        let host = "packs-full.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        await #expect(throws: ModelPackError.notEnoughSpace(needed: pack.size + ModelPackDownloader.spareSpace, available: 1000)) {
            try await rig.downloader.download(pack)
        }
        let staging = try rig.store.prepareDownload(of: pack)
        for (path, bytes) in rig.files { try bytes.write(to: ModelPackStore.place(path, under: staging)) }
        func download(space: Int64) async throws -> ModelPackStore.Receipt {
            try await ModelPackDownloader(
                store: rig.store, resources: rig.resources, sessionConfiguration: PackStubProtocol.configuration,
                availableSpace: { _ in space }
            ).download(pack)
        }
        let reserve = ModelPackDownloader.spareSpace
        await #expect(throws: ModelPackError.notEnoughSpace(needed: reserve, available: reserve - 1)) {
            try await download(space: reserve - 1)
        }
        #expect(try await download(space: reserve).size == pack.size)
        #expect(PackStubProtocol.requests(host: host).isEmpty)
        #expect(rig.resources.isIdle)
    }

    @Test func stoppingADownloadKeepsWhatCameAndItGoesOnLater() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-slow.test"
        let big = "det.mlpackage/Data/weights/weight.bin"
        let files = rig.licensed([big: rig.files[big]!])
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }, chunkDelay: .milliseconds(5), holdsAfter: 2000))
        let pack = pack(hosts: [host], files: files)
        let license = Int64(files["LICENSE.txt"]!.count)

        let downloader = rig.downloader
        try await withThrowingTaskGroup(of: ModelPackStore.Receipt.self) { group in
            group.addTask { try await downloader.download(pack) }
            try await waitUntil { rig.store.downloaded(pack) >= license + 2000 || rig.store.receipt(of: pack) != nil }
            group.cancelAll()
            await #expect(throws: CancellationError.self) { try await group.next() }
        }
        let kept = rig.store.downloaded(pack) - license
        #expect(kept == 2000)
        #expect(rig.resources.isIdle)

        PackStubProtocol.change(host: host) { $0.chunkDelay = nil; $0.holdsAfter = nil }
        _ = try await rig.downloader.download(pack)
        #expect(PackStubProtocol.requests(host: host).last?.range == "bytes=\(kept)-")
        #expect(try Data(contentsOf: rig.store.url(of: pack.file(big), in: pack)) == files[big])
    }

    // MARK: The store

    @Test(arguments: ["/tmp", "/private/tmp"])
    func missingFilesStayInsideEitherTemporaryRootButLinksDoNot(base: String) async throws {
        let rig = try rig(base: URL(filePath: base, directoryHint: .isDirectory))
        defer { rig.cleanUp() }
        let manager = FileManager.default
        let host = "packs-temp-\(UUID().uuidString.lowercased()).test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        let staging = rig.store.downloadFolder(of: pack)
        let outside = rig.store.root.appending(path: "outside")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(ModelPackStore.contains(staging, staging.appending(path: "LICENSE.txt")))
        #expect(!ModelPackStore.contains(staging, staging))
        #expect(!ModelPackStore.contains(staging, staging.appending(path: "../other")))
        #expect(!ModelPackStore.contains(staging, staging.deletingLastPathComponent().appending(path: "1.download-more/file")))

        let link = staging.appending(path: "det.mlpackage")
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(!ModelPackStore.contains(staging, link.appending(path: "Data/weights/weight.bin")))
        #expect(throws: CocoaError.self) { try rig.store.prepareDownload(of: pack) }
        try manager.removeItem(at: link)
        let partial = staging.appending(path: "LICENSE.txt.partial")
        try manager.createSymbolicLink(at: partial, withDestinationURL: outside.appending(path: "missing"))
        await #expect(throws: ModelPackError.self) { try await rig.downloader.download(pack) }
        #expect(PackStubProtocol.requests(host: host).isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
        try manager.removeItem(at: partial)

        let receipt = try await rig.downloader.download(pack)
        #expect(rig.store.receipt(of: pack) == receipt)
    }

    @Test func whatNoListedPackUsesIsRemovedAndAPausedDownloadStays() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-versions.test"
        let old = try await installPrevious(rig, host: host)
        let gone = pack(hosts: [host], files: rig.files, id: "gone-pack")
        _ = try await rig.downloader.download(gone)
        // Version 2 changes the license and the detector; the recognizer it shares with version 1 is carried over.
        var changed = rig.files
        changed["LICENSE.txt"] = Data("Apache License 2.0, and what was changed since.".utf8)
        changed["det.mlpackage/Data/weights/weight.bin"] = Self.bytes(10_000, seed: 4)
        let new = pack(hosts: [host], files: changed, version: "2")
        _ = try leavePartial(of: new, "LICENSE.txt", rig: rig, bytes: Data([1, 2, 3]))

        let removed = rig.store.removeUnused(keeping: [new])
        #expect(Set(removed) == ["gone-pack", "test-pack/1"])
        #expect(rig.store.receipt(of: old) == nil)
        #expect(rig.store.downloaded(new) == 3 + 4321)
        try rig.store.remove(new)
        #expect(rig.store.downloaded(new) == 0)
    }

    @Test func anUpdateDownloadsOnlyWhatChanged() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-update.test"
        var changed = rig.files
        changed["det.mlpackage/Data/weights/weight.bin"] = Self.bytes(10_000, seed: 4)
        changed["layout/weight.bin"] = Self.bytes(2000, seed: 7)
        let old = try await installPrevious(rig, host: host, changed: changed)
        // A file of the old version damaged on the disk since isn't carried over.
        try Data([0]).write(to: rig.store.url(of: old.files.first { $0.path == "rec/model 1.bin" }!, in: old))
        let new = pack(hosts: [host], files: changed, version: "2", revision: "def456")

        rig.store.removeUnused(keeping: [new])
        #expect(rig.store.downloaded(new) == Int64(changed["LICENSE.txt"]!.count))
        _ = try await rig.downloader.download(new)
        let fetched = PackStubProtocol.requests(host: host).filter { $0.path.contains("/def456/") }.map { String($0.path.split(separator: "/def456/").last!) }
        #expect(Set(fetched) == ["det.mlpackage/Data/weights/weight.bin", "layout/weight.bin", "rec/model 1.bin"])
        for file in new.files {
            #expect(try Data(contentsOf: rig.store.url(of: file, in: new)) == changed[file.path])
        }
    }

    @MainActor
    @Test func aLicenseReadButNotAgreedToLeavesThePackAvailable() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-license.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)
        let text = try await center.license(of: pack)
        #expect(text == String(decoding: rig.files["LICENSE.txt"]!, as: UTF8.self))
        await center.refresh()
        #expect(center.state(of: pack) == .available)

        // Agreed to, the download doesn't fetch it again.
        center.download(pack)
        try await waitUntil { if case .installed = center.state(of: pack) { true } else { false } }
        #expect(PackStubProtocol.requests(host: host).filter { $0.path.hasSuffix("LICENSE.txt") }.count == 1)
    }

    // MARK: The center

    @MainActor
    @Test func theCenterDownloadsPausesAndRemoves() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-center.test"
        let big = "det.mlpackage/Data/weights/weight.bin"
        let files = ["LICENSE.txt": rig.files["LICENSE.txt"]!, big: rig.files[big]!]
        // The weights stop at 3000 bytes until released: the download is surely under way when it is paused.
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }, chunkDelay: .milliseconds(5), holdsAfter: 3000))
        let pack = pack(hosts: [host], files: files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)
        #expect(center.state(of: pack) == .available)

        let evidence = { "requests \(PackStubProtocol.requests(host: host).count), downloaded \(rig.store.downloaded(pack)), state \(center.state(of: pack))" }
        center.download(pack)
        defer { center.pause(pack) }
        try await waitUntil({ rig.store.downloaded(pack) >= 3000 }, evidence: evidence)
        center.pause(pack)
        try await waitUntil({ if case .paused = center.state(of: pack) { true } else { false } }, evidence: evidence)
        guard case .paused(let done) = center.state(of: pack) else { Issue.record("not paused"); return }
        #expect(done >= 3000)

        PackStubProtocol.change(host: host) { $0.chunkDelay = nil; $0.holdsAfter = nil }
        var installed: URL?
        center.onInstalled = { _, folder in installed = folder }
        center.download(pack)
        try await waitUntil { if case .installed = center.state(of: pack) { true } else { false } }
        #expect(installed == rig.store.folder(of: pack))
        #expect(center.installedFolder(of: pack) == rig.store.folder(of: pack))

        var removals = 0
        center.onRemoved = { removals += 1 }
        center.remove(pack)
        try await waitUntil { center.state(of: pack) == .available && !FileManager.default.fileExists(atPath: rig.store.folder(of: pack).path(percentEncoded: false)) }
        try await waitUntil { removals == 1 }
        await center.refresh()
        #expect(center.state(of: pack) == .available)
        // Nothing more was there to clear away.
        #expect(removals == 1)
        #expect(rig.resources.isIdle)
    }

    @MainActor
    @Test func anOldVersionClearedAwayIsTold() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-old-version.test"
        let old = try await installPrevious(rig, host: host)
        let new = pack(hosts: [host], files: rig.files, version: "2")
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        var removals = 0
        center.onRemoved = { removals += 1 }
        await center.refresh()
        #expect(removals == 1)
        #expect(rig.store.receipt(of: old) == nil)
        #expect(center.state(of: new) == .updateAvailable(from: "1", carried: new.size))
        #expect(center.availableVersion(of: new) == nil)
        await center.refresh()
        #expect(removals == 1)

        // Updating clears the update-origin marker and installs cleanly.
        center.download(new)
        try await waitUntil { if case .installed = center.state(of: new) { true } else { false } }
        #expect(rig.store.updateOrigin(of: new) == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.store.folder(of: new).appending(path: ModelPackStore.updateOriginName).path(percentEncoded: false)))
    }

    @MainActor
    @Test func aServingVersionCanBeSwitchedThroughoutAnInterruptedUpdate() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let suite = "ServingVersion-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = "packs-switchable.test"
        var changed = rig.files
        changed["det.mlpackage/Data/weights/weight.bin"] = Self.bytes(10_000, seed: 4)
        let old = try await installPrevious(rig, host: host, changed: changed)
        let new = pack(hosts: [host], files: changed, version: "2", revision: "def456", readsEarlier: ["1"])
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        await center.refresh()
        let settings = SettingsStore(defaults: defaults)
        #expect(center.availableVersion(of: new) == old.version)
        PackStubProtocol.change(host: host) { $0.chunkDelay = .milliseconds(5); $0.holdsAfter = 3000 }
        center.download(new)
        defer { center.pause(new) }
        try await waitUntil { rig.store.downloaded(new) > new.size - 10_000 }
        #expect(center.availableVersion(of: new) == old.version)
        settings.setModelPackEnabled(false, for: new.id)
        center.pause(new)
        try await waitUntil { if case .paused = center.state(of: new) { true } else { false } }
        #expect(center.availableVersion(of: new) == old.version)
        let reopened = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        await reopened.refresh()
        let restored = SettingsStore(defaults: defaults)
        #expect(!restored.isModelPackEnabled(new.id) && reopened.availableVersion(of: new) == old.version)
        restored.setModelPackEnabled(true, for: new.id)
        PackStubProtocol.change(host: host) { $0.status = 404; $0.holdsAfter = nil }
        reopened.download(new)
        try await waitUntil { if case .failed = reopened.state(of: new) { true } else { false } }
        #expect(reopened.availableVersion(of: new) == old.version && restored.isModelPackEnabled(new.id))
        reopened.cancel(new)
        try await waitUntil { if case .updateAvailable = reopened.state(of: new) { true } else { false } }
        #expect(reopened.availableVersion(of: new) == old.version)
    }

    @MainActor
    @Test func anEarlierVersionTheBuildReadsStandsInUntilTheUpdateIsInstalled() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-stand-in.test"
        var changed = rig.files
        changed["det.mlpackage/Data/weights/weight.bin"] = Self.bytes(10_000, seed: 4)
        let old = try await installPrevious(rig, host: host, changed: changed)
        let new = pack(hosts: [host], files: changed, version: "2", revision: "def456", readsEarlier: ["1"])
        #expect(new.problem == nil)
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        var removals = 0
        center.onRemoved = { removals += 1 }
        let shared = new.size - 10_000
        await center.refresh()
        // Version 1 stays and is read in version 2's place; the update is offered, what the two share carried over.
        #expect(removals == 0)
        #expect(center.installedFolder(of: new) == rig.store.folder(of: old))
        #expect(center.state(of: new) == .updateAvailable(from: "1", carried: shared))
        await center.refresh()
        #expect(center.installedFolder(of: new) == rig.store.folder(of: old) && center.state(of: new) == .updateAvailable(from: "1", carried: shared))

        // The update cancelled, it is offered again, and version 1 still read.
        center.cancel(new)
        try await waitUntil { center.state(of: new) == .updateAvailable(from: "1", carried: shared) && center.installedFolder(of: new) != nil }
        #expect(center.installedFolder(of: new) == rig.store.folder(of: old))

        // Installed, version 2 is read and version 1 goes.
        center.download(new)
        try await waitUntil { if case .installed = center.state(of: new) { true } else { false } }
        try await waitUntil { removals == 1 }
        #expect(center.installedFolder(of: new) == rig.store.folder(of: new))
        #expect(center.availableVersion(of: new) == new.version)
        #expect(!FileManager.default.fileExists(atPath: rig.store.folder(of: old).path(percentEncoded: false)))
        let fetched = PackStubProtocol.requests(host: host).filter { $0.path.contains("/def456/") }.map { String($0.path.split(separator: "/def456/").last!) }
        #expect(Set(fetched) == ["det.mlpackage/Data/weights/weight.bin"])
    }

    @MainActor
    @Test(arguments: [true, false])
    func rejectingTheWarmingVersionKeepsAnyServingVersion(withEarlier: Bool) async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-reject-warm-\(withEarlier).test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let old = pack(hosts: [host], files: rig.files)
        let new = pack(hosts: [host], files: rig.files, version: "2", readsEarlier: ["1"])
        if withEarlier { _ = try await rig.downloader.download(old) }
        let serving = withEarlier ? rig.store.folder(of: old) : nil
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        var installed = 0, failures = [String]()
        center.onInstalled = { _, _ in installed += 1 }
        center.onFailed = { _, reason in failures.append(reason) }
        center.prepareInstalled = { [weak center] pack, folder in
            guard let center else { return }
            #expect(center.installedFolder(of: pack) == serving)
            #expect(center.availableVersion(of: pack) == (withEarlier ? old.version : nil))
            #expect(folder == rig.store.folder(of: new))
            center.invalidateInstalledPack(pack, at: folder)
        }
        await center.refresh()
        center.download(new)
        try await waitUntil { !failures.isEmpty || installed > 0 }
        guard case .failed(let reason, _) = center.state(of: new) else { Issue.record("Expected repair"); return }
        #expect(installed == 0 && failures == [reason])
        #expect(center.needsRepair(new) && rig.store.receipt(of: new) == nil)
        #expect(center.installedFolder(of: new) == serving)
        #expect(rig.store.downloaded(new) == new.size)

        let reopened = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        #expect(reopened.needsRepair(new))
        await reopened.refresh()
        #expect(reopened.needsRepair(new) && reopened.installedFolder(of: new) == serving)
        let beforeRepair = PackStubProtocol.requests(host: host).count
        reopened.prepareInstalled = { _, _ in }
        reopened.download(new)
        try await waitUntil { if case .installed = reopened.state(of: new) { true } else { false } }
        try await waitUntil { rig.store.receipt(of: old) == nil }
        #expect(!reopened.needsRepair(new) && reopened.installedFolder(of: new) == rig.store.folder(of: new))
        #expect(PackStubProtocol.requests(host: host).count == beforeRepair)
    }

    @MainActor
    @Test func refreshAndOtherCompletedUpdatesKeepTheServingVersionUntilPreparationSucceeds() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-concurrent-updates.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let old = pack(hosts: [host], files: rig.files)
        let new = pack(hosts: [host], files: rig.files, version: "2", readsEarlier: ["1"])
        let otherOld = pack(hosts: [host], files: rig.files, id: "other")
        let otherNew = pack(hosts: [host], files: rig.files, version: "2", id: "other", readsEarlier: ["1"])
        _ = try await rig.downloader.download(old)
        _ = try await rig.downloader.download(otherOld)
        let center = ModelPackCenter(packs: [new, otherNew], store: rig.store, downloader: rig.downloader)
        let (wait, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        center.prepareInstalled = { pack, _ in
            if pack == new { for await _ in wait { break } }
        }
        var removals = 0
        center.onRemoved = { removals += 1 }
        await center.refresh()
        center.download(new)
        try await waitUntil { if case .preparing = center.state(of: new) { true } else { false } }
        let serving = rig.store.folder(of: old)
        #expect(center.installedFolder(of: new) == serving)
        await center.refresh()
        #expect(center.installedFolder(of: new) == serving && removals == 0)
        center.download(otherNew)
        try await waitUntil { removals == 1 }
        #expect(rig.store.receipt(of: otherOld) == nil && rig.store.receipt(of: otherNew) != nil)
        #expect(center.installedFolder(of: new) == serving && rig.store.receipt(of: new) == nil)
        center.invalidateInstalledPack(new, at: rig.store.folder(of: otherNew))
        #expect(center.installedFolder(of: new) == serving)
        resume.finish()
        try await waitUntil { removals == 2 }
        center.invalidateInstalledPack(new, at: serving)
        #expect(rig.store.receipt(of: old) == nil && rig.store.receipt(of: new) != nil)
        #expect(center.installedFolder(of: new) == rig.store.folder(of: new))
    }

    @MainActor
    @Test func aBrokenServingVersionDoesNotInvalidateTheWarmingReplacement() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-reject-serving.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let old = pack(hosts: [host], files: rig.files)
        let new = pack(hosts: [host], files: rig.files, version: "2", readsEarlier: ["1"])
        _ = try await rig.downloader.download(old)
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        center.prepareInstalled = { [weak center] pack, _ in
            guard let center else { return }
            center.invalidateInstalledPack(pack, at: rig.store.folder(of: old))
            #expect(center.installedFolder(of: pack) == nil && rig.store.receipt(of: old) == nil)
        }
        await center.refresh()
        center.download(new)
        try await waitUntil { if case .installed = center.state(of: new) { true } else { false } }
        #expect(!center.needsRepair(new) && center.installedFolder(of: new) == rig.store.folder(of: new))
    }

    @MainActor
    @Test func damagedOrInterruptedUpdatesCannotRetireTheEarlierVersion() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-damaged-update.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let old = pack(hosts: [host], files: rig.files)
        let new = pack(hosts: [host], files: rig.files, version: "2", readsEarlier: ["1"])
        _ = try await rig.downloader.download(old)
        _ = try await rig.downloader.download(new)
        let weights = rig.store.url(of: new.file("rec/model 1.bin"), in: new)
        try FileManager.default.removeItem(at: weights)
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        await center.refresh()
        #expect(center.needsRepair(new) && center.installedFolder(of: new) == rig.store.folder(of: old))
        var installed = false
        center.onInstalled = { _, _ in installed = true }
        center.prepareInstalled = { _, _ in try? FileManager.default.removeItem(at: weights) }
        center.download(new)
        try await waitUntil { if case .failed = center.state(of: new) { true } else { false } }
        #expect(!installed && center.needsRepair(new) && rig.store.receipt(of: new) == nil)
        await center.refresh()
        #expect(center.installedFolder(of: new) == rig.store.folder(of: old))
    }

    @MainActor
    @Test func anEarlierVersionStandingInThatCantBeReadGoes() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-stand-in-broken.test"
        let old = try await installPrevious(rig, host: host)
        let listed = pack(hosts: [host], files: rig.files, version: "2")
        let new = pack(hosts: [host], files: rig.files, version: "2", readsEarlier: ["1"])
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        await center.refresh()
        #expect(center.installedFolder(of: new) == rig.store.folder(of: old))
        center.invalidateInstalledPack(new)
        #expect(center.installedFolder(of: new) == nil)
        #expect(center.availableVersion(of: new) == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.store.folder(of: old).path(percentEncoded: false)))
        // Without `readsEarlier` an earlier version is never read.
        let plain = ModelPackCenter(packs: [listed], store: rig.store, downloader: rig.downloader)
        _ = try await rig.downloader.download(old)
        await plain.refresh()
        #expect(plain.installedFolder(of: listed) == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.store.folder(of: old).path(percentEncoded: false)))
    }

    @MainActor
    @Test func anUpdateWaitingIsFoundWithoutChangingTheDisk() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-waiting.test"
        var changed = rig.files
        changed["det.mlpackage/Data/weights/weight.bin"] = Self.bytes(10_000, seed: 4)
        let old = try await installPrevious(rig, host: host, changed: changed)
        // The changed weights stop at 3000 bytes until released: the update is surely under way when it is paused.
        PackStubProtocol.change(host: host) { $0.chunkDelay = .milliseconds(5); $0.holdsAfter = 3000 }
        let listed = pack(hosts: [host], files: changed, version: "2")
        let new = pack(hosts: [host], files: changed, version: "2", revision: "def456", readsEarlier: ["1"])
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        let disk = { (try? FileManager.default.subpathsOfDirectory(atPath: rig.store.root.path(percentEncoded: false)))?.sorted() ?? [] }
        #expect(await ModelPackCenter(packs: [listed], store: ModelPackStore(root: rig.store.root.appending(path: "empty")), downloader: rig.downloader).waitingUpdates().isEmpty)

        // Version 1 installed and 2 listed: found before Settings has looked, and nothing written meanwhile.
        let before = disk()
        let waiting = ModelPackCenter.WaitingUpdate(pack: new, from: "1", readsMeanwhile: true)
        #expect(await center.waitingUpdates() == [waiting])
        #expect(disk() == before)
        #expect(center.loadState == .unloaded)

        // Once Settings has looked (files carried over, the marker written) it still waits, as Settings says.
        await center.refresh()
        #expect(center.state(of: new) == .updateAvailable(from: "1", carried: new.size - 10_000))
        #expect(await center.waitingUpdates() == [waiting])

        // Started and paused (resuming clears the marker), it still waits: version 1 says what it replaces.
        center.download(new)
        defer { center.pause(new) }
        let big = new.file("det.mlpackage/Data/weights/weight.bin")
        let partial = ModelPackStore.partial(of: ModelPackStore.place(big.path, under: rig.store.downloadFolder(of: new)))
        try await waitUntil {
            if case .downloading = center.state(of: new) { return (ModelPackStore.size(of: partial) ?? 0) >= 3000 }
            return true
        }
        // Give the timer enough ticks to finish an unthrottled transfer before checking the hold.
        try await Task.sleep(for: .milliseconds(60))
        try #require(ModelPackStore.size(of: partial) == 3000)
        center.pause(new)
        try await waitUntil { if case .paused = center.state(of: new) { true } else { false } }
        #expect(rig.store.updateOrigin(of: new) == nil)
        #expect(await center.waitingUpdates() == [waiting])

        // Installed, it waits no more.
        PackStubProtocol.change(host: host) { $0.chunkDelay = nil; $0.holdsAfter = nil }
        center.download(new)
        try await waitUntil { if case .installed = center.state(of: new) { true } else { false } }
        try await waitUntil { rig.store.receipt(of: old) == nil }
        #expect(PackStubProtocol.requests(host: host).last?.range == "bytes=3000-")
        #expect(await center.waitingUpdates().isEmpty)
    }

    @MainActor
    @Test func anUpdateOfAPackWithoutAStandInWaitsAfterItsOldVersionIsCleared() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-waiting-plain.test"
        let old = try await installPrevious(rig, host: host)
        let new = pack(hosts: [host], files: rig.files, version: "2")
        let center = ModelPackCenter(packs: [new], store: rig.store, downloader: rig.downloader)
        let waiting = ModelPackCenter.WaitingUpdate(pack: new, from: "1", readsMeanwhile: false)
        #expect(await center.waitingUpdates() == [waiting])
        // Settings clears version 1 away; the marker it leaves still says what the update replaces.
        await center.refresh()
        #expect(!FileManager.default.fileExists(atPath: rig.store.folder(of: old).path(percentEncoded: false)))
        #expect(await center.waitingUpdates() == [waiting])
        // A pack never installed has no update.
        let other = pack(hosts: [host], files: rig.files, version: "2", id: "other-pack")
        #expect(rig.store.waitingUpdate(of: other) == nil)
    }

    @Test func aWaitingUpdateIsAskedAboutOncePerVersion() {
        let files = ["LICENSE.txt": Data("License".utf8)]
        let first = ModelPackCenter.WaitingUpdate(pack: pack(hosts: ["a.test"], files: files, version: "2", id: "first"), from: "1", readsMeanwhile: true)
        let second = ModelPackCenter.WaitingUpdate(pack: pack(hosts: ["a.test"], files: files, version: "3", id: "second"), from: "2", readsMeanwhile: false)
        let both = [first, second]
        #expect(ModelPackCenter.WaitingUpdate.due(both) { _ in nil } == both)
        #expect(ModelPackCenter.WaitingUpdate.due(both) { $0 == "first" ? "2" : nil } == [second])
        // Asked about an earlier update of the pack, this one is asked about too.
        #expect(ModelPackCenter.WaitingUpdate.due(both) { $0 == "first" ? "1" : "3" } == [first])
    }

    @MainActor
    @Test func preparingStateRunsBeforeInstalled() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-preparing.test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)
        let continuePrepare = Mutex<CheckedContinuation<Void, Never>?>(nil)
        var installedCount = 0
        center.prepareInstalled = { _, _ in
            await withCheckedContinuation { continuation in
                continuePrepare.withLock { $0 = continuation }
            }
        }
        center.onInstalled = { _, _ in installedCount += 1 }

        center.download(pack)
        try await waitUntil { if case .preparing = center.state(of: pack) { true } else { false } }
        #expect(installedCount == 0)
        #expect(center.installedFolder(of: pack) == nil)
        // Refresh while preparing must not overwrite `.preparing`.
        await center.refresh()
        if case .preparing = center.state(of: pack) { } else { Issue.record("expected preparing") }

        let resume = continuePrepare.withLock { current -> CheckedContinuation<Void, Never>? in
            defer { current = nil }
            return current
        }
        resume?.resume()
        try await waitUntil { if case .installed = center.state(of: pack) { true } else { false } }
        #expect(installedCount == 1)
        #expect(center.installedFolder(of: pack) == rig.store.folder(of: pack))
    }

    @MainActor
    @Test(arguments: [true, false])
    func aFailureBeforeTheFirstModelByteSurvivesRefreshUntilCancellation(previewLicense: Bool) async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-failed-first-\(previewLicense).test"
        PackStubProtocol.install(host: host, .init(files: rig.files.mapKeys { "org/repo/resolve/abc123/\($0)" }))
        let pack = pack(hosts: [host], files: rig.files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)
        var reasons = [String]()
        center.onFailed = { _, reason in reasons.append(reason) }
        if previewLicense { _ = try await center.license(of: pack) }
        await center.refresh()
        #expect(center.state(of: pack) == .available)
        PackStubProtocol.change(host: host) { $0.status = 503 }
        center.download(pack)
        try await waitUntil { !reasons.isEmpty }
        let reason = try #require(reasons.first)
        let done = previewLicense ? pack.file("LICENSE.txt").size : 0
        await center.refresh()
        #expect(center.state(of: pack) == .failed(message: reason, done: done))
        #expect(!rig.store.downloadStarted(pack) && reasons.count == 1)
        center.cancel(pack)
        try await waitUntil { center.state(of: pack) == .available }
        await center.refresh()
        #expect(center.state(of: pack) == .available && reasons.count == 1)
    }

    @MainActor
    @Test func aFailedDownloadKeepsItsReasonWhenSettingsLooksAgain() async throws {
        let rig = try rig()
        defer { rig.cleanUp() }
        let host = "packs-failed.test"
        let big = "det.mlpackage/Data/weights/weight.bin"
        let files = rig.licensed([big: rig.files[big]!])
        PackStubProtocol.install(host: host, .init(files: files.mapKeys { "org/repo/resolve/abc123/\($0)" }, cutsOff: (path: big, requests: 1, after: 3000)))
        let pack = pack(hosts: [host], files: files)
        let center = ModelPackCenter(packs: [pack], store: rig.store, downloader: rig.downloader)
        center.download(pack)
        try await waitUntil { if case .failed = center.state(of: pack) { true } else { false } }
        await center.refresh()
        guard case .failed(_, let done) = center.state(of: pack) else { Issue.record("not failed: \(center.state(of: pack))"); return }
        #expect(done == Int64(files["LICENSE.txt"]!.count) + 3000)
    }

    @MainActor
    @Test func aCenterOfferingNothingSaysSo() {
        let center = ModelPackCenter(packs: [], store: ModelPackStore(root: URL(filePath: "/nonexistent")), downloader: ModelPackDownloader(store: ModelPackStore(root: URL(filePath: "/nonexistent"))))
        #expect(center.isEmpty)
    }

    // MARK: Helpers

    private func leavePartial(of pack: ModelPack, _ path: String, rig: Rig, bytes: Data) throws -> URL {
        let staging = rig.store.downloadFolder(of: pack)
        let target = ModelPackStore.place(path, under: staging)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = ModelPackStore.partial(of: target)
        try bytes.write(to: partial)
        return partial
    }

    /// Waits up to a minute; a pass takes a fraction of a second. On a timeout, `evidence` says what was going on.
    private func waitUntil(_ condition: () -> Bool, evidence: () -> String = { "" }) async throws {
        for _ in 0 ..< 6000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "timed out \(evidence())")
    }
}

private extension ModelPack {
    func file(_ path: String) -> File { files.first { $0.path == path }! }
}

private extension Dictionary where Key == String {
    func mapKeys(_ transform: (String) -> String) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}
