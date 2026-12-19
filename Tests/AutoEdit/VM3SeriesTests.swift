import XCTest
@testable import VideoEditor
final class VM3SeriesTests: XCTestCase {
    @MainActor func testPreservesOriginalSequenceNumbers() {
        XCTAssertEqual(VM3Series.name("型", index: 0), "型 01")
        XCTAssertEqual(VM3Series.name("型", index: 11), "型 12")
    }
}
