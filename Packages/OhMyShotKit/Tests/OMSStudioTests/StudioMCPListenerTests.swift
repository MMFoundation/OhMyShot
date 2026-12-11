import Darwin
import Foundation
import Testing
@testable import OMSStudio

/// Covers the running app's end of the local MCP bridge: turning it off and on, however quickly, and answering
/// `ohmyshot-mcp`. Stopping it, or a client connecting, trapped on the listener's queue while its dispatch handlers
/// inherited the main actor, which quit the app from Settings › Automation (GitHub issue #121).
@MainActor
struct StudioMCPListenerTests {
    /// Lists `count` recordings: enough of them make an answer larger than a Unix socket's 8 KB buffer.
    private final class ListingHost: StudioMCPHost {
        let count: Int

        init(count: Int) {
            self.count = count
        }

        func listProjects() -> [StudioMCPProjectSummary] {
            (0..<count).map { index in
                StudioMCPProjectSummary(
                    id: UUID().uuidString, title: "Take \(index)", duration: 12, pixelWidth: 1920, pixelHeight: 1080,
                    isOpenInStudio: false, hasStudioProject: false, filePath: "/Users/test/Movies/Take \(index).mov"
                )
            }
        }

        func activeDocument(projectID: String?) -> (id: String, document: StudioDocument)? {
            nil
        }

        func openInStudio(projectID: String?, filePath: String?) async throws -> (id: String, document: StudioDocument) {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    /// Held here for each test, as the app holds its bridge: a listener keeps its host weakly.
    private let host = ListingHost(count: 400)
    private let socketURL = FileManager.default.temporaryDirectory.appending(path: "oms-mcp-\(UUID().uuidString.prefix(8)).sock")

    private var socketFileExists: Bool {
        FileManager.default.fileExists(atPath: socketURL.path(percentEncoded: false))
    }

    @Test func turningItOffAndOnQuicklyLeavesTheLatestOneAnswering() async throws {
        for _ in 0..<50 {
            let listener = try #require(StudioMCPListener(socketURL: socketURL, host: host))
            listener.stop()
        }
        let listener = try #require(StudioMCPListener(socketURL: socketURL, host: host))
        defer { listener.stop() }

        #expect(await Self.listedProjectCount(at: socketURL) == 400)
        #expect(socketFileExists)
        #expect(await Self.listedProjectCount(at: socketURL) == 400)
    }

    @Test func anAnswerLargerThanTheSocketBufferArrivesWhole() async throws {
        let listener = try #require(StudioMCPListener(socketURL: socketURL, host: host))
        defer { listener.stop() }

        async let first = Self.listedProjectCount(at: socketURL)
        async let second = Self.listedProjectCount(at: socketURL)
        let counts = await [first, second]
        #expect(counts == [400, 400])
    }

    @Test func aStoppedListenerTurnsClientsAwayAndLeavesALaterOnesSocketAlone() async throws {
        var stopped = StudioMCPListener(socketURL: socketURL, host: host)
        try #require(stopped != nil)
        stopped?.stop()
        #expect(!socketFileExists)
        #expect(await Self.listedProjectCount(at: socketURL) == nil)

        let listener = try #require(StudioMCPListener(socketURL: socketURL, host: host))
        defer { listener.stop() }
        stopped?.stop()
        stopped = nil
        #expect(socketFileExists)
        #expect(await Self.listedProjectCount(at: socketURL) == 400)

        listener.stop()
        #expect(!socketFileExists)
    }

    @Test func aClientThatStallsIsDroppedAndOneThatKeepsUpIsAnsweredWhole() async throws {
        let listener = try #require(StudioMCPListener(socketURL: socketURL, host: host, clientTimeout: .seconds(1)))
        defer { listener.stop() }

        #expect(await Self.hangsUpOnASilentClient(at: socketURL))
        #expect(await Self.listedProjectCount(at: socketURL) == 400)
    }

    /// How many projects the bridge at `socketURL` lists, asked as `ohmyshot-mcp` asks; nil without a whole answer.
    private static func listedProjectCount(at socketURL: URL) async -> Int? {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#
        guard let answer = await send(request, to: socketURL),
              let response = try? JSONDecoder().decode(MCPResponse.self, from: answer),
              let text = response.result?["content"]?.arrayValue?.first?["text"]?.stringValue,
              let listing = try? JSONDecoder().decode(MCPJSONValue.self, from: Data(text.utf8))
        else { return nil }
        return listing["count"]?.intValue
    }

    /// Whether the bridge at `socketURL` hangs up, within 10 seconds, on a client that connects and sends nothing.
    @concurrent private static func hangsUpOnASilentClient(at socketURL: URL) async -> Bool {
        guard let descriptor = connection(to: socketURL) else { return false }
        defer { close(descriptor) }
        var wait = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        return read(descriptor, &byte, 1) == 0
    }

    /// Sends one request line over the socket and reads the answer to its end, off the main actor, which answers it.
    @concurrent private static func send(_ request: String, to socketURL: URL) async -> Data? {
        guard let descriptor = connection(to: socketURL) else { return nil }
        defer { close(descriptor) }

        let line = Array((request + "\n").utf8)
        guard write(descriptor, line, line.count) == line.count else { return nil }
        shutdown(descriptor, SHUT_WR)
        var answer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count <= 0 { break }
            answer.append(contentsOf: chunk[0..<count])
        }
        return answer.isEmpty ? nil : answer
    }

    /// A socket connected to the bridge at `socketURL`, or nil when nothing listens there.
    private nonisolated static func connection(to socketURL: URL) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socketURL.path(percentEncoded: false).utf8CString
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            path.withUnsafeBytes { destination.copyMemory(from: $0) }
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }
}
