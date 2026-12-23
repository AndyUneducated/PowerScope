import Foundation

/// Which SMC temperature keys are CPU or GPU die sensors, per Mac model.
///
/// Apple does not document these names. Sources and confidence:
///
/// `Mac17,6` (M5 Max MacBook Pro, 18-core CPU: 6 super + 12 performance; 40-core GPU)
/// - CPU: the 18 `Tp` keys of the M5 table in the open-source Stats app
///   (github.com/exelban/stats, `Modules/Sensors/values.swift`, "CPU super core 1–6" and
///   "CPU performance core 1–12"). All 18 exist on this Mac, the count matches the core count,
///   and under load they are the hottest live group (82–95 °C at ~45 % CPU).
///   Confidence: high.
///   Not included: `Tp1E Tp1I Tp1Q Tp1U Tp1g`, a further `Tp` group that reads 10–15 °C below
///   the cores and is not in Stats; role unknown.
/// - GPU: the `Tg` keys of the same Stats M5 table. Seven of the eight exist here (`Tg1g` does
///   not). Stats' list was made for the base M5 (10-core GPU); this Mac exposes 84 `Tg` keys,
///   which all moved together (within ~4 °C of each other, all dropping ~9 °C when the GPU load
///   stopped), so the subset is representative but not complete. Confidence: medium.
/// - Deliberately `.other`: `Tf06` and `Tf16` read exactly 99.3 / 99.6 °C in every sample under
///   changing load, so they behave like limits or setpoints, not live sensors. (On M3 Stats uses
///   `Tf0x`/`Tf1x` as core sensors; on M5 they are not.) `TCMb` (up to 103 °C) is unidentified.
///
/// `TB*` keys are battery sensors on every model (`TB0T` matched ioreg `Temperature` / 100:
/// 31.9 vs 31.89 °C).
///
/// Other models are not listed: Stats has M1–M4 tables, but the model-identifier → chip mapping
/// and the keys could not be checked on hardware here. Unlisted models fall back to "hottest",
/// taken over the die-sensor groups only (`isFallbackDieSensor`): `Tp`, `Tg`, `Te` and `Tf`, the
/// prefixes Stats uses for CPU and GPU cores across M1–M5, minus the known constants. Board,
/// SSD, power-rail and other groups are neither read nor counted there. On Mac17,6 that is 126
/// of the 344 float `T` keys.
nonisolated struct SensorTable {
    private struct Keys {
        var cpu: Set<String>
        var gpu: Set<String>
    }

    private static let m5 = Keys(
        cpu: ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K",
              "Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d",
              "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"],
        gpu: ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]
    )

    private static let models: [String: Keys] = [
        "Mac17,6": m5,
    ]

    /// Keys left out of the die-sensor fallback on Mac17,6: `Tf06` (99.3 °C) and `Tf16` (99.6 °C)
    /// read a fixed value under any load (limits or setpoints, not sensors), and `TCMb` (up to
    /// 103 °C) is unidentified.
    static let constantKeys: Set<String> = ["Tf06", "Tf16", "TCMb"]

    private static let dieSensorPrefixes = ["Tp", "Tg", "Te", "Tf"]

    /// A CPU/GPU die sensor candidate for models without a table.
    static func isFallbackDieSensor(_ key: String) -> Bool {
        !constantKeys.contains(key) && dieSensorPrefixes.contains { key.hasPrefix($0) }
    }

    static func isKnown(model: String) -> Bool {
        models[model] != nil
    }

    static func kind(of key: String, model: String) -> SensorKind {
        if key.hasPrefix("TB") { return .battery }
        guard let keys = models[model] else { return .other }
        if keys.cpu.contains(key) { return .cpu }
        if keys.gpu.contains(key) { return .gpu }
        return .other
    }
}
