import XCTest
@testable import VideoEditor
final class VM3HookTests: XCTestCase {
    func testQuestionsNumbersAndConclusion() {
        XCTAssertEqual(VM3Hook.ideas(["冒頭です","なぜ？","3つあります","結論です"]), ["なぜ？","3つあります","結論です"])
    }
    func testShortAndDuplicateSource() {
        XCTAssertTrue(VM3Hook.ideas(["","あ"]).isEmpty)
        XCTAssertEqual(Set(VM3Hook.ideas(["話題です","話題です"])).count,3)
    }
}
