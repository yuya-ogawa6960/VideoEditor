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
    func testProtectedBuildNeverOffersAI() {
        XCTAssertFalse(VM3Keep.allowsAI(protected: true, available: true))
        XCTAssertFalse(VM3Keep.allowsAI(protected: false, available: false))
        XCTAssertTrue(VM3Keep.allowsAI(protected: false, available: true))
    }
    func testOverrunBeyondFrameTolerance() {
        XCTAssertTrue(VM3Keep.missed(target: 60, actual: 61, automatic: false))
        XCTAssertFalse(VM3Keep.missed(target: 60, actual: 60.02, automatic: false))
        XCTAssertFalse(VM3Keep.missed(target: 0, actual: 89, automatic: false))
        XCTAssertFalse(VM3Keep.missed(target: 60, actual: 89, automatic: true))
    }
}
