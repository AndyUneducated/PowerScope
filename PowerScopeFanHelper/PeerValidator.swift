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
/// NSXPCConnection, which is not public API but has been stable for years). There is no fallback
/// to the PID, which can be reused between the check and the lookup: without an audit token
/// every peer is refused.
///
/// A Release helper also refuses a peer that carries `com.apple.security.get-task-allow`
/// (`FanClientRecord.allowsDebugState`): other processes could run their own code inside it. A
/// Release PowerScope must therefore be signed without that entitlement. A DEBUG helper accepts
/// a DEBUG app, which always has it.
nonisolated enum PeerValidator {
    static let clientIdentifier = "local.powerscope.PowerScope"
    static let getTaskAllow = "com.apple.security.get-task-allow"

    #if DEBUG
    static let helperIsDebugBuild = true
    #else
    static let helperIsDebugBuild = false
    #endif

    static func isAllowed(_ connection: NSXPCConnection) -> Bool {
        guard let record = clientRecord() else {
            fanHelperLog.error("rejecting peer: no valid client file (missing, not root-owned, or old format)")
            return false
        }
        guard let token = auditToken(of: connection) else {
            _ = auditTokenUnavailableLogged
            return false
        }
        let peer = identity(of: token)
        guard record.allows(peerPath: peer?.path, peerCDHash: peer?.cdhash) else {
            fanHelperLog.error("rejecting peer \(peer?.path ?? "?", privacy: .public) cdhash \(peer?.cdhash ?? "?", privacy: .public): not the installed PowerScope")
            return false
        }
        guard FanClientRecord.allowsDebugState(peerGetTaskAllow: hasGetTaskAllow(token),
                                               helperIsDebugBuild: helperIsDebugBuild) else {
            fanHelperLog.error("rejecting peer \(peer?.path ?? "?", privacy: .public): it carries get-task-allow (a debuggable build), or its entitlements cannot be read")
            return false
        }
        return true
    }

    /// Logs once per helper run, the first time it is used.
    private static let auditTokenUnavailableLogged: Void = {
        fanHelperLog.fault("rejecting every peer: NSXPCConnection gives no audit token on this macOS")
    }()

    /// Whether the peer process carries `get-task-allow`, as the kernel sees it. Nil when the
    /// task cannot be inspected.
    static func hasGetTaskAllow(_ token: audit_token_t) -> Bool? {
        guard let task = SecTaskCreateWithAuditToken(nil, token) else { return nil }
        var error: Unmanaged<CFError>?
        let value = SecTaskCopyValueForEntitlement(task, getTaskAllow as CFString, &error)
        if let error {
            error.release()
            return nil
        }
        return FanClientRecord.entitlementIsSet(value)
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
    static func identity(of token: audit_token_t) -> (path: String, cdhash: String)? {
        var token = token
        let attributes: [CFString: Any] = [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }]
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

    private static func auditToken(of connection: NSXPCConnection) -> audit_token_t? {
        let selector = NSSelectorFromString("auditToken")
        guard connection.responds(to: selector),
              let value = connection.value(forKey: "auditToken") as? NSValue
        else { return nil }
        var token = audit_token_t()
        value.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        return token
    }
}
