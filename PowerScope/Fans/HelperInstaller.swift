import Foundation
import Security

/// Runs a shell script as root after the admin password prompt.
protocol PrivilegedRunner: AnyObject {
    /// Throws `FanControlError.cancelled` when the user cancels the password prompt.
    func run(shellScript: String) async throws
}

enum FanControlError: LocalizedError, Equatable {
    case cancelled
    case helperChanged
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: "Cancelled."
        case .helperChanged: "The helper in PowerScope.app changed during install. Try again."
        case let .failed(message): message
        }
    }
}

/// Builds the install and uninstall scripts for the root fan helper. Everything here is pure
/// text so it can be tested without running anything privileged; `OsascriptRunner` runs it.
nonisolated enum HelperInstaller {
    static let wrongLocationMessage = "Move PowerScope to the Applications folder to enable fan control."

    /// The helper accepts only the executable at the path recorded at install whose cdhash is
    /// the recorded one (`FanClientRecord`). As a second layer, that path must be one an
    /// ordinary process of the user cannot simply drop a file into: `/Applications`, not
    /// `~/Applications`, Downloads or an App Translocation copy.
    /// Returns the message to show, or nil when the app may install the helper.
    static func locationProblem(executablePath: String) -> String? {
        let path = executablePath
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/Applications/"),
              path.contains(".app/Contents/MacOS/"),
              !components.contains(where: { $0 == ".." || $0 == "." }),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return wrongLocationMessage }
        return nil
    }

    /// Wraps `text` in single quotes for `/bin/sh`; an embedded `'` becomes `'\''`.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// An AppleScript string literal for `text`.
    static func appleScriptString(_ text: String) -> String {
        var out = "\""
        for ch in text {
            switch ch {
            case "\\": out += #"\\"#
            case "\"": out += #"\""#
            case "\n": out += #"\n"#
            case "\r": out += #"\r"#
            case "\t": out += #"\t"#
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    /// The one AppleScript statement that runs `shellScript` as root (one password prompt).
    static func appleScript(_ shellScript: String) -> String {
        "do shell script " + appleScriptString(shellScript) + " with administrator privileges"
    }

    /// Same content as `PowerScopeFanHelper/local.powerscope.fanhelper.plist` (a test checks it).
    /// Generated rather than copied from the bundle, so nothing the user can edit in the app
    /// bundle reaches `/Library/LaunchDaemons`.
    static let launchDaemonPlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>Label</key>
    \t<string>\(FanHelperProtocol.machServiceName)</string>
    \t<key>Program</key>
    \t<string>\(FanHelperProtocol.helperPath)</string>
    \t<key>MachServices</key>
    \t<dict>
    \t\t<key>\(FanHelperProtocol.machServiceName)</key>
    \t\t<true/>
    \t</dict>
    \t<key>RunAtLoad</key>
    \t<true/>
    \t<key>KeepAlive</key>
    \t<true/>
    </dict>
    </plist>

    """

    private static var serviceTarget: String { "system/" + FanHelperProtocol.machServiceName }

    /// Shown (through osascript's error text) when the old helper is still loaded after the wait.
    static let stillRunningMessage = "The running fan helper did not stop. Restart the Mac, then try again."

    /// Stops a loaded helper (it reverts the fans on SIGTERM, retrying for up to 5 s) and waits
    /// until launchd has let go: up to 25 s, longer than the 20 s after which launchd kills a
    /// service that does not exit. If it is still loaded then, the script stops here with
    /// `stillRunningMessage` (exit 4), before any installed file is replaced or removed.
    private static var stopService: String {
        """
        /bin/launchctl bootout \(serviceTarget) 2>/dev/null || true
        i=0; while [ $i -lt 50 ] && /bin/launchctl print \(serviceTarget) >/dev/null 2>&1; do /bin/sleep 0.5; i=$((i+1)); done
        if /bin/launchctl print \(serviceTarget) >/dev/null 2>&1; then echo \(shellQuote(stillRunningMessage)) >&2; exit 4; fi

        """
    }

    /// Printed on stderr by the install script when the staged helper is not the one checked.
    static let helperChangedMarker = "POWERSCOPE_HELPER_CHANGED"

    /// Installs (or updates) the helper: binary, client file and launchd plist, all root:wheel,
    /// then loads it.
    ///
    /// The helper is copied from the user-writable app bundle, so it is first copied to a
    /// root-owned, root-only (0700) staging file and its signature verified against
    /// `helperCDHash` (read by the app before the password prompt); a binary swapped or patched
    /// meanwhile aborts the install before anything else changes. Only then is it made 0755.
    ///
    /// The client file pins the app by path and cdhash. A stored self-test result is dropped so
    /// the new helper starts unverified. Nil unless both cdhashes are 40 hex digits (they go
    /// into the script).
    static func installScript(helperSource: String, helperCDHash: String, client: FanClientRecord) -> String? {
        let hash = helperCDHash.lowercased()
        guard FanClientRecord.isCDHash(hash), FanClientRecord.isCDHash(client.cdhash) else { return nil }
        let helper = shellQuote(FanHelperProtocol.helperPath)
        let clientFile = shellQuote(FanHelperProtocol.clientPathFile)
        let plist = shellQuote(FanHelperProtocol.launchDaemonPath)
        return "set -e\n"
            + "umask 022\n"
            + "/bin/mkdir -p /Library/PrivilegedHelperTools\n"
            + "/usr/sbin/chown root:wheel /Library/PrivilegedHelperTools\n"
            + "/bin/chmod 0755 /Library/PrivilegedHelperTools\n"
            + "STAGE=$(/usr/bin/mktemp /Library/PrivilegedHelperTools/.local.powerscope.fanhelper.XXXXXX)\n"
            + "trap '/bin/rm -f \"$STAGE\"' EXIT\n"
            + "/usr/bin/install -o root -g wheel -m 0700 \(shellQuote(helperSource)) \"$STAGE\"\n"
            // A downloaded app's quarantine mark must not travel to the root daemon.
            + "/usr/bin/xattr -c \"$STAGE\"\n"
            + verifyLine(cdhash: hash) + "\n"
            + "/bin/chmod 0755 \"$STAGE\"\n"
            + stopService
            + "/bin/rm -f \(shellQuote(FanHelperProtocol.methodFile))\n"
            + "/bin/mv -f \"$STAGE\" \(helper)\n"
            + "/bin/rm -f \(clientFile)\n"
            + "/usr/bin/printf '%s\\n%s\\n' \(shellQuote(client.path)) \(shellQuote(client.cdhash)) > \(clientFile)\n"
            + "/usr/sbin/chown root:wheel \(clientFile)\n"
            + "/bin/chmod 0644 \(clientFile)\n"
            + "/bin/rm -f \(plist)\n"
            + "/usr/bin/printf '%s' \(shellQuote(launchDaemonPlist)) > \(plist)\n"
            + "/usr/sbin/chown root:wheel \(plist)\n"
            + "/bin/chmod 0644 \(plist)\n"
            + "/bin/launchctl bootstrap system \(plist)\n"
    }

    /// Verifies the staged helper's signature: every code page must match its CodeDirectory,
    /// and that CodeDirectory must have `cdhash`. (`codesign -d` only displays the hash and would
    /// pass a byte-patched binary.) On failure the staged file is removed and the script exits 3
    /// with `helperChangedMarker`. `cdhash` must already be validated hex.
    ///
    /// Only the `nativeArchitecture` slice is checked: a Release build is universal, each slice
    /// has its own cdhash, and `cdhash(ofFileAt:)` pins that slice, the one launchd runs here.
    static func verifyLine(cdhash: String) -> String {
        "/usr/bin/codesign --verify --strict --arch \(nativeArchitecture) -R \(shellQuote("=cdhash H\"" + cdhash + "\"")) \"$STAGE\""
            + " || { /bin/rm -f \"$STAGE\"; echo \(helperChangedMarker) >&2; exit 3; }"
    }

    /// The architecture launchd runs the helper as on this Mac: `arm64` on Apple silicon, even
    /// when PowerScope itself runs under Rosetta; otherwise `x86_64`. Only ever one of the two.
    static var nativeArchitecture: String {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1 ? "arm64" : "x86_64"
    }

    /// Whether osascript's error text says the user cancelled the password prompt: AppleScript
    /// error -128, printed as "… User canceled. (-128)". A bare "-128" somewhere in an installer
    /// error does not count.
    static func isUserCancel(stderr: String) -> Bool {
        stderr.contains("(-128)") || stderr.contains("User canceled")
    }

    // MARK: Code identity

    /// The cdhash (40 hex digits) of this running app.
    static func selfCDHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return cdhash(unsafeBitCast(code, to: SecStaticCode.self))
    }

    /// The cdhash of the code at `path`: its `nativeArchitecture` slice, the one `verifyLine` checks.
    static func cdhash(ofFileAt path: String) -> String? {
        var code: SecStaticCode?
        let attributes = [kSecCodeAttributeArchitecture as String: nativeArchitecture] as CFDictionary
        guard SecStaticCodeCreateWithPathAndAttributes(URL(fileURLWithPath: path) as CFURL, [], attributes, &code) == errSecSuccess,
              let code else { return nil }
        return cdhash(code)
    }

    private static func cdhash(_ code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        let hex = FanClientRecord.hex(unique)
        return FanClientRecord.isCDHash(hex) ? hex : nil
    }

    /// Unloads the helper (which reverts the fans) and removes every file it installed or wrote.
    static func uninstallScript() -> String {
        stopService
            + "/bin/rm -f "
            + [FanHelperProtocol.helperPath, FanHelperProtocol.launchDaemonPath,
               FanHelperProtocol.clientPathFile, FanHelperProtocol.methodFile].map(shellQuote).joined(separator: " ")
            + "\n"
    }
}

/// Runs a script through `osascript … with administrator privileges`: macOS shows its own
/// password prompt; PowerScope never sees the password.
final class OsascriptRunner: PrivilegedRunner {
    func run(shellScript: String) async throws {
        let source = HelperInstaller.appleScript(shellScript)
        let (status, stderr) = try await Self.osascript(source)
        guard status != 0 else { return }
        if HelperInstaller.isUserCancel(stderr: stderr) { throw FanControlError.cancelled }
        if stderr.contains(HelperInstaller.helperChangedMarker) { throw FanControlError.helperChanged }
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw FanControlError.failed(detail.isEmpty ? "The installer failed (status \(status))." : detail)
    }

    nonisolated private static func osascript(_ source: String) async throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { p in
                let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: (p.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}
