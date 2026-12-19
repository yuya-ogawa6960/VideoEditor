import XCTest
@testable import VideoEditor

final class VideoPatternBookendsTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "bookends-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testChoiceIsRememberedPerStyle() {
        let d = defaults()
        let a = UUID(), b = UUID(), open = UUID(), close = UUID()
        VideoPatternBookends(opening: open, closing: close).save(a, defaults: d)
        XCTAssertEqual(VideoPatternBookends.read(a, defaults: d), VideoPatternBookends(opening: open, closing: close))
        XCTAssertTrue(VideoPatternBookends.read(b, defaults: d).isEmpty)
    }

    func testChoosingNothingForgetsTheStyle() {
        let d = defaults()
        let a = UUID()
        VideoPatternBookends(opening: UUID()).save(a, defaults: d)
        VideoPatternBookends().save(a, defaults: d)
        XCTAssertTrue(VideoPatternBookends.read(a, defaults: d).isEmpty)
    }

    func testDeletedPartsAreDropped() {
        let open = UUID(), close = UUID()
        let cleaned = VideoPatternBookends(opening: open, closing: close).cleaned(existing: [close])
        XCTAssertEqual(cleaned, VideoPatternBookends(opening: nil, closing: close))
    }

    func testNothingIsAddedTwice() {
        typealias B = VideoPatternBookends
        XCTAssertEqual(B.need(clipNames: ["本編"], openingName: "OP", closingName: "ED"), B.Need(opening: true, closing: true))
        XCTAssertEqual(B.need(clipNames: ["OP", "本編"], openingName: "OP", closingName: "ED"), B.Need(opening: false, closing: true))
        XCTAssertEqual(B.need(clipNames: ["OP", "本編", "ED"], openingName: "OP", closingName: "ED"), B.Need(opening: false, closing: false))
        XCTAssertFalse(B.need(clipNames: ["本編"], openingName: nil, closingName: nil).any)
    }

    func testEmptyProjectGetsNothing() {
        XCTAssertFalse(VideoPatternBookends.need(clipNames: [], openingName: "OP", closingName: "ED").any)
    }
}
