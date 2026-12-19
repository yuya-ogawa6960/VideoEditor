import XCTest
@testable import VideoEditor

final class FirstMovieCheckTests: XCTestCase {
    func testReductionNeverReportsExtraTime() {
        XCTAssertEqual(FirstMovieCheck.reduction(758,84),674)
        XCTAssertNil(FirstMovieCheck.reduction(5,8))
        XCTAssertNil(FirstMovieCheck.reduction(.nan,8))
    }
    func testNoCaptionNoMatch() {
        var s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        XCTAssertFalse(FirstMovieCheck.captionMatch(s, style: s.subtitleStyle))
        s.subtitles = [SubtitleCue(start: 0,end: 1,text: "test")]
        XCTAssertTrue(FirstMovieCheck.captionMatch(s, style: s.subtitleStyle))
    }
}
