import XCTest
@testable import VideoEditor
final class VM4BaselineTests: XCTestCase {
    @MainActor func testOnlyChangedItems() throws {
        var s = EditorProject().snapshot()
        s.subtitles = [SubtitleCue(start: 1,end: 2,text: "自動")]
        s.textClips = [TextClip(text: "元",start: 0)]
        let base = try XCTUnwrap(VM4Baseline.capture(s))
        XCTAssertTrue(VM4Baseline.compare(s,data: base).cues.isEmpty)
        s.subtitles[0].start += 2
        s.subtitles[0].end += 2
        XCTAssertTrue(VM4Baseline.compare(s,data: base).cues.isEmpty)
        s.subtitles[0].text = "手直し"
        s.textClips[0].text = "修正"
        XCTAssertEqual(VM4Baseline.compare(s,data: base).cues.count,1)
        XCTAssertEqual(VM4Baseline.compare(s,data: base).text.count,1)
        XCTAssertEqual(VM4Baseline.compare(s,data: nil).cues.count,1)
    }
    @MainActor func testTrim() {
        var s = EditorProject().snapshot()
        s.clips = [Clip(url: URL(fileURLWithPath: "/test.mov"), duration: 10, naturalSize: .zero, preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: "a")]
        let data = VM4Baseline.capture(s)
        s.clips[0].startTime = 1
        let changes = VM4Baseline.compare(s,data: data)
        XCTAssertEqual(changes.starts.count,1)
        XCTAssertTrue(changes.ends.isEmpty)
    }
}
