import Darwin
import Dispatch
import Foundation
import OMSProcessSupport
import OSLog
import Synchronization

/// The running app's end of the local MCP bridge: a user-only Unix domain socket that `ohmyshot-mcp` connects to,
/// one JSON-RPC request per connection, each answered by `StudioMCPEditEngine` against the host on the main actor.
///
/// Listening starts when it is made and ends with `stop()`, so turning the bridge off and on again makes a new one.
/// It is not tied to the main actor: its dispatch source calls back on the listener's own queue, where a handler
/// that inherited the main actor would trap Swift's isolation check. Stopping removes the socket file at once and
/// leaves closing the descriptor to the source's cancel handler, so a listener made right after keeps its own file.
public nonisolated final class StudioMCPListener: Sendable {
    /// Shared by every listener, so a stopped one's cancel handler runs before a newer one accepts.
    private static let queue = DispatchQueue(label: "io.github.fzlzjerry.ohmyshot.mcp-bridge", qos: .utility)
    private static let maxRequestBytes = 4 * 1024 * 1024

    private let socketPath: String
    private let source: any DispatchSourceRead
    private let stopped = Atomic<Bool>(false)

    /// Listens at `socketURL`, replacing any socket file left there, readable and writable by this user alone. Nil,
    /// with the reason logged, when the socket can't be made. A client's read or write that waits longer than
    /// `clientTimeout` ends its exchange, so a client that stalls gives back its thread and descriptor.
    public init?(socketURL: URL, host: any StudioMCPHost, clientTimeout: Duration = .seconds(10)) {
        let path = socketURL.path(percentEncoded: false)
        try? FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(path)

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            Log.app.error("MCP bridge failed to create Unix socket: errno \(errno, privacy: .public)")
            return nil
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let maxPathLength = MemoryLayout.size(ofValue: address.sun_path)
        let utf8 = path.utf8CString
        guard utf8.count <= maxPathLength else {
            Darwin.close(descriptor)
            Log.app.error("MCP bridge socket path exceeds sun_path limit")
            return nil
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: maxPathLength) { destination in
                for (index, character) in utf8.enumerated() { destination[index] = character }
            }
        }
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.bind(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(descriptor)
            Log.app.error("MCP bridge bind failed: errno \(errno, privacy: .public)")
            return nil
        }
        _ = chmod(path, 0o600)
        guard Darwin.listen(descriptor, 8) == 0 else {
            Darwin.close(descriptor)
            unlink(path)
            Log.app.error("MCP bridge listen failed: errno \(errno, privacy: .public)")
            return nil
        }
        let flags = fcntl(descriptor, F_GETFL, 0)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        source.setEventHandler { [weak host] in
            Self.acceptPendingClients(on: descriptor, host: host, timeout: clientTimeout)
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        socketPath = path
        self.source = source
        source.resume()
        Log.app.notice("MCP local bridge listening at \(path, privacy: .private)")
    }

    deinit {
        stop()
    }

    /// Stops listening and removes the socket file, so clients find no bridge from now on; a request already
    /// accepted still gets its answer. Stopping again does nothing.
    public func stop() {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        unlink(socketPath)
        source.cancel()
    }

    /// Accepts every waiting client and answers each on a global queue. A client's socket goes back to blocking, each
    /// read and write waiting at most `timeout`: it inherits the listening socket's nonblocking mode, in which a read
    /// before the request arrives finds nothing and a write past the socket's buffer stops short, dropping the request
    /// or cutting the answer.
    private static func acceptPendingClients(on descriptor: Int32, host: (any StudioMCPHost)?, timeout: Duration) {
        let (seconds, attoseconds) = timeout.components
        var wait = timeval(tv_sec: Int(seconds), tv_usec: Int32(attoseconds / 1_000_000_000_000))
        while true {
            let client = Darwin.accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            let flags = fcntl(client, F_GETFL, 0)
            _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)
            DispatchQueue.global(qos: .userInitiated).async {
                serve(client, host: host)
            }
        }
    }

    /// Reads one request line from `client`, answers it on the main actor, writes the answer, and closes it.
    private static func serve(_ client: Int32, host: (any StudioMCPHost)?) {
        defer { Darwin.close(client) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < maxRequestBytes {
            let count = Darwin.read(client, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            if chunk[0..<count].contains(UInt8(ascii: "\n")) { break }
        }
        guard !buffer.isEmpty else { return }
        let line = buffer.firstIndex(of: UInt8(ascii: "\n")).map { buffer[..<$0] } ?? buffer

        let responseData: Data
        do {
            let request = try JSONDecoder().decode(MCPRequest.self, from: line)
            let semaphore = DispatchSemaphore(value: 0)
            let reply = Mutex<MCPResponse?>(nil)
            Task { @MainActor in
                defer { semaphore.signal() }
                let response = await StudioMCPEditEngine.handle(request, host: host)
                reply.withLock { $0 = response }
            }
            semaphore.wait()
            if let response = reply.withLock({ $0 }) {
                var encoded = try JSONEncoder().encode(response)
                encoded.append(UInt8(ascii: "\n"))
                responseData = encoded
            } else {
                responseData = Data()
            }
        } catch {
            let errorResponse = MCPResponse(id: .null, error: .parseError(error.localizedDescription))
            var encoded = (try? JSONEncoder().encode(errorResponse)) ?? Data()
            encoded.append(UInt8(ascii: "\n"))
            responseData = encoded
        }

        if !responseData.isEmpty {
            writeAll(responseData, to: client)
        }
    }

    /// Writes all of `data`, stopping early only when the client has gone.
    private static func writeAll(_ data: Data, to descriptor: Int32) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < data.count {
                let count = Darwin.write(descriptor, base.advanced(by: written), data.count - written)
                if count <= 0 { break }
                written += count
            }
        }
    }
}
