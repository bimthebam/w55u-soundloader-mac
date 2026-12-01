import XCTest
@testable import SoundLoaderCore

final class FlashImageTests: XCTestCase {
    func testClockSource8k() {
        // 6.144 MHz is in the "< 7 MHz" branch: 8 kHz -> prescaler /4 (TMC 1), 6144000/32000 = 192 -> TMV 191
        let r = FlashImage.clockSource(sampleRate: 8000)
        XCTAssertEqual(r.tmc, 1)
        XCTAssertEqual(r.tmv, 191)
    }

    func testClockSource16k() {
        let r = FlashImage.clockSource(sampleRate: 16000)
        XCTAssertEqual(r.tmc, 0)
        XCTAssertEqual(r.tmv, 191)
    }

    func testLogicalAddress() {
        XCTAssertEqual(FlashImage.logicalAddress(physical: 0x10), 0x10)
        XCTAssertEqual(FlashImage.logicalAddress(physical: 0x8000), 0x18000)
        XCTAssertEqual(FlashImage.logicalAddress(physical: 0x40_0000 + 0x1A), 0x80_801A)
    }

    func testLayoutTwoSounds() {
        let a = Data([1, 2, 3]), b = Data([4, 5])
        let img = FlashImage.build(sounds: [a, b], sampleRate: 8000, led: .hz2)
        let tableEnd = 16 + 2 * 13
        XCTAssertEqual(img.count, tableEnd + 5)
        XCTAssertEqual(Array(img[0..<16]), [2, 0, 0xFF, 0xFF, 47, 0, 47, 0, 0xFF, 0xFF, 8, 0xFF, 8, 0xFF, 16, 0xFF])
        // entry 0
        let la0 = FlashImage.logicalAddress(physical: UInt32(tableEnd) + 4_194_304)
        XCTAssertEqual(Array(img[16..<25]), [(1 << 6) + 8, 191, UInt8(la0 & 0xFF), UInt8((la0 >> 8) & 0xFF), UInt8((la0 >> 16) & 0xFF), 136, 1, UInt8((la0 >> 24) & 3), 0xFF])
        // lengths
        XCTAssertEqual(Array(img[34..<38]), [3, 0, 0, 0])
        XCTAssertEqual(Array(img[38..<42]), [2, 0, 0, 0])
        XCTAssertEqual(Array(img[tableEnd...]), [1, 2, 3, 4, 5])
    }
}
