import XCTest
@testable import VideoEditor
final class VM3RetakeTests: XCTestCase {
    func testExplicitFeedbackOnly() {
        func level(_ items: [Bool]) -> Int {
            VM3Retake.level(items.map { .init(id: UUID(), restored: $0) })
        }
        XCTAssertEqual(level([]),0)
        XCTAssertEqual(level([true]),0)
        XCTAssertEqual(level([true,false,true]),-1)
        XCTAssertEqual(level([false,false,false]),1)
        XCTAssertEqual(level([true,true,false,false,false,false,false]),1)
    }
}
