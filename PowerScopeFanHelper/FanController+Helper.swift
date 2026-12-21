import Foundation

extension FanController {
    /// The helper's controller: real SMC writes, the chip average from `ThermalReader`, and the
    /// self-test result kept in `FanHelperProtocol.methodFile`.
    static let shared: FanController = {
        let writer = SMCWriter()
        if !writer.isAvailable { fanHelperLog.error("AppleSMC is not available") }
        let thermal = ThermalReader()
        return FanController(writer: writer,
                             chipTemperature: { thermal.read(includeSensors: false).chipTemperature },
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
