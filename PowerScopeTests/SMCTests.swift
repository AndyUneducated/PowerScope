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
}
