import Foundation

/// The contents of `FanHelperProtocol.clientPathFile`: the PowerScope executable allowed to
/// talk to the helper, pinned by path AND by cdhash. With ad-hoc signing there is no team
/// identity, and the path alone is weak (an admin user can replace a bundle in /Applications
/// without a password), so the exact build installed is pinned too. A rebuilt or updated app
/// has a new cdhash and must reinstall ("Update fan control…").
///
/// Format: two lines, the absolute executable path, then the cdhash as 40 lowercase hex digits.
nonisolated struct FanClientRecord: Equatable, Sendable {
    var path: String
    var cdhash: String

    func encoded() -> String { path + "\n" + cdhash + "\n" }

    /// Nil for anything but exactly two lines in the format above (the old one-line,
    /// path-only format included).
    static func parse(_ text: String) -> FanClientRecord? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        guard lines.count == 2 else { return nil }
        let path = lines[0], hash = lines[1].lowercased()
        guard path.hasPrefix("/"), isCDHash(hash) else { return nil }
        return FanClientRecord(path: path, cdhash: hash)
    }

    static func isCDHash(_ text: String) -> Bool {
        text.count == 40 && text.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
    }

    /// The helper's whole trust decision: the peer's running executable must be at the
    /// recorded path and have the recorded cdhash. Missing information never passes.
    func allows(peerPath: String?, peerCDHash: String?) -> Bool {
        guard let peerPath, let peerCDHash else { return false }
        return peerPath == path && peerCDHash.lowercased() == cdhash
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
