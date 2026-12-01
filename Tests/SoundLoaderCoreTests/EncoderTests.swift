import XCTest
@testable import SoundLoaderCore

/// Compares the Swift encoder with reference outputs of the original Windows Sound Loader converter
/// for synthetic test signals (`cN.wav` -> `cN-ref-RATE.rbf`).
final class EncoderTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    func check(_ name: String, rate: UInt32, file: StaticString = #filePath, line: UInt = #line) throws {
        let pcm = try AudioDecoder.decode(url: Self.fixtures.appendingPathComponent("\(name).wav"))
        let expected = try Data(contentsOf: Self.fixtures.appendingPathComponent("\(name)-ref-\(rate).rbf"))
        let got = try MDPCMEncoder().encode(channels: pcm.channels, sourceRate: pcm.sampleRate, targetRate: rate)
        XCTAssertEqual(got.count, expected.count, "length", file: file, line: line)
        if let i = zip(got, expected).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
            XCTFail("\(name): first difference at byte \(i)", file: file, line: line)
        }
    }

    func testMono8kSameRate() throws { try check("c1", rate: 8000) }
    func testStereo22kTo6k() throws { try check("c2", rate: 6000) }
    func testMono44kTo12k() throws { try check("c3", rate: 12000) }
    func testUpsample8kTo11k() throws { try check("c4", rate: 11025) }
    func testSynthMusic48kStereoTo16k() throws { try check("c5", rate: 16000) }
    func testVeryShort() throws { try check("c6", rate: 8000) }

    func testFrameSplit() {
        XCTAssertEqual(MDPCMEncoder.splitFrames(17).short, 1)
        let s = MDPCMEncoder.splitFrames(644_493)
        XCTAssertEqual(s.long, 9909)
        XCTAssertEqual(s.short, 24)
    }
}
