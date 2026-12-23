import Foundation

extension FanEngine {
    /// The helper's engine: real SMC writes, the monotonic clock (`FanEngine.monotonicNow`), the chip average from `ThermalReader`, and the
    /// self-test result kept in `FanHelperProtocol.methodFile`.
    static let shared: FanEngine = {
        let writer = SMCWriter()
        if !writer.isAvailable { fanHelperLog.error("AppleSMC is not available; will keep trying to open it") }
        let thermal = ThermalReader()
        return FanEngine(writer: writer,
                             chipTemperature: { thermal.chipTemperature() },
                             storedMethod: loadMethod(),
                             saveMethod: { saveMethod($0) })
    }()

    nonisolated private static func loadMethod() -> String? {
        guard let text = try? String(contentsOfFile: FanHelperProtocol.methodFile, encoding: .utf8) else { return nil }
        let method = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["plain", "ftst"].contains(method) ? method : nil
    }

    nonisolated private static func saveMethod(_ method: String?) {
        let path = FanHelperProtocol.methodFile
        if let method {
            do {
                try Data((method + "\n").utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
            } catch {
                fanHelperLog.error("could not store write method: \(String(describing: error), privacy: .public)")
            }
        } else {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
