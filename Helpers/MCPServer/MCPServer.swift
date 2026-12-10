import Darwin
import Foundation
import OMSStudio

/// OhMyShot Studio MCP server (`ohmyshot-mcp`).
///
/// Speaks Model Context Protocol (JSON-RPC 2.0 over stdio) for Claude Code, Codex, and Cursor:
/// - Handles `initialize`, `notifications/initialized`, `ping`, and `tools/list` directly.
/// - Proxies live editing calls to the running OhMyShot app over its user-only local Unix socket (`mcp.sock`)
///   when Settings › Automation › Local MCP Server is turned on.
/// - Supports headless editing and rendering directly on `.omsstudio` packages when `project_path` is passed.
@main
enum OhMyShotMCPServer {
    static func main() async {
        // Never allow stdout writes to crash on broken pipe.
        signal(SIGPIPE, SIG_IGN)
        let reader = StdioFrameReader()
        let writer = StdioFrameWriter()

        while let frame = reader.nextMessage() {
            let request: MCPRequest
            do {
                request = try JSONDecoder().decode(MCPRequest.self, from: frame.payload)
            } catch {
                let err = MCPResponse(id: .null, error: .parseError("Invalid JSON-RPC request: \(error.localizedDescription)"))
                writer.write(err, framing: frame.framing)
                continue
            }

            // Notifications expect no response.
            guard request.id != nil else { continue }

            // Protocol handshake, ping, and tool discovery run locally with zero dependency on the GUI app.
            switch request.method {
            case "initialize", "ping", "tools/list":
                if let response = await StudioMCPEditEngine.handle(request, host: nil) {
                    writer.write(response, framing: frame.framing)
                }
                continue
            default:
                break
            }

            // Forward live requests to OhMyShot's local Unix socket when available.
            if let liveResponse = UnixSocketClient.send(request: frame.payload) {
                writer.writeRaw(liveResponse, framing: frame.framing)
                continue
            }

            // Headless fallback: if the tool call passes `project_path`, execute directly on disk.
            if request.method == "tools/call",
               let projectPath = request.params?["arguments"]?["project_path"]?.stringValue,
               !projectPath.isEmpty {
                if let response = await StudioMCPEditEngine.handle(request, host: nil) {
                    writer.write(response, framing: frame.framing)
                }
                continue
            }

            // Friendly error guiding the user/agent to enable the opt-in MCP server or pass project_path.
            let help = MCPToolResult.text(
                "Could not connect to OhMyShot's local MCP bridge. Open OhMyShot and enable Settings › Automation › Local MCP Server (for live timeline editing), or pass 'project_path' pointing to an exported .omsstudio package for headless editing.",
                isError: true
            )
            let response = MCPResponse(id: request.id ?? .null, result: help.jsonValue)
            writer.write(response, framing: frame.framing)
        }
    }
}

private enum Framing {
    case newline
    case contentLength
}

/// Reads either newline-delimited JSON-RPC messages (standard MCP stdio) or Content-Length framed messages.
private final class StdioFrameReader {
    private let input = FileHandle.standardInput

    func nextMessage() -> (payload: Data, framing: Framing)? {
        while true {
            guard let firstLine = readLineBytes() else { return nil }
            let trimmed = String(decoding: firstLine, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if trimmed.lowercased().hasPrefix("content-length:") {
                let valueString = trimmed.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                guard let length = Int(valueString), length > 0 else { return nil }
                // Drain remaining headers until blank line.
                while let headerLine = readLineBytes() {
                    let header = String(decoding: headerLine, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if header.isEmpty { break }
                }
                guard let body = readExactBytes(count: length) else { return nil }
                return (body, .contentLength)
            }

            return (Data(trimmed.utf8), .newline)
        }
    }

    private func readLineBytes() -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            let n = Darwin.read(input.fileDescriptor, &byte, 1)
            if n <= 0 {
                return line.isEmpty ? nil : line
            }
            if byte == UInt8(ascii: "\n") {
                return line
            }
            line.append(byte)
        }
    }

    private func readExactBytes(count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let readNow = data.withUnsafeMutableBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.read(input.fileDescriptor, base.advanced(by: offset), count - offset)
            }
            if readNow <= 0 { return nil }
            offset += readNow
        }
        return data
    }
}

private final class StdioFrameWriter {
    private let outFD = FileHandle.standardOutput.fileDescriptor

    func write(_ response: MCPResponse, framing: Framing) {
        guard let encoded = try? JSONEncoder().encode(response) else { return }
        writeRaw(encoded, framing: framing)
    }

    func writeRaw(_ payload: Data, framing: Framing) {
        var trimmed = payload
        while trimmed.last == UInt8(ascii: "\n") || trimmed.last == UInt8(ascii: "\r") {
            trimmed.removeLast()
        }
        switch framing {
        case .newline:
            var line = trimmed
            line.append(UInt8(ascii: "\n"))
            writeAll(line)
        case .contentLength:
            let header = Data("Content-Length: \(trimmed.count)\r\n\r\n".utf8)
            writeAll(header)
            writeAll(trimmed)
        }
    }

    private func writeAll(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(outFD, base.advanced(by: written), data.count - written)
                if n <= 0 { break }
                written += n
            }
        }
    }
}

private enum UnixSocketClient {
    static func send(request: Data) -> Data? {
        for url in StudioMCPPaths.candidateSocketURLs() {
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if let response = exchange(request: request, socketPath: path) {
                return response
            }
        }
        return nil
    }

    private static func exchange(request: Data, socketPath: String) -> Data? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = socketPath.utf8CString
        guard utf8.count <= maxLen else { return nil }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for (i, ch) in utf8.enumerated() { dst[i] = ch }
            }
        }

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        var payload = request
        if payload.last != UInt8(ascii: "\n") {
            payload.append(UInt8(ascii: "\n"))
        }
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let n = Darwin.write(fd, base.advanced(by: written), payload.count - written)
                if n <= 0 { break }
                written += n
            }
        }
        Darwin.shutdown(fd, SHUT_WR)

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            response.append(contentsOf: chunk[0..<n])
        }
        return response.isEmpty ? nil : response
    }
}
