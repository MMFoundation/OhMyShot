import Foundation
import Network
import Security

public enum LivePublishError: Error, Sendable {
    case invalidServer, invalidKey, alreadyActive
}

/// The single parser used by the profile editor and the wire protocol.
struct RTMPServer {
    let host: String
    let port: NWEndpoint.Port
    let tls: Bool
    let application: String
    let tcURL: String
    init(_ server: URL) throws {
        guard server.baseURL == nil, server.absoluteString.utf8.count <= 2048,
              let components = URLComponents(url: server, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "rtmp" || scheme == "rtmps",
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let host = server.host(percentEncoded: false), Self.validHost(host),
              !server.absoluteString.contains("%"), components.path.first == "/",
              let serialized = components.string, let hostRange = components.rangeOfHost,
              let pathRange = components.rangeOfPath, hostRange.upperBound <= pathRange.lowerBound
        else { throw LivePublishError.invalidServer }
        // Foundation can return nil for both a missing port and an overflowing one.
        // Use the exact authority suffix, keeping any IPv6 colons inside the host.
        let suffix = serialized[hostRange.upperBound..<pathRange.lowerBound]
        let number: UInt16
        if suffix.isEmpty {
            number = scheme == "rtmps" ? 443 : 1935
        } else {
            let digits = suffix.dropFirst()
            guard suffix.first == ":", !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = UInt16(digits), value != 0 else { throw LivePublishError.invalidServer }
            number = value
        }
        guard let port = NWEndpoint.Port(rawValue: number) else { throw LivePublishError.invalidServer }
        var app = components.path.dropFirst()
        if app.hasSuffix("/") { app = app.dropLast() }
        guard !app.isEmpty, app != ".", app != "..", app.utf8.count <= 128,
              app.utf8.allSatisfy(\.isRTMPNameByte) else { throw LivePublishError.invalidServer }
        self.host = host.lowercased()
        self.port = port
        self.tls = scheme == "rtmps"
        self.application = String(app)
        let authority = self.host.contains(":") ? "[\(self.host)]" : self.host
        let explicitPort = suffix.isEmpty ? "" : ":\(number)"
        self.tcURL = "\(scheme)://\(authority)\(explicitPort)/\(app)"
    }

    private static func validHost(_ host: String) -> Bool {
        if host.contains(":") { return IPv6Address(host) != nil }
        return !host.isEmpty && host.utf8.count <= 253 &&
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.utf8.allSatisfy { $0.isRTMPNameByte && $0 != 126 }
            }
    }

}
/// Only the AMF publish command ever carries the key.
struct RTMPDestination: CustomStringConvertible {
    let server: RTMPServer
    let key: String
    var host: String { server.host }
    var port: NWEndpoint.Port { server.port }
    var tls: Bool { server.tls }
    var application: String { server.application }
    var tcURL: String { server.tcURL }
    var description: String { tcURL }

    init(server: URL, key: String) throws {
        self.server = try RTMPServer(server)
        guard !key.isEmpty, key.utf8.count <= 4096,
              key.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil else {
            throw LivePublishError.invalidKey
        }
        self.key = key
    }

    func connection() -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        let security = tls ? NWProtocolTLS.Options() : nil
        if let security {
            // Keep Network.framework's certificate chain and hostname verification.
            // Explicit SNI selects the correct hosted ingest endpoint on port 443.
            sec_protocol_options_set_tls_server_name(security.securityProtocolOptions, host)
        }
        let parameters = NWParameters(tls: security, tcp: tcp)
        return NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
    }
}

private extension UInt8 {
    var isRTMPNameByte: Bool {
        (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self)
            || self == 45 || self == 46 || self == 95 || self == 126
    }
}
