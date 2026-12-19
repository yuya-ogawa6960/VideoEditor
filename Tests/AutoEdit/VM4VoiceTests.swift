import XCTest
@testable import VideoEditor
final class VM4VoiceTests: XCTestCase {
    func testSourceTimeAndOverlap() {
        XCTAssertEqual(VM4VoiceMeasure.selected([1,2,3,4], start: 10, runs: [10.1...10.25,10.2...10.3]), [2,3])
        XCTAssertTrue(VM4VoiceMeasure.selected([3], start: 0, runs: []).isEmpty)
    }
    func testPeakAndGain() {
        let m = LoudnessMeasurement(integratedLUFS: -30, peakDBFS: -1)
        XCTAssertEqual(VM4VoiceMeasure.volume(m, gain: 2), 0.5)
        XCTAssertNil(VM4VoiceMeasure.volume(m, gain: 0))
        XCTAssertEqual(VM4VoiceMeasure.volume(m, gain: 0.2), 2)
    }
}
