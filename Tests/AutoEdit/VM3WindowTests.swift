import XCTest
@testable import VideoEditor
final class VM3WindowTests: XCTestCase {
    func testWindow() {
        XCTAssertEqual(VM3Window().offsets(20), 0...20)
        XCTAssertEqual(VM3Window(active: true, lower: 0.25, upper: 0.75).offsets(20), 5...15)
        let cue = SubtitleCue(start: 3, end: 7, text: "字幕")
        XCTAssertNil(VM3Window.shift(cue, from: 7, to: 9))
        XCTAssertEqual(VM3Window.shift(cue, from: 5, to: 6)?.duration, 1)
    }
}
