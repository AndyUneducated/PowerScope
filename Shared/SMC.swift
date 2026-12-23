import Foundation
import IOKit

/// Minimal read-only client for the System Management Controller (AppleSMC).
/// Reading sensor keys does not need root on Apple Silicon.
///
/// Apple Silicon only: the key set and the byte order of the values differ on Intel (`B0AV`
/// is a big-endian `ui16` there), so on any other architecture the SMC is never opened and
/// every read is empty rather than wrong.
final class SMC {
    static let shared = SMC(open: SMC.openAppleSMC)

    /// A failed open is tried again on a later read, at most this often.
    static let retryInterval: TimeInterval = 1

    private var connection: io_connect_t = 0
    private let open: () -> io_connect_t
    private let uptime: () -> TimeInterval
    private var lastOpenAttempt = -TimeInterval.infinity
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private var cachedKeys: [String]?

    // Offsets into the 80-byte SMCKeyData_t structure used by the AppleSMC user client.
    private enum Offset {
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let command = 42
        static let index = 44
        static let bytes = 48
    }

    private enum Command: UInt8 {
        case readBytes = 5
        case readKeyInfo = 9
        case readIndex = 8
    }

    /// - Parameters:
    ///   - open: opens the user client and returns the connection, or 0 when it cannot.
    ///   - uptime: seconds on a clock that does not go back, to space out the retries.
    init(open: @escaping () -> io_connect_t,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.open = open
        self.uptime = uptime
        _ = connect()
    }

    /// A connection to AppleSMC, or 0 when the service is missing, the open fails, or this is
    /// not Apple Silicon.
    nonisolated static func openAppleSMC() -> io_connect_t {
        #if arch(arm64)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS ? connection : 0
        #else
        return 0
        #endif
    }

    /// True with an open connection. Without one, opens it, unless that was tried less than
    /// `retryInterval` ago: an SMC that could not be opened at launch is picked up later.
    private func connect() -> Bool {
        if connection != 0 { return true }
        let now = uptime()
        guard now - lastOpenAttempt >= Self.retryInterval else { return false }
        lastOpenAttempt = now
        connection = open()
        return connection != 0
    }

    var isAvailable: Bool { connect() }

    /// Reads a numeric key. Returns nil if the key does not exist or has an unsupported type.
    func value(_ key: String) -> Double? {
        guard let raw = rawValue(key) else { return nil }
        return SMC.decode(raw.bytes, type: raw.type)
    }

    /// Raw bytes and four-char type of a key, for types `decode` does not handle.
    func rawValue(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard connect(), let code = fourCC(key), let info = info(for: code) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        write(code, into: &input, at: Offset.key)
        write(info.size, into: &input, at: Offset.dataSize)
        input[Offset.command] = Command.readBytes.rawValue
        guard let output = call(input), output[Offset.result] == 0 else { return nil }
        let bytes = Array(output[Offset.bytes ..< Offset.bytes + Int(min(info.size, 32))])
        return (typeName(info.type), bytes)
    }

    /// Number of keys the SMC exposes (`#KEY`, a big-endian ui32 even on Apple Silicon).
    func keyCount() -> Int? {
        guard let raw = rawValue("#KEY"), raw.bytes.count >= 4 else { return nil }
        return SMC.decodeKeyCount(raw.bytes)
    }

    static func decodeKeyCount(_ bytes: [UInt8]) -> Int {
        bytes.prefix(4).reduce(0) { $0 << 8 | Int($1) }
    }

    /// Key name at the given index, or nil past the end / on failure.
    func key(at index: Int) -> String? {
        guard connect(), index >= 0 else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        write(UInt32(index), into: &input, at: Offset.index)
        input[Offset.command] = Command.readIndex.rawValue
        guard let output = call(input), output[Offset.result] == 0 else { return nil }
        return typeName(read(output, at: Offset.key))
    }

    /// Names of every key, enumerated once and cached. Reads names only, never values.
    /// A failed enumeration (no `#KEY`, or no names) is not cached, so a later call retries.
    func allKeys() -> [String] {
        if let cachedKeys { return cachedKeys }
        guard let count = keyCount() else { return [] }
        let keys = (0 ..< count).compactMap { key(at: $0) }
        if !keys.isEmpty { cachedKeys = keys }
        return keys
    }

    private func info(for code: UInt32) -> (size: UInt32, type: UInt32)? {
        if let cached = keyInfo[code] { return cached }
        var input = [UInt8](repeating: 0, count: 80)
        write(code, into: &input, at: Offset.key)
        input[Offset.command] = Command.readKeyInfo.rawValue
        guard let output = call(input), output[Offset.result] == 0 else { return nil }
        let size = read(output, at: Offset.dataSize)
        let type = read(output, at: Offset.dataType)
        keyInfo[code] = (size, type)
        return (size, type)
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var input = input
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = 80
        let result = IOConnectCallStructMethod(connection, 2, &input, 80, &output, &outputSize)
        return result == KERN_SUCCESS ? output : nil
    }

    /// Apple Silicon SMC values are little-endian.
    static func decode(_ bytes: [UInt8], type: String) -> Double? {
        func le<T: FixedWidthInteger>(_: T.Type) -> T? {
            guard bytes.count >= MemoryLayout<T>.size else { return nil }
            return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case "ui8 ": return le(UInt8.self).map(Double.init)
        case "ui16": return le(UInt16.self).map(Double.init)
        case "ui32": return le(UInt32.self).map(Double.init)
        case "si8 ": return le(Int8.self).map(Double.init)
        case "si16": return le(Int16.self).map(Double.init)
        case "si32": return le(Int32.self).map(Double.init)
        default: return nil
        }
    }

    private func fourCC(_ key: String) -> UInt32? {
        let scalars = Array(key.utf8)
        guard scalars.count == 4 else { return nil }
        return scalars.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func typeName(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private func write(_ value: UInt32, into buffer: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { for i in 0..<4 { buffer[offset + i] = $0[i] } }
    }

    private func read(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        buffer[offset ..< offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }
}

/// Power readings taken straight from SMC sensors.
struct SMCReadings {
    var dcInVoltage: Double?      // V   (VD0R) system power input
    var dcInCurrent: Double?      // A   (ID0R)
    var dcInPower: Double?        // W   (PDTR)
    var systemPower: Double?      // W   (PSTR) total system power
    var batteryVoltage: Double?   // V   (B0AV)
    var batteryCurrent: Double?   // A   (B0AC) positive = charging

    static func read() -> SMCReadings {
        let smc = SMC.shared
        return SMCReadings(
            dcInVoltage: smc.value("VD0R"),
            dcInCurrent: smc.value("ID0R"),
            dcInPower: smc.value("PDTR"),
            systemPower: smc.value("PSTR"),
            batteryVoltage: smc.value("B0AV").map { $0 / 1000 },
            batteryCurrent: smc.value("B0AC").map { $0 / 1000 }
        )
    }
}
