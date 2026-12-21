import Foundation
import Security

/// Decides whether an XPC peer may talk to the helper.
///
/// PowerScope is ad-hoc signed (no team, the cdhash changes every build), so there is no signing
/// identity to pin. Instead the installer records the absolute path of the PowerScope executable
/// in `FanHelperProtocol.clientPathFile` (root-owned, not writable by others), and a peer is
/// accepted only when the executable of its running code is that path and its signature is
/// valid with the PowerScope identifier.
///
/// The peer is identified by its audit token (read through the `auditToken` property of
/// NSXPCConnection, which is not public API but has been stable for years), falling back to its
/// PID if that property is missing. A PID can be reused between the check and the lookup; the
/// audit token cannot.
nonisolated enum PeerValidator {
    static let clientIdentifier = "local.powerscope.PowerScope"

    static func isAllowed(_ connection: NSXPCConnection) -> Bool {
        guard let allowed = allowedClientPath() else {
            fanHelperLog.error("rejecting peer: no valid client path file")
            return false
        }
        guard let path = executablePath(of: connection) else {
            fanHelperLog.error("rejecting peer pid \(connection.processIdentifier): code could not be identified or is invalid")
            return false
        }
        guard path == allowed else {
            fanHelperLog.error("rejecting peer \(path, privacy: .public): not \(allowed, privacy: .public)")
            return false
        }
        return true
    }

    /// The recorded client path, only if the file is owned by root and not writable by others.
    static func allowedClientPath() -> String? {
        let file = FanHelperProtocol.clientPathFile
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file),
              (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0,
              let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue,
              mode & 0o022 == 0,
              let text = try? String(contentsOfFile: file, encoding: .utf8)
        else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Executable path of the peer's running code, after checking that the code is valid and
    /// carries the PowerScope identifier.
    static func executablePath(of connection: NSXPCConnection) -> String? {
        let attributes: [CFString: Any]
        if let token = auditToken(of: connection) {
            attributes = [kSecGuestAttributeAudit: token]
        } else {
            attributes = [kSecGuestAttributePid: NSNumber(value: connection.processIdentifier)]
        }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code
        else { return nil }

        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(clientIdentifier)\"" as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var cfURL: CFURL?
        guard SecCodeCopyPath(staticCode, [], &cfURL) == errSecSuccess, let url = cfURL as URL? else { return nil }

        // For an app, the code path is the bundle; the recorded path is its executable.
        let executable = Bundle(url: url)?.executableURL ?? url
        return executable.resolvingSymlinksInPath().path
    }

    private static func auditToken(of connection: NSXPCConnection) -> Data? {
        let selector = NSSelectorFromString("auditToken")
        guard connection.responds(to: selector),
              let value = connection.value(forKey: "auditToken") as? NSValue
        else { return nil }
        var token = audit_token_t()
        value.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        return withUnsafeBytes(of: &token) { Data($0) }
    }
}
