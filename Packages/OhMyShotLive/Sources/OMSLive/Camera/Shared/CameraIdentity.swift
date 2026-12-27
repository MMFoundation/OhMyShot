import Foundation
import Security

/// Use the operating system's signing information for both ends of the camera connection.
struct CameraIdentity: Equatable {
    let identifier: String
    let team: String

    static func current() -> Self? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return validated(code)
    }

    static func guest(pid: pid_t) -> Self? {
        guard pid > 0 else { return nil }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code else { return nil }
        return validated(code)
    }

    static func bundled(at url: URL) -> Self? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              let requirement = appleSignature,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        return identity(of: code)
    }

    private static var appleSignature: SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess else {
            return nil
        }
        return requirement
    }

    private static func validated(_ code: SecCode) -> Self? {
        var signed: SecStaticCode?
        guard let requirement = appleSignature, SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed else { return nil }
        return identity(of: signed)
    }

    private static func identity(of code: SecStaticCode) -> Self? {
        var values: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &values) == errSecSuccess,
              let info = values as? [String: Any],
              let id = info[kSecCodeInfoIdentifier as String] as? String, !id.isEmpty,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
        return Self(identifier: id, team: team)
    }

    var cameraIdentifier: String { identifier + ".camera" }
    var group: String { team + "." + cameraIdentifier }
    var deviceUID: String { CameraMedia.identifiers(development: identifier.hasSuffix(".dev")).device.uuidString }

    func accepts(signingID: String?, guest: @autoclosure () -> Self?) -> Bool {
        signingID == identifier && guest() == self
    }
}
