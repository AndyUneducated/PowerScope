import Foundation

/// Names and paths shared by the app and the root fan helper.
nonisolated enum FanHelperProtocol {
    /// Bump whenever the XPC interface or the helper's behaviour changes; the app offers to
    /// update an installed helper whose `status().version` differs.
    /// 2: the client file pins the app's cdhash as well as its path (`FanClientRecord`).
    /// 3: safety timers run on a monotonic clock; re-sending a low speed no longer restarts the
    ///    overheat hold; only mode value 1 counts as manual; the mode key may be `F<n>Md`; the
    ///    `ftst` method waits for the mode write to be accepted; `setManual` is refused while
    ///    the Mac goes to sleep or a self-test is pending; a Release helper refuses a peer that
    ///    carries `get-task-allow`.
    static let version = 3

    static let machServiceName = "local.powerscope.fanhelper"
    static let helperPath = "/Library/PrivilegedHelperTools/local.powerscope.fanhelper"
    static let launchDaemonPath = "/Library/LaunchDaemons/local.powerscope.fanhelper.plist"
    /// Written at install: the PowerScope executable allowed to connect, as a `FanClientRecord`
    /// (path and cdhash, two lines).
    static let clientPathFile = "/Library/PrivilegedHelperTools/local.powerscope.fanhelper.client"
    /// Written by the helper: the write method the self-test found ("plain" or "ftst").
    static let methodFile = "/Library/PrivilegedHelperTools/local.powerscope.fanhelper.method"
    /// Where the helper sits inside the app bundle.
    static let embeddedHelperSubpath = "Contents/Library/LaunchServices/local.powerscope.fanhelper"
}

/// The helper's XPC interface. Replies carry an error message, or nil on success.
@objc nonisolated protocol FanHelperXPC {
    func setAutomatic(reply: @escaping @Sendable (String?) -> Void)
    /// `percent` 0–100 of each fan's own range, applied to all fans, for `seconds` (≤ 1 h).
    func setManual(percent: Double, seconds: Double, reply: @escaping @Sendable (String?) -> Void)
    /// JSON-encoded `FanHelperStatus` (see `FanHelperStatus.decode`).
    func status(reply: @escaping @Sendable (Data) -> Void)
    /// While a manual request is active the app sends this every 2 s
    /// (`FanController.heartbeatInterval`); the helper reverts after `FanSafety.heartbeatTimeout`.
    func heartbeat()
    /// Tries the plain method, then the `Ftst` method (only if the key exists); returns the name
    /// of the first that moved fan 0 ("plain" or "ftst"), or nil. Always ends in automatic.
    /// Takes up to ~30 s (~40 s when the `Ftst` method has to wait for the mode write).
    /// A call during a running self-test gets that run's result.
    func selfTest(reply: @escaping @Sendable (String?) -> Void)
}

nonisolated struct FanHelperStatus: Codable, Equatable, Sendable {
    var version: Int
    /// "automatic" or "manual".
    var mode: String
    var percent: Double?
    var until: Date?
    /// `RevertReason` raw value of the last automatic return, if any.
    var lastRevert: String?
    /// "plain", "ftst", or nil before a self-test has passed.
    var writeMethod: String?

    /// The installed helper speaks a different protocol version than this app embeds.
    var needsUpdate: Bool { version != FanHelperProtocol.version }

    func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    static func decode(_ data: Data) throws -> FanHelperStatus {
        try JSONDecoder().decode(FanHelperStatus.self, from: data)
    }
}
