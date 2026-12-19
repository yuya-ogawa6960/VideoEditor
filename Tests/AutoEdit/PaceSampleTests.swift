import XCTest
@testable import VideoEditor

final class PaceSampleTests: XCTestCase {
    func testOffsetAndLimit() {
        XCTAssertEqual(PaceSample.ranges([(0,12),(15,50),(55,60)], start: 10, end: 65), [10.0..<12.0,15.0..<40.0])
    }
    func testEmptyAndTrim() {
        XCTAssertTrue(PaceSample.ranges([], start: 2, end: 5).isEmpty)
        XCTAssertEqual(PaceSample.ranges([(1,9)], start: 2, end: 5), [2.0..<5.0])
    }
}
