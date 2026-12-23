import Foundation
import Testing
@testable import PowerScope

struct HelperInstallerTests {
    private let exe = "/Applications/Power Scope's \"Beta\" $HOME `x` \\.app/Contents/MacOS/PowerScope"
    private let appHash = String(repeating: "a1", count: 20)
    private let helperHash = String(repeating: "b2", count: 20)
    private let helperSource = "/Applications/PowerScope.app/Contents/Library/LaunchServices/local.powerscope.fanhelper"

    private func script(executable: String = "/Applications/PowerScope.app/Contents/MacOS/PowerScope") -> String {
        HelperInstaller.installScript(helperSource: helperSource, helperCDHash: helperHash,
                                      client: FanClientRecord(path: executable, cdhash: appHash))!
    }

    @Test func locationMustBeApplications() {
        let msg = "Move PowerScope to the Applications folder to enable fan control."
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/PowerScope.app/Contents/MacOS/PowerScope") == nil)
        #expect(HelperInstaller.locationProblem(executablePath: "/Users/me/Applications/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/../tmp/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/private/var/folders/x/AppTranslocation/y/d/PowerScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/Power\nScope.app/Contents/MacOS/PowerScope") == msg)
        #expect(HelperInstaller.locationProblem(executablePath: "/Applications/PowerScope") == msg)
    }

    @Test func installScriptInstallsEveryFileAsRoot() {
        let script = script()
        #expect(script.hasPrefix("set -e\n"))
        #expect(script.contains("/usr/bin/printf '%s\\n%s\\n' '/Applications/PowerScope.app/Contents/MacOS/PowerScope' '\(appHash)' > '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("/usr/sbin/chown root:wheel '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("/bin/chmod 0644 '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client'"))
        #expect(script.contains("> '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.contains("/usr/sbin/chown root:wheel '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.contains("/bin/chmod 0644 '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'"))
        #expect(script.hasSuffix("/bin/launchctl bootstrap system '/Library/LaunchDaemons/local.powerscope.fanhelper.plist'\n"))
        #expect(script.contains("/bin/rm -f '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method'"))
    }

    /// The helper is staged root-only, its signature verified against the expected cdhash, and
    /// only then made executable for others and moved; nothing is replaced before the check.
    @Test func installScriptVerifiesStagedHelperBeforeChangingAnything() {
        let script = script()
        let lines = script.split(separator: "\n").map(String.init)
        func index(_ prefix: String) -> Int? { lines.firstIndex { $0.hasPrefix(prefix) } }
        #expect(lines.contains("STAGE=$(/usr/bin/mktemp /Library/PrivilegedHelperTools/.local.powerscope.fanhelper.XXXXXX)"))
        #expect(lines.contains("/usr/bin/install -o root -g wheel -m 0700 '\(helperSource)' \"$STAGE\""))
        #expect(index("/usr/bin/xattr -c \"$STAGE\"")! < index("/usr/bin/codesign --verify")!)
        #expect(lines.contains("/usr/bin/codesign --verify --strict --arch \(HelperInstaller.nativeArchitecture) -R '=cdhash H\"\(helperHash)\"' \"$STAGE\" || { /bin/rm -f \"$STAGE\"; echo POWERSCOPE_HELPER_CHANGED >&2; exit 3; }"))
        #expect(["arm64", "x86_64"].contains(HelperInstaller.nativeArchitecture))
        #expect(lines.contains("/bin/chmod 0755 \"$STAGE\""))
        #expect(lines.contains("/bin/mv -f \"$STAGE\" '/Library/PrivilegedHelperTools/local.powerscope.fanhelper'"))
        #expect(!script.contains("codesign -d"))
        let install = index("/usr/bin/install"), check = index("/usr/bin/codesign --verify"),
            chmod = index("/bin/chmod 0755 \"$STAGE\""), bootout = index("/bin/launchctl bootout"),
            method = index("/bin/rm -f '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method'"),
            move = index("/bin/mv -f \"$STAGE\"")
        #expect([install, check, chmod, bootout, method, move].allSatisfy { $0 != nil })
        #expect(install! < check! && check! < chmod! && chmod! < bootout! && check! < method! && check! < move!)
        // The helper is never copied straight from the bundle to its final path.
        #expect(!script.contains("'\(helperSource)' '/Library/PrivilegedHelperTools/local.powerscope.fanhelper'"))
    }

    /// The requirement survives both quoting layers intact.
    @Test func verifyLineQuotingSurvivesAppleScript() throws {
        let line = HelperInstaller.verifyLine(cdhash: helperHash)
        let out = try run("/usr/bin/osascript", ["-e", "return " + HelperInstaller.appleScriptString(line)])
        #expect(out.out == line + "\n")
        #expect(line.contains("'=cdhash H\"\(helperHash)\"'"))
    }

    @Test func badHashesYieldNoScript() {
        let client = FanClientRecord(path: "/Applications/PowerScope.app/Contents/MacOS/PowerScope", cdhash: appHash)
        #expect(HelperInstaller.installScript(helperSource: helperSource, helperCDHash: "abc' ; rm -rf / '", client: client) == nil)
        #expect(HelperInstaller.installScript(helperSource: helperSource, helperCDHash: String(helperHash.dropLast()), client: client) == nil)
        var bad = client
        bad.cdhash = "not-a-hash"
        #expect(HelperInstaller.installScript(helperSource: helperSource, helperCDHash: helperHash, client: bad) == nil)
        #expect(HelperInstaller.installScript(helperSource: helperSource, helperCDHash: helperHash.uppercased(), client: client) != nil)
    }

    /// Runs the generated verify line, unprivileged, on temp copies of a real ad-hoc-signed
    /// binary (the built helper): the original passes; a copy with one code byte patched fails
    /// (although `codesign -d` still shows the same CDHash), and so does the original checked
    /// against another hash. Each failure removes the file and exits 3 with the marker.
    @Test func verifyLineRejectsPatchedBinary() throws {
        let helper = Bundle.main.bundleURL.appending(path: FanHelperProtocol.embeddedHelperSubpath).path
        try #require(FileManager.default.fileExists(atPath: helper))
        let expected = try #require(HelperInstaller.cdhash(ofFileAt: helper))
        let dir = FileManager.default.temporaryDirectory.appending(path: "verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func stage(_ name: String, patch: Bool) throws -> String {
            let url = dir.appending(path: name)
            var data = try Data(contentsOf: URL(fileURLWithPath: helper))
            if patch {
                let offset = try #require(Self.codeSignatureOffset(data)) / 2
                data[offset] ^= 0xFF
            }
            try data.write(to: url)
            return url.path
        }
        func verify(_ path: String, hash: String) throws -> (out: String, err: String, status: Int32) {
            try run("/bin/sh", ["-c", "STAGE=\(HelperInstaller.shellQuote(path)); "
                                + HelperInstaller.verifyLine(cdhash: hash) + "; echo ok"])
        }

        let original = try stage("original", patch: false)
        let ok = try verify(original, hash: expected)
        #expect(ok.out == "ok\n")
        #expect(ok.status == 0)
        #expect(FileManager.default.fileExists(atPath: original))

        let patched = try stage("patched", patch: true)
        // The display-only check the old script used cannot tell the difference.
        let shown = try run("/usr/bin/codesign", ["-dvvv", patched])
        #expect((shown.out + shown.err).contains("CDHash=\(expected)"))
        let bad = try verify(patched, hash: expected)
        #expect(bad.out == "")
        #expect(bad.status == 3)
        #expect(bad.err.contains(HelperInstaller.helperChangedMarker))
        #expect(!FileManager.default.fileExists(atPath: patched))

        let other = try stage("other", patch: false)
        let wrong = try verify(other, hash: String(repeating: "0", count: 40))
        #expect(wrong.status == 3)
        #expect(wrong.err.contains(HelperInstaller.helperChangedMarker))
    }

    /// A Release build is universal (arm64 + x86_64), and each slice has its own cdhash. The app
    /// pins the slice this Mac runs, so the root script must check that slice only; checking
    /// every slice against one hash failed every install of a universal build.
    @Test func verifyLineAcceptsUniversalBinary() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "universal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "t.c").path, binary = dir.appending(path: "t").path
        try "int main(void) { return 0; }\n".write(toFile: source, atomically: true, encoding: .utf8)
        let built = try run("/usr/bin/xcrun", ["clang", "-arch", "arm64", "-arch", "x86_64", "-o", binary, source])
        try #require(built.status == 0, "\(built.err)")
        let signed = try run("/usr/bin/codesign", ["-s", "-", "-f", "-o", "runtime", binary])
        try #require(signed.status == 0, "\(signed.err)")
        let archs = try run("/usr/bin/lipo", ["-archs", binary])
        try #require(archs.out.contains("arm64") && archs.out.contains("x86_64"))

        let expected = try #require(HelperInstaller.cdhash(ofFileAt: binary))
        let result = try run("/bin/sh", ["-c", "STAGE=\(HelperInstaller.shellQuote(binary)); "
                                         + HelperInstaller.verifyLine(cdhash: expected) + "; echo ok"])
        #expect(result.out == "ok\n", "\(result.err)")
        #expect(result.status == 0)
    }

    /// File offset of the code signature (`LC_CODE_SIGNATURE` dataoff) in a thin 64-bit Mach-O.
    private static func codeSignatureOffset(_ data: Data) -> Int? {
        func u32(_ at: Int) -> UInt32 {
            data.subdata(in: at ..< at + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        }
        guard data.count > 32, u32(0) == 0xFEED_FACF else { return nil }
        var at = 32
        for _ in 0 ..< Int(u32(16)) {
            let cmd = u32(at), size = Int(u32(at + 4))
            if cmd == 0x1D { return Int(u32(at + 8)) }
            at += size
        }
        return nil
    }

    /// Security's cdhash for the embedded helper is the `CDHash=` that `codesign -dvvv` prints,
    /// so the app's expected value and the root script's check agree.
    @Test func securityCDHashMatchesCodesign() throws {
        let path = Bundle.main.bundleURL.appending(path: FanHelperProtocol.embeddedHelperSubpath).path
        try #require(FileManager.default.fileExists(atPath: path))
        let fromSecurity = try #require(HelperInstaller.cdhash(ofFileAt: path))
        let out = try run("/usr/bin/codesign", ["-dvvv", path])
        let fromCodesign = (out.out + out.err).split(separator: "\n").first { $0.hasPrefix("CDHash=") }
            .map { String($0.dropFirst("CDHash=".count)) }
        #expect(fromCodesign == fromSecurity)
        #expect(HelperInstaller.selfCDHash().map(FanClientRecord.isCDHash) == true)
    }

    /// M9: if the old helper is still loaded after the wait, both scripts stop with a clear
    /// message before replacing or removing any installed file.
    @Test func scriptsStopIfTheOldHelperIsStillLoaded() throws {
        let check = "if /bin/launchctl print system/local.powerscope.fanhelper >/dev/null 2>&1; then echo '\(HelperInstaller.stillRunningMessage)' >&2; exit 4; fi"
        for script in [script(), HelperInstaller.uninstallScript()] {
            let lines = script.split(separator: "\n").map(String.init)
            let bootout = try #require(lines.firstIndex { $0.hasPrefix("/bin/launchctl bootout") })
            let wait = try #require(lines.firstIndex { $0.contains("while [ $i -lt 50 ] && /bin/launchctl print") })
            let stop = try #require(lines.firstIndex(of: check))
            #expect(bootout < wait && wait < stop)
            // Everything that changes an installed file comes after the check.
            for (index, line) in lines.enumerated() where line.hasPrefix("/bin/rm -f '") || line.hasPrefix("/bin/mv -f")
                || line.contains("> '/Library/") || line.hasPrefix("/bin/launchctl bootstrap") {
                #expect(index > stop, "\(line)")
            }
            #expect(lines.contains { $0.hasPrefix("/bin/rm -f '") })
        }
        #expect(!HelperInstaller.stillRunningMessage.contains("'"))
    }

    /// `sh -n` parses a script without running any of it.
    @Test func scriptsAreValidShell() throws {
        for script in [script(), HelperInstaller.uninstallScript()] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n", "-c", script]
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
    }

    /// M10: only AppleScript's own "user cancelled" error counts as a cancel.
    @Test func onlyARealCancelIsACancel() {
        #expect(HelperInstaller.isUserCancel(stderr: "0:112: execution error: User canceled. (-128)\n"))
        #expect(HelperInstaller.isUserCancel(stderr: "0:112: execution error: Abgebrochen. (-128)\n"))
        #expect(HelperInstaller.isUserCancel(stderr: "execution error: User canceled."))
        #expect(!HelperInstaller.isUserCancel(stderr: "0:98: execution error: Bootstrap failed: 5: Input/output error -128 (1)\n"))
        #expect(!HelperInstaller.isUserCancel(stderr: "0:98: execution error: install: /tmp/x-128: No such file or directory (71)\n"))
        #expect(!HelperInstaller.isUserCancel(stderr: ""))
    }

    @Test func uninstallScriptRemovesEverything() {
        let script = HelperInstaller.uninstallScript()
        #expect(script.contains("/bin/launchctl bootout system/local.powerscope.fanhelper"))
        for path in [FanHelperProtocol.helperPath, FanHelperProtocol.launchDaemonPath,
                     FanHelperProtocol.clientPathFile, FanHelperProtocol.methodFile] {
            #expect(script.contains("'\(path)'"))
        }
    }

    /// The helper's plist is copied into this test bundle (a membership exception in the
    /// project), so the test reads nothing outside the bundle and needs no folder access.
    @Test func plistMatchesTheHelpersPlist() throws {
        let url = try #require(Bundle(for: TestBundleMarker.self).url(forResource: "local.powerscope.fanhelper", withExtension: "plist"))
        let file = try Data(contentsOf: url)
        let expected = try PropertyListSerialization.propertyList(from: file, format: nil) as? NSDictionary
        let generated = try PropertyListSerialization.propertyList(from: Data(HelperInstaller.launchDaemonPlist.utf8), format: nil) as? NSDictionary
        #expect(expected != nil)
        #expect(generated == expected)
        #expect(!HelperInstaller.launchDaemonPlist.contains("'"))
    }

    /// The shell quoting survives a real `/bin/sh` (nothing privileged runs).
    @Test func shellQuotingRoundTrips() throws {
        let out = try run("/bin/sh", ["-c", "/usr/bin/printf '%s' " + HelperInstaller.shellQuote(exe)])
        #expect(out.out == exe)
    }

    /// The `.client` line written by the script reads back as the same record.
    @Test func clientFileWriterRoundTripsThroughShell() throws {
        let line = script(executable: exe).split(separator: "\n").first { $0.hasPrefix("/usr/bin/printf '%s\\n%s\\n'") }!
        let command = String(line[..<line.range(of: " > ")!.lowerBound])
        let out = try run("/bin/sh", ["-c", command])
        #expect(FanClientRecord.parse(out.out) == FanClientRecord(path: exe, cdhash: appHash))
    }

    /// The AppleScript string literal survives a real `osascript` (a plain `return`, no privileges).
    @Test func appleScriptQuotingRoundTrips() throws {
        let text = exe + "\nline two\ttab"
        let out = try run("/usr/bin/osascript", ["-e", "return " + HelperInstaller.appleScriptString(text)])
        #expect(out.out == text + "\n")
    }

    @Test func appleScriptWrapsTheWholeScriptOnce() {
        let shell = script(executable: exe)
        let apple = HelperInstaller.appleScript(shell)
        #expect(apple == "do shell script " + HelperInstaller.appleScriptString(shell) + " with administrator privileges")
        #expect(shell.contains(HelperInstaller.shellQuote(exe)))
    }

    private func run(_ tool: String, _ args: [String]) throws -> (out: String, err: String, status: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self), p.terminationStatus)
    }
}

struct FanClientRecordTests {
    private let path = "/Applications/PowerScope.app/Contents/MacOS/PowerScope"
    private let hash = String(repeating: "0f", count: 20)
    private let other = String(repeating: "e7", count: 20)

    @Test func roundTrips() {
        let record = FanClientRecord(path: path, cdhash: hash)
        #expect(record.encoded() == path + "\n" + hash + "\n")
        #expect(FanClientRecord.parse(record.encoded()) == record)
        #expect(FanClientRecord.parse(path + "\n" + hash.uppercased()) == record)
    }

    @Test func rejectsOldAndMalformedFiles() {
        #expect(FanClientRecord.parse(path + "\n") == nil)                     // old one-line format
        #expect(FanClientRecord.parse(path) == nil)
        #expect(FanClientRecord.parse("relative/path\n" + hash + "\n") == nil)
        #expect(FanClientRecord.parse(path + "\n" + String(hash.dropLast()) + "\n") == nil)
        #expect(FanClientRecord.parse(path + "\n" + String(repeating: "zz", count: 20) + "\n") == nil)
        #expect(FanClientRecord.parse(path + "\n" + hash + "\nextra\n") == nil)
        #expect(FanClientRecord.parse("") == nil)
    }

    /// The helper's peer decision (`PeerValidator` calls `allows`).
    @Test func peerNeedsPathAndCDHash() {
        let record = FanClientRecord(path: path, cdhash: hash)
        #expect(record.allows(peerPath: path, peerCDHash: hash))
        #expect(record.allows(peerPath: path, peerCDHash: hash.uppercased()))
        #expect(!record.allows(peerPath: path, peerCDHash: other))                       // path-only match
        #expect(!record.allows(peerPath: "/Users/me/PowerScope.app/Contents/MacOS/PowerScope", peerCDHash: hash)) // cdhash-only
        #expect(!record.allows(peerPath: nil, peerCDHash: hash))
        #expect(!record.allows(peerPath: path, peerCDHash: nil))
        // An old one-line file never yields a record, so nothing is allowed.
        #expect(FanClientRecord.parse(path + "\n").map { $0.allows(peerPath: path, peerCDHash: hash) } == nil)
    }
}

extension FanClientRecordTests {
    /// A Release helper refuses a peer that carries `get-task-allow`, or whose entitlements
    /// cannot be read; a DEBUG helper accepts a DEBUG app, which always carries it.
    @Test func releaseHelperRefusesADebuggablePeer() {
        #expect(FanClientRecord.allowsDebugState(peerGetTaskAllow: false, helperIsDebugBuild: false))
        #expect(!FanClientRecord.allowsDebugState(peerGetTaskAllow: true, helperIsDebugBuild: false))
        #expect(!FanClientRecord.allowsDebugState(peerGetTaskAllow: nil, helperIsDebugBuild: false))

        #expect(FanClientRecord.allowsDebugState(peerGetTaskAllow: true, helperIsDebugBuild: true))
        #expect(FanClientRecord.allowsDebugState(peerGetTaskAllow: false, helperIsDebugBuild: true))
        #expect(FanClientRecord.allowsDebugState(peerGetTaskAllow: nil, helperIsDebugBuild: true))
    }

    @Test func entitlementValueReading() {
        #expect(!FanClientRecord.entitlementIsSet(nil))
        #expect(!FanClientRecord.entitlementIsSet(false))
        #expect(!FanClientRecord.entitlementIsSet(kCFBooleanFalse))
        #expect(FanClientRecord.entitlementIsSet(true))
        #expect(FanClientRecord.entitlementIsSet(kCFBooleanTrue))
        #expect(FanClientRecord.entitlementIsSet("yes"))
    }
}

/// Finds this test bundle's resources.
private final class TestBundleMarker {}
