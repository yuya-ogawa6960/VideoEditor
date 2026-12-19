import XCTest
@testable import VideoEditor
final class VM2WordingTests: XCTestCase {
    func testCaseAndWidth() {
        let cues = [SubtitleCue(start:0,end:1,text:"AppleとＡＰＰＬＥ、カメラとｶﾒﾗ")]
        XCTAssertEqual(VM2Wording.groups(cues).count,2)
        let next = VM2Wording.unify(cues,into:"Apple")
        XCTAssertEqual(next.first?.text,"AppleとApple、カメラとｶﾒﾗ")
        XCTAssertEqual(VM2Wording.groups(next).count,1)
    }
    func testNoSubstringChangesOrTimeShift() {
        var cue = SubtitleCue(start:1,end:3,text:"🎥 ABC abc ABCD abc-1 abc\nabc")
        cue.translatedText = "abc"
        let out = VM2Wording.unify([cue],into:"ABC")[0]
        XCTAssertEqual(out.text,"🎥 ABC ABC ABCD abc-1 ABC\nABC")
        XCTAssertEqual(out.translatedText,"abc")
        XCTAssertEqual(out.id,cue.id)
        XCTAssertEqual(out.start,1)
        XCTAssertEqual(out.end,3)
        XCTAssertEqual(VM2Wording.unify([out],into:"ABC"),[out])
    }
    func testIgnoreNumbersAndSingleLetters() {
        XCTAssertTrue(VM2Wording.groups([SubtitleCue(start:0,end:1,text:"123 １２３ A a")]).isEmpty)
    }
}