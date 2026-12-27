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

            guard let id = request.id else { continue }
            // Handshakes and protocol errors are local. Only an unconnected tool request
            // can safely fall back to editing the package in this process.
            if request.method == "tools/call", request.jsonrpc == "2.0", id != .null,
               let response = UnixSocketClient.send(request, id: id) {
                writer.write(response, framing: frame.framing)
            } else if let response = await StudioMCPEditEngine.handle(request) {
                writer.write(response, framing: frame.framing)
            }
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
            if n < 0, errno == EINTR { continue }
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
            if readNow < 0, errno == EINTR { continue }
            if readNow <= 0 { return nil }
            offset += readNow
        }
        return data
    }
}

@discardableResult
private func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return data.isEmpty }
        var offset = 0
        while offset < bytes.count {
            let sent = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
            if sent < 0, errno == EINTR { continue }
            guard sent > 0 else { return false }
            offset += sent
        }
        return true
    }
}

private struct StdioFrameWriter {
    func write(_ response: MCPResponse, framing: Framing) {
        guard var payload = try? JSONEncoder().encode(response) else { return }
        let output = FileHandle.standardOutput.fileDescriptor
        switch framing {
        case .newline:
            payload.append(UInt8(ascii: "\n"))
        case .contentLength:
            let header = Data("Content-Length: \(payload.count)\r\n\r\n".utf8)
            guard writeAll(header, to: output) else { return }
        }
        writeAll(payload, to: output)
    }
}

private enum UnixSocketClient {
    /// Nil means no connection was established. Once connected, a lost reply may
    /// follow a committed edit. Replaying it locally could apply the edit twice.
    static func send(_ request: MCPRequest, id: MCPRequestID) -> MCPResponse? {
        // The local bridge always reads a single line, even for indented stdio frames.
        guard var payload = try? JSONEncoder().encode(request) else {
            return MCPResponse(id: id, error: .invalidRequest("Could not encode the tool call."))
        }
        payload.append(UInt8(ascii: "\n"))
        for url in StudioMCPPaths.candidateSocketURLs() {
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if let response = exchange(payload, socketPath: path, id: id) { return response }
        }
        return nil
    }

    private static func exchange(_ payload: Data, socketPath: String, id: MCPRequestID) -> MCPResponse? {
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

        let uncertain = MCPResponse(id: id, error: .internalError(
            "The bridge did not return a complete answer. The edit may have been applied. Check the project before retrying."
        ))
        guard writeAll(payload, to: fd) else { return uncertain }
        Darwin.shutdown(fd, SHUT_WR)

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { return uncertain }
            if n == 0 { break }
            response.append(contentsOf: chunk[..<n])
            if response.last == UInt8(ascii: "\n") { break }
        }
        guard let reply = try? JSONDecoder().decode(MCPResponse.self, from: response),
              reply.jsonrpc == "2.0", reply.id == id, (reply.result != nil) != (reply.error != nil) else { return uncertain }
        return reply
    }
}
