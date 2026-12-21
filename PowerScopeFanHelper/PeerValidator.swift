import Foundation
import Security

/// Decides whether an XPC peer may talk to the helper.
///
/// PowerScope is ad-hoc signed (no team), so there is no signing identity to pin. The installer
/// records the PowerScope executable's path and its cdhash in `FanHelperProtocol.clientPathFile`
/// (root-owned, not writable by others; see `FanClientRecord`). A peer is accepted only when its
/// running code is valid with the PowerScope identifier, its executable is at that path, and its
/// cdhash is the recorded one. The path alone is not enough: an admin user can replace a bundle in
/// /Applications without a password.
///
/// The peer is identified by its audit token (read through the `auditToken` property of
/// NSXPCConnection, which is not public API but has been stable for years), falling back to its
/// PID if that property is missing. A PID can be reused between the check and the lookup; the
/// audit token cannot.
nonisolated enum PeerValidator {
    static let clientIdentifier = "local.powerscope.PowerScope"

    static func isAllowed(_ connection: NSXPCConnection) -> Bool {
        guard let record = clientRecord() else {
            fanHelperLog.error("rejecting peer: no valid client file (missing, not root-owned, or old format)")
            return false
        }
        let peer = identity(of: connection)
        guard record.allows(peerPath: peer?.path, peerCDHash: peer?.cdhash) else {
            fanHelperLog.error("rejecting peer \(peer?.path ?? "?", privacy: .public) cdhash \(peer?.cdhash ?? "?", privacy: .public): not the installed PowerScope")
            return false
        }
        return true
    }

    /// The recorded client, only if the file is owned by root and not writable by others. The
    /// path is resolved through symlinks, like the peer's.
    static func clientRecord() -> FanClientRecord? {
        let file = FanHelperProtocol.clientPathFile
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file),
              (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0,
              let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue,
              mode & 0o022 == 0,
              let text = try? String(contentsOfFile: file, encoding: .utf8),
              var record = FanClientRecord.parse(text)
        else { return nil }
        record.path = URL(fileURLWithPath: record.path).resolvingSymlinksInPath().path
        return record
    }

    /// Executable path and cdhash of the peer's running code, after checking that the code is
    /// valid and carries the PowerScope identifier.
    static func identity(of connection: NSXPCConnection) -> (path: String, cdhash: String)? {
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

        // The running code's cdhash (a SecCode may be passed where a SecStaticCode is expected).
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(unsafeBitCast(code, to: SecStaticCode.self), [], &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var cfURL: CFURL?
        guard SecCodeCopyPath(staticCode, [], &cfURL) == errSecSuccess, let url = cfURL as URL? else { return nil }

        // For an app, the code path is the bundle; the recorded path is its executable.
        let executable = Bundle(url: url)?.executableURL ?? url
        return (executable.resolvingSymlinksInPath().path, FanClientRecord.hex(unique))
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
