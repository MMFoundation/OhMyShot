import AppKit
import Darwin
import Foundation
import OMSCore
import OMSStudio
import OSLog
import Synchronization

/// Event-driven, local user-only Unix domain socket bridge (`~/Library/Application Support/<bundle-id>/mcp.sock`)
/// connecting the embedded `ohmyshot-mcp` server to live Studio windows and Capture History.
///
/// Zero background threads, timers, or wakeups when disabled (`settings.mcpEnabled == false`), and event-driven
/// `DispatchSource` accept I/O with 0.0% idle CPU when enabled.
final class StudioMCPBridge: StudioMCPHost {
    private let recordings: RecordingCoordinator
    private let history: HistoryStore
    private let socketURL: URL
    private let queue = DispatchQueue(label: "io.github.fzlzjerry.ohmyshot.mcp-bridge", qos: .utility)

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    init(recordings: RecordingCoordinator, history: HistoryStore, bundleIdentifier: String = AppIdentity.bundleIdentifier) {
        self.recordings = recordings
        self.history = history
        self.socketURL = StudioMCPPaths.socketURL(bundleIdentifier: bundleIdentifier)
    }

    isolated deinit {
        stop()
    }

    var isRunning: Bool {
        acceptSource != nil
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard acceptSource == nil else { return }
        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = socketURL.path(percentEncoded: false)
        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            Log.app.error("MCP bridge failed to create Unix socket: errno \(errno, privacy: .public)")
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = path.utf8CString
        guard utf8.count <= maxPathLength else {
            Darwin.close(fd)
            Log.app.error("MCP bridge socket path exceeds sun_path limit")
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLength) { dst in
                for (i, ch) in utf8.enumerated() { dst[i] = ch }
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            Log.app.error("MCP bridge bind failed: errno \(errno, privacy: .public)")
            return
        }
        // Restrict socket strictly to current user (owner read/write only).
        _ = chmod(path, 0o600)
        guard Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            unlink(path)
            Log.app.error("MCP bridge listen failed: errno \(errno, privacy: .public)")
            return
        }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingClients(on: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
            unlink(path)
        }
        listenFD = fd
        acceptSource = source
        source.resume()
        Log.app.notice("MCP local bridge listening at \(path, privacy: .private)")
    }

    func stop() {
        guard let source = acceptSource else { return }
        acceptSource = nil
        listenFD = -1
        source.cancel()
    }

    // MARK: Socket I/O

    private nonisolated func acceptPendingClients(on fd: Int32) {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { break }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let handleQueue = DispatchQueue.global(qos: .userInitiated)
            handleQueue.async { [weak self] in
                self?.serve(clientFD: client)
            }
        }
    }

    private nonisolated func serve(clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let maxRequestBytes = 4 * 1024 * 1024

        while buffer.count < maxRequestBytes {
            let count = Darwin.read(clientFD, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            if buffer.contains(UInt8(ascii: "\n")) { break }
        }
        guard !buffer.isEmpty else { return }

        let lineData: Data
        if let newlineIndex = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lineData = buffer[..<newlineIndex]
        } else {
            lineData = buffer
        }

        let responseData: Data
        do {
            let request = try JSONDecoder().decode(MCPRequest.self, from: lineData)
            let semaphore = DispatchSemaphore(value: 0)
            let responseBox = Mutex<MCPResponse?>(nil)
            Task { @MainActor [weak self] in
                defer { semaphore.signal() }
                guard let self else { return }
                let reply = await StudioMCPEditEngine.handle(request, host: self)
                responseBox.withLock { $0 = reply }
            }
            semaphore.wait()
            if let response = responseBox.withLock({ $0 }) {
                var encoded = try JSONEncoder().encode(response)
                encoded.append(UInt8(ascii: "\n"))
                responseData = encoded
            } else {
                responseData = Data()
            }
        } catch {
            let errResponse = MCPResponse(id: .null, error: .parseError(error.localizedDescription))
            var encoded = (try? JSONEncoder().encode(errResponse)) ?? Data()
            encoded.append(UInt8(ascii: "\n"))
            responseData = encoded
        }

        if !responseData.isEmpty {
            Self.writeAll(responseData, to: clientFD)
        }
    }

    private nonisolated static func writeAll(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n <= 0 { break }
                written += n
            }
        }
    }

    // MARK: StudioMCPHost

    func listProjects() -> [StudioMCPProjectSummary] {
        let openIDs = Set(recordings.studioWindows.keys)
        var results: [StudioMCPProjectSummary] = []
        for entry in history.items() where entry.kind == .recording {
            let isGIF = CaptureMedia(recordingAt: history.fileURL(for: entry)) == .gif
            if isGIF { continue }
            results.append(StudioMCPProjectSummary(
                id: entry.id.uuidString,
                title: (entry.fileName as NSString).deletingPathExtension,
                duration: entry.duration ?? 0,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                isOpenInStudio: openIDs.contains(entry.id),
                hasStudioProject: history.hasStudioProject(entry),
                filePath: history.fileURL(for: entry).path(percentEncoded: false)
            ))
        }
        return results
    }

    func activeDocument(projectID: String?) -> (id: String, document: StudioDocument)? {
        if let projectID, let uuid = UUID(uuidString: projectID),
           let controller = recordings.studioWindows[uuid] {
            return (uuid.uuidString, controller.studio)
        }
        // Prefer the key/frontmost Studio window when no explicit ID is given.
        if let keyWindow = NSApp.keyWindow,
           let matched = recordings.studioWindows.first(where: { $0.value.window === keyWindow }) {
            return (matched.key.uuidString, matched.value.studio)
        }
        if let any = recordings.studioWindows.first {
            return (any.key.uuidString, any.value.studio)
        }
        return nil
    }

    func openInStudio(projectID: String?, filePath: String?) async throws -> (id: String, document: StudioDocument) {
        if let projectID, let uuid = UUID(uuidString: projectID) {
            if let existing = recordings.studioWindows[uuid] {
                existing.show()
                return (uuid.uuidString, existing.studio)
            }
            guard let entry = history.item(id: uuid) else {
                throw NSError(domain: "StudioMCP", code: 404, userInfo: [NSLocalizedDescriptionKey: "Recording \(projectID) not found in Capture History."])
            }
            if history.hasStudioProject(entry) {
                await recordings.openStudio(entry, shows: true)
            } else {
                await recordings.openRecordingInTimelineEditor(id: uuid)
            }
            if let controller = recordings.studioWindows[uuid] {
                return (uuid.uuidString, controller.studio)
            }
            throw NSError(domain: "StudioMCP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not open Studio window for \(projectID)."])
        }

        if let filePath, !filePath.isEmpty {
            let url = URL(filePath: filePath)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                throw NSError(domain: "StudioMCP", code: 404, userInfo: [NSLocalizedDescriptionKey: "File not found: \(filePath)"])
            }
            let beforeIDs = Set(recordings.studioWindows.keys)
            if url.pathExtension.lowercased() == StudioPackage.fileExtension {
                await recordings.importStudioPackage(at: url)
            } else {
                await recordings.openExternalVideoInTimelineEditor(at: url)
            }
            if let opened = recordings.studioWindows.first(where: { !beforeIDs.contains($0.key) }) ?? recordings.studioWindows.first {
                return (opened.key.uuidString, opened.value.studio)
            }
            throw NSError(domain: "StudioMCP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not open \(filePath) in Studio."])
        }

        throw NSError(domain: "StudioMCP", code: 400, userInfo: [NSLocalizedDescriptionKey: "Provide either 'project_id' or 'file_path'."])
    }
}
