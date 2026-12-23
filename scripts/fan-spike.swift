#!/usr/bin/env swift
//
// fan-spike.swift — PowerScope's fan-write spike: can this Mac's fans be driven by writing SMC keys?
//
// What it does (write mode, root only):
//   1. Reads FNum, F0md, F0Ac, F0Mn, F0Mx and checks key types with SMC command 9.
//   2. Method A: writes F0md = 1 and F0Tg = whichever of min + 0.25·(max − min) and
//      min + 0.75·(max − min) is farther from F0Ac read just before the write (clamped to
//      [F0Mn, F0Mx], so the fan always has to move), then holds for 10 s,
//      printing elapsed, F0Ac, F0Tg and F0md once per second. Restores F0md = 0.
//   3. Restores automatic and waits 5 s so the fan settles, printing F0Ac.
//   4. Method B: same as A, but first writes Ftst = 1 (only if Ftst exists and is ui8),
//      and after restoring F0md = 0 also writes Ftst = 0.
//   5. Prints a verdict per method ("works" = F0Ac moves toward the target by >= 300 rpm
//      within 10 s AND F0md reads 1 throughout) and the final F<n>md values.
//   Only fan 0 is ever written. Writes use command 6 with each key's own size from command 9.
//
// Safety: automatic fan control is restored on every exit path — normal end, thrown error,
// early return (defer), SIGINT/SIGTERM/SIGHUP/SIGQUIT (DispatchSource handlers that restore
// then exit), exit() (atexit), and as a best effort on crashes (SIGABRT/SIGILL/SIGTRAP/
// SIGSEGV/SIGBUS). Restoring means F<n>md = 0 for every fan touched, then Ftst = 0 if set.
// SIGPIPE is ignored, so a closed output pipe (e.g. `| tee` killed by Ctrl-C) cannot kill the
// process before it restores; restores always write first and print afterwards.
// SIGTSTP, SIGTTIN and SIGTTOU are ignored in write mode, so Ctrl-Z (or terminal I/O from the
// background) cannot stop the process while it holds a fan at a fixed target.
// NOT covered: SIGKILL (kill -9, Force Quit) and power loss cannot be caught and may leave
// F0md = 1 (fan held at a fixed target). Recover with:
//   sudo swift scripts/fan-spike.swift --restore     (or reboot)
//
// Run:
//   sudo swift scripts/fan-spike.swift              # the write test (needs root)
//   swift scripts/fan-spike.swift --read-only       # print fan keys only, no root, no writes
//   sudo swift scripts/fan-spike.swift --restore    # force every fan back to automatic (needs root)
//
// Self-contained: does not import any PowerScope code.

import Foundation
import IOKit

setlinebuf(stdout)
// A closed stdout pipe must never kill the process before it restores automatic.
signal(SIGPIPE, SIG_IGN)

// MARK: - Minimal SMC client

// Offsets into the 80-byte SMCKeyData_t used by the AppleSMC user client (selector 2).
let offKey = 0, offSize = 28, offType = 32, offResult = 40, offCommand = 42, offBytes = 48
let cmdReadBytes: UInt8 = 5, cmdWriteBytes: UInt8 = 6, cmdKeyInfo: UInt8 = 9

var smcConnection: io_connect_t = 0

struct KeyInfo { let size: UInt32; let type: String }

func fourCC(_ key: String) -> UInt32 { Array(key.utf8).reduce(0) { $0 << 8 | UInt32($1) } }

func typeName(_ code: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
    return String(bytes: bytes, encoding: .ascii) ?? "????"
}

func put32(_ value: UInt32, _ buffer: inout [UInt8], _ offset: Int) {
    withUnsafeBytes(of: value) { for i in 0..<4 { buffer[offset + i] = $0[i] } }
}

func get32(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
    buffer[offset ..< offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
}

func openSMC() -> Bool {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    return IOServiceOpen(service, mach_task_self_, 0, &smcConnection) == KERN_SUCCESS
}

/// One struct-method call. Returns the output buffer, or nil if the kernel call itself failed.
func smcCall(_ input: [UInt8]) -> [UInt8]? {
    var input = input
    var output = [UInt8](repeating: 0, count: 80)
    var outputSize = 80
    let kr = IOConnectCallStructMethod(smcConnection, 2, &input, 80, &output, &outputSize)
    return kr == KERN_SUCCESS ? output : nil
}

/// Command 9. nil means the key does not exist (or the call failed).
func keyInfo(_ key: String) -> KeyInfo? {
    var input = [UInt8](repeating: 0, count: 80)
    put32(fourCC(key), &input, offKey)
    input[offCommand] = cmdKeyInfo
    guard let out = smcCall(input), out[offResult] == 0 else { return nil }
    return KeyInfo(size: get32(out, offSize), type: typeName(get32(out, offType)))
}

/// Command 5, using the key's own size from command 9.
func readRaw(_ key: String) -> (info: KeyInfo, bytes: [UInt8])? {
    guard let info = keyInfo(key) else { return nil }
    var input = [UInt8](repeating: 0, count: 80)
    put32(fourCC(key), &input, offKey)
    put32(info.size, &input, offSize)
    input[offCommand] = cmdReadBytes
    guard let out = smcCall(input), out[offResult] == 0 else { return nil }
    return (info, Array(out[offBytes ..< offBytes + Int(min(info.size, 32))]))
}

/// Apple Silicon numeric values are little-endian.
func decode(_ bytes: [UInt8], _ type: String) -> Double? {
    func le<T: FixedWidthInteger>(_: T.Type) -> T? {
        guard bytes.count >= MemoryLayout<T>.size else { return nil }
        return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
    }
    switch type {
    case "flt ":
        guard bytes.count >= 4 else { return nil }
        return Double(Float(bitPattern: UInt32(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })))
    case "ui8 ": return le(UInt8.self).map(Double.init)
    case "ui16": return le(UInt16.self).map(Double.init)
    case "ui32": return le(UInt32.self).map(Double.init)
    case "si8 ": return le(Int8.self).map(Double.init)
    case "si16": return le(Int16.self).map(Double.init)
    case "si32": return le(Int32.self).map(Double.init)
    default: return nil
    }
}

func readNumber(_ key: String) -> Double? {
    guard let raw = readRaw(key) else { return nil }
    return decode(raw.bytes, raw.info.type)
}

/// Command 6: key at 0, dataSize at 28 (the key's own size), command at 42, payload at 48.
/// Returns nil on success, or a description of the failure.
func writeRaw(_ key: String, _ payload: [UInt8], size: UInt32) -> String? {
    guard payload.count == Int(size), size <= 32 else { return "payload is \(payload.count) bytes, key size is \(size)" }
    var input = [UInt8](repeating: 0, count: 80)
    put32(fourCC(key), &input, offKey)
    put32(size, &input, offSize)
    input[offCommand] = cmdWriteBytes
    for (i, b) in payload.enumerated() { input[offBytes + i] = b }
    guard let out = smcCall(input) else { return "IOConnectCallStructMethod failed" }
    if out[offResult] != 0 { return String(format: "SMC result byte 0x%02X", out[offResult]) }
    return nil
}

func fmt(_ v: Double?, _ digits: Int = 0) -> String {
    guard let v else { return "n/a" }
    return String(format: "%.\(digits)f", v)
}

// MARK: - Restore state (shared with signal handlers)

/// Guards every write and the restore, so a signal can never interleave with a test write.
let stateLock = NSRecursiveLock()
/// F<n>md keys this run has written (or attempted to write), with their sizes. Restore writes 0 to each.
var touchedModeKeys: [(key: String, size: UInt32)] = []
/// Size of Ftst if this run has set it (or attempted to). Restore writes 0 after the mode keys.
var ftstSetSize: UInt32? = nil
/// Once true (a signal arrived), no further test writes are allowed.
var aborting = false

func zeroPayload(_ size: UInt32) -> [UInt8] { [UInt8](repeating: 0, count: Int(size)) }

/// Restores automatic: F<n>md = 0 for every touched fan, then Ftst = 0 if this run set it.
/// Idempotent. Returns true if every restore write succeeded.
@discardableResult
func restoreAutomatic(verbose: Bool) -> Bool {
    stateLock.lock(); defer { stateLock.unlock() }
    // All writes first; messages are printed only after every restore write has been issued.
    var messages: [String] = []
    var ok = true
    for (key, size) in touchedModeKeys {
        if let err = writeRaw(key, zeroPayload(size), size: size) {
            ok = false; messages.append("  RESTORE FAILED: \(key) = 0: \(err)")
        } else if verbose { messages.append("  restored \(key) = 0 (automatic)") }
    }
    if let size = ftstSetSize {
        if let err = writeRaw("Ftst", zeroPayload(size), size: size) {
            ok = false; messages.append("  RESTORE FAILED: Ftst = 0: \(err)")
        } else if verbose { messages.append("  restored Ftst = 0") }
    }
    for message in messages { print(message) }
    if !ok { print("  Run:  sudo swift scripts/fan-spike.swift --restore   (or reboot)") }
    return ok
}

/// A test write. Records the key for restore *before* writing, and refuses once aborting.
func guardedWrite(_ key: String, _ payload: [UInt8], info: KeyInfo) -> Bool {
    stateLock.lock(); defer { stateLock.unlock() }
    if aborting { print("  skip \(key): aborting"); return false }
    if key.hasPrefix("F"), key.hasSuffix("md"), !touchedModeKeys.contains(where: { $0.key == key }) {
        touchedModeKeys.append((key, info.size))
    }
    if key == "Ftst" { ftstSetSize = info.size }
    if let err = writeRaw(key, payload, size: info.size) {
        print("  WRITE FAILED: \(key): \(err)")
        return false
    }
    return true
}

func fanCount() -> Int { Int(readNumber("FNum") ?? 0) }

func printFinalModes() {
    let modes = (0 ..< max(fanCount(), 1)).map { "F\($0)md=\(fmt(readNumber("F\($0)md")))" }
    print("Final modes: " + modes.joined(separator: "  ") + "   (0 = automatic)")
    if keyInfo("Ftst") != nil { print("Final Ftst=\(fmt(readNumber("Ftst")))") }
}

var signalSources: [DispatchSourceSignal] = []
let signalQueue = DispatchQueue(label: "fan-spike.signals")

/// Best effort on a crash: write the restore keys without locking or printing, then re-raise.
let crashHandler: @convention(c) (Int32) -> Void = { sig in
    for (key, size) in touchedModeKeys { _ = writeRaw(key, zeroPayload(size), size: size) }
    if let size = ftstSetSize { _ = writeRaw("Ftst", zeroPayload(size), size: size) }
    signal(sig, SIG_DFL)
    raise(sig)
}

func installSafetyHandlers() {
    for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
        signal(sig, SIG_IGN) // let the DispatchSource receive it instead of killing the process
        let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
        source.setEventHandler {
            stateLock.lock()
            aborting = true
            let restored = restoreAutomatic(verbose: false) // restore before any output
            print(restored ? "\nCaught signal \(sig) — restored automatic fan control."
                           : "\nCaught signal \(sig) — RESTORING AUTOMATIC FAN CONTROL FAILED (see above).")
            restoreAutomatic(verbose: true)
            printFinalModes()
            exit(128 + sig)
        }
        source.resume()
        signalSources.append(source)
    }
    for sig in [SIGABRT, SIGILL, SIGTRAP, SIGSEGV, SIGBUS] { signal(sig, crashHandler) }
    // A stopped process cannot restore: do not let Ctrl-Z, or terminal I/O from the background,
    // stop it while a fan is held.
    for sig in [SIGTSTP, SIGTTIN, SIGTTOU] { signal(sig, SIG_IGN) }
    atexit { restoreAutomatic(verbose: false) }
}

// MARK: - Read-only mode

func runReadOnly() {
    let n = fanCount()
    print("FNum = \(n)")
    for i in 0 ..< n {
        let parts = ["Ac", "Tg", "Mn", "Mx", "md"].map { suffix -> String in
            let key = "F\(i)\(suffix)"
            guard let raw = readRaw(key) else { return "\(key)=absent" }
            return "\(key)=\(fmt(decode(raw.bytes, raw.info.type))) [\(raw.info.type.trimmingCharacters(in: .whitespaces))/\(raw.info.size)]"
        }
        print("Fan \(i): " + parts.joined(separator: "  "))
    }
    if let raw = readRaw("Ftst") {
        print("Ftst present: value=\(fmt(decode(raw.bytes, raw.info.type))) [\(raw.info.type.trimmingCharacters(in: .whitespaces))/\(raw.info.size)]")
    } else if let info = keyInfo("Ftst") {
        print("Ftst present [\(info.type)/\(info.size)] but unreadable")
    } else {
        print("Ftst not present")
    }
}

// MARK: - Restore mode

/// Forces every fan back to automatic: F<n>md = 0 for each fan whose md reads non-zero
/// (or can't be read), then Ftst = 0 if Ftst exists. Same type/size checks as the test.
func runRestore() -> Bool {
    var ok = true
    var messages: [String] = []
    let n = fanCount()
    if n < 1 { messages.append("FNum unreadable or 0; no fans to restore"); ok = false }
    for i in 0 ..< n {
        let key = "F\(i)md"
        guard let info = keyInfo(key) else { messages.append("\(key) not present, skipped"); continue }
        guard info.type == "ui8 ", info.size == 1 else {
            ok = false; messages.append("\(key) is [\(info.type)/\(info.size)], expected [ui8 /1]; refusing to write"); continue
        }
        let md = readNumber(key)
        if md == 0 { messages.append("\(key) already 0 (automatic)"); continue }
        if let err = writeRaw(key, zeroPayload(info.size), size: info.size) {
            ok = false; messages.append("\(key) = 0 FAILED: \(err)")
        } else { messages.append("\(key) was \(fmt(md)), wrote 0") }
    }
    if let info = keyInfo("Ftst") {
        if info.type == "ui8 ", info.size == 1 {
            if let err = writeRaw("Ftst", zeroPayload(info.size), size: info.size) {
                ok = false; messages.append("Ftst = 0 FAILED: \(err)")
            } else { messages.append("wrote Ftst = 0") }
        } else {
            ok = false; messages.append("Ftst is [\(info.type)/\(info.size)], expected [ui8 /1]; refusing to write")
        }
    } else { messages.append("Ftst not present") }
    for message in messages { print(message) }
    printFinalModes()
    return ok
}

// MARK: - Write test

struct SpikeError: Error, CustomStringConvertible { let description: String }

struct Context { let mdInfo: KeyInfo; let tgInfo: KeyInfo; let mn: Double; let mx: Double }

/// Of the 25 % and 75 % points of [mn, mx], the one farther from the current speed, so a working
/// write must move the fan by a clear margin. Clamped to [mn, mx]. Returns the target and why.
func chooseTarget(ac: Double, mn: Double, mx: Double) -> (target: Double, reason: String) {
    let low = mn + 0.25 * (mx - mn), high = mn + 0.75 * (mx - mn)
    let pickHigh = abs(high - ac) >= abs(low - ac)
    let target = min(max(pickHigh ? high : low, mn), mx)
    let reason = "F0Ac \(fmt(ac)) is \(fmt(abs(high - ac))) rpm from 75 % (\(fmt(high))) and "
        + "\(fmt(abs(low - ac))) rpm from 25 % (\(fmt(low))); chose \(pickHigh ? "75 %" : "25 %") (farther)"
    return (target, reason)
}

struct MethodResult { let name: String; let verdict: String }

func uint8Payload(_ value: UInt8, _ info: KeyInfo) -> [UInt8] {
    var p = zeroPayload(info.size); p[0] = value; return p
}

func floatPayload(_ value: Double, _ info: KeyInfo) -> [UInt8] {
    withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { Array($0) }
}

func runMethod(_ name: String, useFtst: Bool, _ ctx: Context) -> MethodResult {
    print("\n=== Method \(name)\(useFtst ? " (Ftst = 1, then F0md = 1 + F0Tg)" : " (F0md = 1 + F0Tg)") ===")
    if useFtst {
        guard let info = keyInfo("Ftst") else {
            print("Ftst not present — skipping method \(name)")
            return MethodResult(name: name, verdict: "SKIPPED (Ftst not present)")
        }
        guard info.type == "ui8 ", info.size == 1 else {
            print("Ftst is [\(info.type)/\(info.size)], expected [ui8 /1] — refusing to write, skipping method \(name)")
            return MethodResult(name: name, verdict: "SKIPPED (Ftst type \(info.type)/\(info.size))")
        }
        guard guardedWrite("Ftst", uint8Payload(1, info), info: info) else {
            restoreAutomatic(verbose: true)
            return MethodResult(name: name, verdict: "DOES NOT WORK (Ftst = 1 write failed)")
        }
        print("  wrote Ftst = 1")
    }

    guard let ac0 = readNumber("F0Ac") else {
        restoreAutomatic(verbose: true)
        return MethodResult(name: name, verdict: "SKIPPED (could not read F0Ac before writing)")
    }
    let (target, reason) = chooseTarget(ac: ac0, mn: ctx.mn, mx: ctx.mx)
    guard target >= ctx.mn, target <= ctx.mx else {
        restoreAutomatic(verbose: true)
        return MethodResult(name: name, verdict: "SKIPPED (target \(fmt(target)) outside [\(fmt(ctx.mn)), \(fmt(ctx.mx))])")
    }
    print("  baseline F0Ac = \(fmt(ac0)), target = \(fmt(target))")
    print("  target choice: \(reason)")

    guard guardedWrite("F0md", uint8Payload(1, ctx.mdInfo), info: ctx.mdInfo) else {
        restoreAutomatic(verbose: true)
        return MethodResult(name: name, verdict: "DOES NOT WORK (F0md = 1 write failed)")
    }
    print("  wrote F0md = 1")
    guard guardedWrite("F0Tg", floatPayload(target, ctx.tgInfo), info: ctx.tgInfo) else {
        restoreAutomatic(verbose: true)
        return MethodResult(name: name, verdict: "DOES NOT WORK (F0Tg write failed)")
    }
    print("  wrote F0Tg = \(fmt(target))")

    let start = Date()
    var mdAlwaysOne = true
    var bestToward = -Double.infinity
    let direction: Double = ac0 <= target ? 1 : -1
    for second in 0 ... 10 {
        if second > 0 { Thread.sleep(until: start.addingTimeInterval(Double(second))) }
        let ac = readNumber("F0Ac"), tg = readNumber("F0Tg"), md = readNumber("F0md")
        let elapsed = String(format: "%4.1f", Date().timeIntervalSince(start))
        print("  t=\(elapsed)s  F0Ac=\(fmt(ac))  F0Tg=\(fmt(tg))  F0md=\(fmt(md))")
        if md != 1 { mdAlwaysOne = false }
        if let ac { bestToward = max(bestToward, (ac - ac0) * direction) }
    }

    print("  restoring automatic…")
    restoreAutomatic(verbose: true)

    let moved = bestToward.isFinite ? bestToward : 0
    var verdict: String
    if moved >= 300 && mdAlwaysOne {
        verdict = "WORKS (F0Ac moved \(fmt(moved)) rpm toward target; F0md read 1 throughout)"
    } else {
        var why: [String] = []
        if moved < 300 { why.append("F0Ac moved only \(fmt(moved)) rpm toward target") }
        if !mdAlwaysOne { why.append("F0md did not read 1 throughout") }
        verdict = "DOES NOT WORK (" + why.joined(separator: "; ") + ")"
    }
    if abs(target - ac0) < 300 {
        verdict += " — NOTE: baseline was within 300 rpm of target, result inconclusive"
    }
    return MethodResult(name: name, verdict: verdict)
}

func settle() {
    print("\n--- Automatic restored; settling 5 s ---")
    let start = Date()
    for second in 1 ... 5 {
        Thread.sleep(until: start.addingTimeInterval(Double(second)))
        print("  t=\(second)s  F0Ac=\(fmt(readNumber("F0Ac")))  F0md=\(fmt(readNumber("F0md")))")
    }
}

func runSpike() throws -> [MethodResult] {
    installSafetyHandlers()
    defer {
        print("\nFinal restore:")
        if !restoreAutomatic(verbose: true) { print("  WARNING: a restore write failed — run `sudo swift scripts/fan-spike.swift --restore` (or reboot)") }
    }

    let fans = fanCount()
    print("FNum = \(fans)")
    guard fans >= 1 else { throw SpikeError(description: "FNum is \(fans); no fan to test") }

    guard let mdInfo = keyInfo("F0md") else { throw SpikeError(description: "F0md not present") }
    guard mdInfo.type == "ui8 ", mdInfo.size == 1 else {
        throw SpikeError(description: "F0md is [\(mdInfo.type)/\(mdInfo.size)], expected [ui8 /1]; refusing to write")
    }
    guard let tgInfo = keyInfo("F0Tg") else { throw SpikeError(description: "F0Tg not present") }
    guard tgInfo.type == "flt ", tgInfo.size == 4 else {
        throw SpikeError(description: "F0Tg is [\(tgInfo.type)/\(tgInfo.size)], expected [flt /4]; refusing to write")
    }
    guard let md0 = readNumber("F0md"), let ac = readNumber("F0Ac"),
          let mn = readNumber("F0Mn"), let mx = readNumber("F0Mx") else {
        throw SpikeError(description: "could not read F0md/F0Ac/F0Mn/F0Mx")
    }
    print("F0md = \(fmt(md0))  F0Ac = \(fmt(ac))  F0Mn = \(fmt(mn))  F0Mx = \(fmt(mx))")
    guard md0 == 0 else {
        throw SpikeError(description: "F0md is \(fmt(md0)), not automatic — another fan tool may be in control; quit it first")
    }
    guard mn.isFinite, mx.isFinite, mn > 0, mn < mx else {
        throw SpikeError(description: "F0Mn/F0Mx look wrong (\(mn), \(mx))")
    }
    let ctx = Context(mdInfo: mdInfo, tgInfo: tgInfo, mn: mn, mx: mx)

    var results: [MethodResult] = []
    results.append(runMethod("A", useFtst: false, ctx))
    settle()
    results.append(runMethod("B", useFtst: true, ctx))
    return results
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())

guard args.isEmpty || args == ["--read-only"] || args == ["--restore"] else {
    print("usage: sudo swift scripts/fan-spike.swift           (write test, needs root)")
    print("       swift scripts/fan-spike.swift --read-only    (print fan keys, no writes)")
    print("       sudo swift scripts/fan-spike.swift --restore (force all fans to automatic, needs root)")
    exit(2)
}

guard openSMC() else {
    print("Could not open AppleSMC.")
    exit(1)
}

if args == ["--read-only"] {
    runReadOnly()
    exit(0)
}

guard geteuid() == 0 else {
    print("Refusing to run: writing fan keys needs root.")
    print("Run:  sudo swift scripts/fan-spike.swift\(args == ["--restore"] ? " --restore" : "")")
    print("(or without root:  swift scripts/fan-spike.swift --read-only)")
    exit(1)
}

if args == ["--restore"] {
    exit(runRestore() ? 0 : 1)
}

do {
    let results = try runSpike()
    print("\n=== Verdicts ===")
    for r in results { print("Method \(r.name): \(r.verdict)") }
} catch {
    print("\nStopped: \(error)")
}
printFinalModes()
