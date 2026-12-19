import XCTest
@testable import VideoEditor
final class VM4SeriesTests: XCTestCase {
    func testReportOnlyEnabledMissingOrPartial() {
        XCTAssertTrue(VM4SeriesSettings.warn(enabled: true, count: 0, partial: false))
        XCTAssertTrue(VM4SeriesSettings.warn(enabled: true, count: 3, partial: true))
        XCTAssertFalse(VM4SeriesSettings.warn(enabled: true, count: 3, partial: false))
        XCTAssertFalse(VM4SeriesSettings.warn(enabled: false, count: 0, partial: true))
    }
}
