import Foundation
import Testing
@testable import PowerScope

struct SMCTests {
    @Test func keyCountIsBigEndian() {
        #expect(SMC.decodeKeyCount([0x00, 0x00, 0x08, 0xA0]) == 2208)
    }

    @Test func floatIsLittleEndian() throws {
        let bytes = withUnsafeBytes(of: Float(31.7).bitPattern.littleEndian) { Array($0) }
        let value = try #require(SMC.decode(bytes, type: "flt "))
        #expect(abs(value - 31.7) < 0.001)
    }

    @Test func ui8Decodes() {
        #expect(SMC.decode([5], type: "ui8 ") == 5)
    }

    /// Review M11: an SMC that could not be opened at launch is tried again on later reads,
    /// not given up for the life of the process; and not on every single key read.
    @Test func failedOpenIsRetriedOnLaterReads() {
        var opens = 0
        var now: TimeInterval = 100
        let smc = SMC(open: { opens += 1; return 0 }, uptime: { now })
        #expect(opens == 1)
        #expect(!smc.isAvailable)
        #expect(smc.value("B0AV") == nil)
        #expect(opens == 1)                  // same moment: no second attempt yet

        now += SMC.retryInterval
        #expect(smc.value("B0AV") == nil)
        #expect(opens == 2)
        #expect(smc.value("B0AC") == nil)
        #expect(smc.key(at: 0) == nil)
        #expect(opens == 2)

        now += 5
        #expect(smc.allKeys().isEmpty)
        #expect(opens == 3)
    }
}
