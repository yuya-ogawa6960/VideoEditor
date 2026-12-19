import XCTest
@testable import VideoEditor

final class JobSummaryTests:XCTestCase {
    func testNeverAutomaticallyIncludesPrivateNotes() {
        var s = ProjectSnapshot(clips:[],subtitles:[],subtitleStyle:SubtitleStyle(),audio:AudioSettings(),canvas:CanvasSettings())
        var b = SponsorBrief()
        b.needsPRLabel = false
        b.name = "INTERNALNAME"
        b.workNotes = ["CONFIDENTIAL"]
        b.changesMade = ["PRIVATETEXT"]
        s.sponsorBrief = b
        let value = JobSummary.text(s,number:1)
        XCTAssertFalse(value.isEmpty)
        for token in ["INTERNALNAME","CONFIDENTIAL","PRIVATETEXT"] {
            XCTAssertFalse(value.contains(token))
        }
    }
    func testPastChangesNotAddedTwice() {
        XCTAssertEqual(JobSummary.newChanges(["a"],["a","b"]),["b"])
        XCTAssertEqual(JobSummary.newChanges(["a"],["b"]),[])
        XCTAssertEqual(JobSummary.next([]),1)
    }
}
