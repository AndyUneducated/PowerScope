import Foundation
import IOKit

/// AppleSMC client that can write fan keys. Writing needs root; this runs only in the helper.
///
/// Same wire format as the reader (`SMC`) and the fan-write spike (`scripts/fan-spike.swift`): an 80-byte SMCKeyData_t through
/// selector 2. A write (command 6) always uses the key's own size and is refused unless the key's
/// type (from command 9) is the one expected: `F<n>md` (or `F<n>Md`) and `Ftst` must be `ui8 `/1
/// and `F<n>Tg` must be `flt `/4 (little-endian Float32 on Apple Silicon).
///
/// A connection that could not be opened is opened again on the next call, so an SMC that was
/// not ready when the helper started does not stay unavailable.
final class SMCWriter: FanSMCWriting {
    struct KeyInfo: Equatable {
        let size: UInt32
        let type: String
    }

    enum WriteError: Error, CustomStringConvertible {
        case unavailable
        case missingKey(String)
        case unexpectedType(String, KeyInfo)
        case callFailed(String)
        case smcResult(String, UInt8)

        var description: String {
            switch self {
            case .unavailable: "AppleSMC is not available"
            case let .missingKey(key): "\(key) does not exist"
            case let .unexpectedType(key, info): "\(key) is [\(info.type)/\(info.size)], refusing to write"
            case let .callFailed(key): "IOConnectCallStructMethod failed for \(key)"
            case let .smcResult(key, code): String(format: "SMC rejected %@ (result 0x%02X)", key, code)
            }
        }
    }

    private enum Offset {
        static let key = 0, dataSize = 28, dataType = 32, result = 40, command = 42, bytes = 48
    }

    private enum Command: UInt8 {
        case readBytes = 5, writeBytes = 6, readKeyInfo = 9
    }

    private var connection: io_connect_t = 0
    private var infoCache: [String: KeyInfo] = [:]

    init() {
        open()
    }

    /// Opens the connection unless it is already open. Returns whether it is open now.
    @discardableResult
    private func open() -> Bool {
        if connection != 0 { return true }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) != KERN_SUCCESS { connection = 0 }
        return connection != 0
    }

    /// Tries to open the connection if it is not open yet.
    var isAvailable: Bool { open() }

    // MARK: Reading

    func info(_ key: String) -> KeyInfo? {
        if let cached = infoCache[key] { return cached }
        guard let code = Self.fourCC(key) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put32(code, &input, Offset.key)
        input[Offset.command] = Command.readKeyInfo.rawValue
        guard let out = call(input), out[Offset.result] == 0 else { return nil }
        let info = KeyInfo(size: Self.get32(out, Offset.dataSize), type: Self.typeName(Self.get32(out, Offset.dataType)))
        infoCache[key] = info
        return info
    }

    func exists(_ key: String) -> Bool { info(key) != nil }

    func read(_ key: String) -> Double? {
        guard let info = info(key), let code = Self.fourCC(key) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put32(code, &input, Offset.key)
        Self.put32(info.size, &input, Offset.dataSize)
        input[Offset.command] = Command.readBytes.rawValue
        guard let out = call(input), out[Offset.result] == 0 else { return nil }
        let bytes = Array(out[Offset.bytes ..< Offset.bytes + Int(min(info.size, 32))])
        return SMC.decode(bytes, type: info.type)
    }

    // MARK: Writing

    /// Writes a one-byte unsigned value (the fan mode key, `Ftst`).
    func writeUInt8(_ key: String, _ value: UInt8) throws {
        let info = try expect(key, type: "ui8 ", size: 1)
        try write(key, [value], size: info.size)
    }

    /// Writes a little-endian Float32 (`F<n>Tg`).
    func writeFloat(_ key: String, _ value: Double) throws {
        let info = try expect(key, type: "flt ", size: 4)
        let payload = withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { Array($0) }
        try write(key, payload, size: info.size)
    }

    private func expect(_ key: String, type: String, size: UInt32) throws -> KeyInfo {
        guard open() else { throw WriteError.unavailable }
        guard let info = info(key) else { throw WriteError.missingKey(key) }
        guard info.type == type, info.size == size else { throw WriteError.unexpectedType(key, info) }
        return info
    }

    private func write(_ key: String, _ payload: [UInt8], size: UInt32) throws {
        guard let code = Self.fourCC(key) else { throw WriteError.missingKey(key) }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put32(code, &input, Offset.key)
        Self.put32(size, &input, Offset.dataSize)
        input[Offset.command] = Command.writeBytes.rawValue
        for (i, byte) in payload.enumerated() { input[Offset.bytes + i] = byte }
        guard let out = call(input) else { throw WriteError.callFailed(key) }
        if out[Offset.result] != 0 { throw WriteError.smcResult(key, out[Offset.result]) }
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        guard open() else { return nil }
        var input = input
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = 80
        let kr = IOConnectCallStructMethod(connection, 2, &input, 80, &output, &outputSize)
        return kr == KERN_SUCCESS ? output : nil
    }

    // MARK: Encoding

    private static func fourCC(_ key: String) -> UInt32? {
        let scalars = Array(key.utf8)
        guard scalars.count == 4 else { return nil }
        return scalars.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func typeName(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private static func put32(_ value: UInt32, _ buffer: inout [UInt8], _ offset: Int) {
        withUnsafeBytes(of: value) { for i in 0 ..< 4 { buffer[offset + i] = $0[i] } }
    }

    private static func get32(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
        buffer[offset ..< offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }
}
