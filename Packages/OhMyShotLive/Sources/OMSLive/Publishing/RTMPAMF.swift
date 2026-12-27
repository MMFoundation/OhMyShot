import Foundation

/// AMF0 values used by RTMP commands. Status is accepted only from a typed
/// response field, never by looking for text in a server's description.
enum RTMPValue: Equatable {
    case number(Double), boolean(Bool), string(String), object([String: RTMPValue]), null

    var string: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var uint: UInt32? {
        guard case let .number(value) = self else { return nil }
        return UInt32(exactly: value)
    }

    subscript(key: String) -> RTMPValue? {
        guard case let .object(properties) = self else { return nil }
        return properties[key]
    }

    static func encode(_ values: [Self]) -> Data {
        var bytes = Data()
        for value in values { value.write(into: &bytes) }
        return bytes
    }

    /// Only local, length-checked strings are encoded. In particular, never
    /// forward a status message or URL received from a server.
    private func write(into bytes: inout Data) {
        func writeString(_ value: String) {
            bytes.appendRTMP(UInt16(value.utf8.count))
            bytes.append(contentsOf: value.utf8)
        }
        switch self {
        case let .number(value):
            bytes.append(0)
            bytes.appendRTMP(value.bitPattern)
        case let .boolean(value):
            bytes.append(contentsOf: [1, value ? 1 : 0])
        case let .string(value):
            bytes.append(2)
            writeString(value)
        case let .object(properties):
            bytes.append(3)
            for key in properties.keys.sorted() {
                writeString(key)
                properties[key]?.write(into: &bytes)
            }
            bytes.append(contentsOf: [0, 0, 9])
        case .null: bytes.append(5)
        }
    }

    static func decode(_ bytes: Data) throws -> [Self] {
        var reader = Reader(bytes: bytes)
        var values: [Self] = []
        while !reader.bytes.isEmpty { values.append(try reader.read(depth: 0)) }
        return values
    }

    private struct Reader {
        var bytes: Data
        var remaining = 1024

        mutating func take(_ count: Int) throws -> Data {
            guard count <= bytes.count else { throw RTMPError.malformed }
            defer { bytes.removeFirst(count) }
            return bytes.prefix(count)
        }

        mutating func integer(_ count: Int) throws -> Int {
            Int(try take(count).rtmpField(0, count))
        }

        mutating func string(_ width: Int = 2) throws -> String {
            let length = try integer(width)
            guard let string = String(data: try take(length), encoding: .utf8) else { throw RTMPError.malformed }
            return string
        }

        mutating func read(depth: Int) throws -> RTMPValue {
            guard depth < 12 && remaining > 0 else { throw RTMPError.malformed }
            remaining -= 1
            let marker = try integer(1)
            switch marker {
            case 0:
                let bits = try take(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
                return .number(Double(bitPattern: bits))
            case 1: return .boolean(try integer(1) != 0)
            case 2, 12: return try .string(string(marker == 2 ? 2 : 4))
            case 3, 8, 16:
                if marker == 8 { _ = try take(4) } // ECMA array count is advisory.
                if marker == 16 { _ = try string() }
                var object: [String: RTMPValue] = [:]
                while true {
                    let key = try string()
                    if key.isEmpty && bytes.first == 9 {
                        bytes.removeFirst()
                        return .object(object)
                    }
                    guard object[key] == nil else { throw RTMPError.malformed }
                    object[key] = try read(depth: depth + 1)
                }
            case 5, 6: return .null
            case 10: // A server may attach an array of capabilities. We do not consume it.
                let count = try integer(4)
                guard count <= remaining else { throw RTMPError.malformed }
                for _ in 0..<count { _ = try read(depth: depth + 1) }
                return .null
            case 11:
                _ = try take(10)
                return .null
            default: throw RTMPError.malformed
            }
        }
    }
}
