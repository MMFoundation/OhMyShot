import Foundation

/// Minimal, dependency-free JSON value for MCP JSON-RPC 2.0 requests, schemas, and tool results.
public nonisolated enum MCPJSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MCPJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: MCPJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(exactly: value)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var arrayValue: [MCPJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: MCPJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> MCPJSONValue? {
        objectValue?[key]
    }
}

/// JSON-RPC 2.0 request ID (string, integer, or null).
public nonisolated enum MCPRequestID: Equatable, Sendable, Codable {
    case int(Int)
    case string(String)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid JSON-RPC id")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// Incoming JSON-RPC 2.0 request or notification.
public nonisolated struct MCPRequest: Equatable, Sendable, Codable {
    public var jsonrpc: String
    public var id: MCPRequestID?
    public var method: String
    public var params: MCPJSONValue?

    public init(jsonrpc: String = "2.0", id: MCPRequestID? = nil, method: String, params: MCPJSONValue? = nil) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        jsonrpc = try values.decode(String.self, forKey: .jsonrpc)
        // Only a missing ID denotes a notification. An explicit null needs an error reply.
        id = values.contains(.id) ? try values.decodeIfPresent(MCPRequestID.self, forKey: .id) ?? .null : nil
        method = try values.decode(String.self, forKey: .method)
        params = try values.decodeIfPresent(MCPJSONValue.self, forKey: .params)
    }
}

/// JSON-RPC 2.0 error payload.
public nonisolated struct MCPError: Equatable, Sendable, Codable {
    public var code: Int
    public var message: String
    public var data: MCPJSONValue?

    public init(code: Int, message: String, data: MCPJSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static func parseError(_ message: String) -> MCPError { MCPError(code: -32700, message: message) }
    public static func invalidRequest(_ message: String) -> MCPError { MCPError(code: -32600, message: message) }
    public static func methodNotFound(_ method: String) -> MCPError { MCPError(code: -32601, message: "Method not found: \(method)") }
    public static func invalidParams(_ message: String) -> MCPError { MCPError(code: -32602, message: message) }
    public static func internalError(_ message: String) -> MCPError { MCPError(code: -32603, message: message) }
}

/// Outgoing JSON-RPC 2.0 response.
public nonisolated struct MCPResponse: Equatable, Sendable, Codable {
    public var jsonrpc: String
    public var id: MCPRequestID
    public var result: MCPJSONValue?
    public var error: MCPError?

    public init(id: MCPRequestID, result: MCPJSONValue) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: MCPRequestID, error: MCPError) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }
}

/// MCP tool schema entry returned by `tools/list`.
public nonisolated struct MCPToolDefinition: Equatable, Sendable, Codable {
    public var name: String
    public var description: String
    public var inputSchema: MCPJSONValue

    public init(name: String, description: String, inputSchema: MCPJSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    public var jsonValue: MCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ])
    }
}

/// Structured content returned by `tools/call`.
public nonisolated struct MCPToolResult: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case text(String)
        case image(base64: String, mimeType: String)

        public var jsonValue: MCPJSONValue {
            switch self {
            case .text(let text):
                return .object(["type": .string("text"), "text": .string(text)])
            case .image(let base64, let mimeType):
                return .object([
                    "type": .string("image"),
                    "data": .string(base64),
                    "mimeType": .string(mimeType),
                ])
            }
        }
    }

    public var content: [Content]
    public var isError: Bool

    public init(content: [Content], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    public static func text(_ text: String, isError: Bool = false) -> MCPToolResult {
        MCPToolResult(content: [.text(text)], isError: isError)
    }

    public static func json(_ value: MCPJSONValue, isError: Bool = false) -> MCPToolResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let text = (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return MCPToolResult(content: [.text(text)], isError: isError)
    }

    public var jsonValue: MCPJSONValue {
        var obj: [String: MCPJSONValue] = [
            "content": .array(content.map(\.jsonValue)),
        ]
        if isError { obj["isError"] = .bool(true) }
        return .object(obj)
    }
}

/// Canonical paths for OhMyShot's local user-only MCP bridge socket and embedded server binary.
public nonisolated enum StudioMCPPaths {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "ohmyshot-studio"
    public static let serverVersion = "1.0.0"
    public static let binaryName = "ohmyshot-mcp"
    public static let socketFileName = "mcp.sock"

    /// Socket path for a specific bundle identifier (`~/Library/Application Support/<bundleID>/mcp.sock`).
    public static func socketURL(bundleIdentifier: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: socketFileName)
    }

    /// Candidate socket URLs checked by `ohmyshot-mcp` (honors `OHMYSHOT_MCP_SOCKET` override first, then
    /// reads the enclosing `.app`'s `CFBundleIdentifier`, then falls back to Release and Dev defaults).
    public static func candidateSocketURLs(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        executableURL: URL? = Bundle.main.executableURL
    ) -> [URL] {
        var urls: [URL] = []
        if let override = environment["OHMYSHOT_MCP_SOCKET"], !override.isEmpty {
            urls.append(URL(filePath: override))
        }
        var identifiers: [String] = []
        if let executableURL {
            // .../OhMyShot.app/Contents/MacOS/ohmyshot-mcp -> .../OhMyShot.app/Contents/Info.plist
            let plistURL = executableURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "Info.plist")
            if let data = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let enclosingID = plist["CFBundleIdentifier"] as? String, !enclosingID.isEmpty {
                identifiers.append(enclosingID)
            }
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            let appID = bundleIdentifier.hasSuffix(".mcp-server")
                ? String(bundleIdentifier.dropLast(".mcp-server".count))
                : bundleIdentifier
            if !identifiers.contains(appID) { identifiers.append(appID) }
        }
        for fallback in ["io.github.fzlzjerry.ohmyshot", "io.github.fzlzjerry.ohmyshot.dev"] {
            if !identifiers.contains(fallback) { identifiers.append(fallback) }
        }
        for id in identifiers {
            urls.append(socketURL(bundleIdentifier: id))
        }
        return urls
    }

    /// Expected executable path of the embedded `ohmyshot-mcp` binary inside the running app bundle.
    public static func embeddedBinaryPath(bundle: Bundle = .main) -> String {
        if let executableDir = bundle.executableURL?.deletingLastPathComponent() {
            return executableDir.appending(path: binaryName).path(percentEncoded: false)
        }
        return "/Applications/OhMyShot.app/Contents/MacOS/\(binaryName)"
    }
}
