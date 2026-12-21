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
                                      client: FanClientRecord(path: executable, cdhash: appHash))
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

    /// The helper is staged root-owned, its cdhash checked, and only then is anything replaced.
    @Test func installScriptVerifiesStagedHelperBeforeChangingAnything() {
        let script = script()
        let lines = script.split(separator: "\n").map(String.init)
        func index(_ prefix: String) -> Int? { lines.firstIndex { $0.hasPrefix(prefix) } }
        #expect(lines.contains("STAGE=$(/usr/bin/mktemp /Library/PrivilegedHelperTools/.local.powerscope.fanhelper.XXXXXX)"))
        #expect(lines.contains("/usr/bin/install -o root -g wheel -m 0755 '\(helperSource)' \"$STAGE\""))
        #expect(lines.contains("GOT=$(/usr/bin/codesign -dvvv \"$STAGE\" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"))
        #expect(lines.contains("if [ \"$GOT\" != '\(helperHash)' ]; then /bin/rm -f \"$STAGE\"; echo POWERSCOPE_HELPER_CHANGED >&2; exit 3; fi"))
        #expect(lines.contains("/bin/mv -f \"$STAGE\" '/Library/PrivilegedHelperTools/local.powerscope.fanhelper'"))
        let check = index("if [ \"$GOT\""), bootout = index("/bin/launchctl bootout"),
            method = index("/bin/rm -f '/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method'"),
            move = index("/bin/mv -f \"$STAGE\"")
        #expect(check != nil && bootout != nil && method != nil && move != nil)
        #expect(check! < bootout! && check! < method! && check! < move!)
        // The helper is never copied straight from the bundle to its final path.
        #expect(!script.contains("'\(helperSource)' '/Library/PrivilegedHelperTools/local.powerscope.fanhelper'"))
    }

    /// The comparison really works in `/bin/sh`: the matching value passes, any other aborts
    /// with the marker. Run with a fake `codesign` output instead of the staged file.
    @Test func cdhashComparisonInShell() throws {
        let check = script().split(separator: "\n").first { $0.hasPrefix("if [ \"$GOT\"") }.map(String.init)!
        let pass = try run("/bin/sh", ["-c", "GOT='\(helperHash)'; STAGE=/nonexistent; \(check); echo ok"])
        #expect(pass.out == "ok\n")
        let fail = try run("/bin/sh", ["-c", "GOT='\(appHash)'; STAGE=/nonexistent; \(check); echo ok"])
        #expect(fail.out == "")
        #expect(fail.err.contains(HelperInstaller.helperChangedMarker))
        #expect(fail.status == 3)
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

    @Test func uninstallScriptRemovesEverything() {
        let script = HelperInstaller.uninstallScript()
        #expect(script.contains("/bin/launchctl bootout system/local.powerscope.fanhelper"))
        for path in [FanHelperProtocol.helperPath, FanHelperProtocol.launchDaemonPath,
                     FanHelperProtocol.clientPathFile, FanHelperProtocol.methodFile] {
            #expect(script.contains("'\(path)'"))
        }
    }

    @Test func plistMatchesTheHelpersPlist() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = try Data(contentsOf: repo.appending(path: "PowerScopeFanHelper/local.powerscope.fanhelper.plist"))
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
