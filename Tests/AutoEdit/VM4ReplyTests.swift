import XCTest
@testable import VideoEditor

final class VM4ReplyTests: XCTestCase {
    func testConflictsAreNeverReportedAsConfirmed() {
        let yes = RevisionRecheck.Row(id: 0, line: "item", status: .confirmed, detail: "private")
        let no = RevisionRecheck.Row(id: 1, line: "item", status: .differs, detail: "private")
        XCTAssertEqual(VM4Reply.draft([yes,no]), VM4Reply.draft([no]))
        XCTAssertEqual(VM4Reply.draft([no,yes]), VM4Reply.draft([no]))
        XCTAssertFalse(VM4Reply.draft([yes]).contains("private"))
    }
    func testPendingAndEmpty() {
        XCTAssertEqual(VM4Reply.draft([]), "")
        var row = RevisionRecheck.Row(id: 0, line: "item", status: .confirmed, detail: "", pending: true)
        let pending = VM4Reply.draft([row])
        row.pending = false
        row.status = .needsEye
        XCTAssertEqual(pending, VM4Reply.draft([row]))
        XCTAssertNotEqual(pending, "")
    }
}
