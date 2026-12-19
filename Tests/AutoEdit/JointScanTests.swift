import XCTest
@testable import VideoEditor

final class JointScanTests: XCTestCase {
    func testWordMargins() {
        let w = [SubtitleWord(text: "one", start: 1, end: 2)]
        XCTAssertTrue(JointScan.crosses(1.5, words: w))
        XCTAssertFalse(JointScan.crosses(1.99, words: w))
        XCTAssertFalse(JointScan.crosses(1, words: w))
    }
    func testSuddenOnset() {
        let quiet = [Float](repeating: 0.001, count: 320)
        let loud = [Float](repeating: 0.2, count: 320)
        XCTAssertTrue(JointScan.abrupt(quiet,loud))
        XCTAssertFalse(JointScan.abrupt(loud,loud))
        XCTAssertFalse(JointScan.abrupt([],loud))
        XCTAssertFalse(JointScan.abrupt(loud,quiet))
    }
}
