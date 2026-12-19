import XCTest
@testable import VideoEditor

final class VM3KeepTests: XCTestCase {
    @MainActor func testDeletedCaptionFailsValidation() {
        var s = EditorProject().snapshot()
        s.subtitles = [SubtitleCue(start: 0, end: 1, text: "修正")]
        XCTAssertTrue(VM3Keep.valid(s,s))
        var copy = s
        copy.subtitles.removeAll()
        XCTAssertFalse(VM3Keep.valid(s,copy))
    }
}
