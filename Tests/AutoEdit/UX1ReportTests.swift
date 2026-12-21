import XCTest
@testable import VideoEditor

final class UX1ReportTests: XCTestCase {
    private typealias Source = AutoEditReportView.QuickSource

    func testOriginalLoadingResolvesWithoutStaleMessage() {
        XCTAssertEqual(Source.status(pending: true, finished: false, missing: true), .loading)
        XCTAssertEqual(Source.status(pending: true, finished: true, missing: false), .missing)
        XCTAssertEqual(Source.status(pending: false, finished: true, missing: true), .missing)
        XCTAssertEqual(Source.status(pending: false, finished: true, missing: false), .ready)
    }

    func testOnlyRequestsForExtraFootageNeedTheOriginal() {
        for source in [Source.loading, Source.missing] {
            XCTAssertTrue(source.blocks(.slower))
            XCTAssertTrue(source.blocks(.longer))
            XCTAssertFalse(source.blocks(.shorter))
            XCTAssertFalse(source.blocks(.faster))
        }
        XCTAssertFalse(Source.ready.blocks(.longer))
        XCTAssertFalse(Source.ready.blocks(.slower))
    }

    func testReopenAfterSubtitleChangeTakesOneTap() {
        XCTAssertTrue(VM3Hook.shouldOpen(opened: true, sameSubtitles: false))
        XCTAssertTrue(VM3Hook.shouldOpen(opened: false, sameSubtitles: true))
        XCTAssertFalse(VM3Hook.shouldOpen(opened: true, sameSubtitles: true))
    }

    private func title(_ line: String) -> TextClip {
        var clip = TextClip(text: line, start: 0)
        clip.duration = 3
        clip.center = NormalizedPoint(x: 0.5, y: 0.28)
        return clip
    }

    func testOpeningTextRequiresConfirmationAfterReopening() {
        let line = "今日の話題"
        let a = title(line)
        let other = title(line)
        XCTAssertEqual(VM3Hook.slot(in: [a], choices: [line], selected: a), .current(0))
        XCTAssertEqual(VM3Hook.slot(in: [a], choices: [line], selected: nil), .confirm(0))
        XCTAssertEqual(VM3Hook.slot(in: [a], choices: [line], selected: other), .confirm(0))
        XCTAssertEqual(VM3Hook.slot(in: [], choices: [line], selected: a), .empty)
    }

    func testUnrelatedOrAmbiguousOpeningTextIsProtected() {
        let manual = title("手書きの見出し")
        let hook = title("今回の話題")
        let choices = [hook.text]
        XCTAssertEqual(VM3Hook.slot(in: [manual], choices: choices, selected: nil), .occupied)
        XCTAssertEqual(VM3Hook.slot(in: [manual, hook], choices: choices, selected: hook), .occupied)
        var sticker = manual
        sticker.isSticker = true
        var later = hook
        later.start = 4
        XCTAssertEqual(VM3Hook.slot(in: [sticker, later], choices: choices, selected: nil), .empty)
    }

    func testOnlyCurrentPositiveVoteShowsAcknowledgement() {
        let id = UUID()
        let vote = VM3Retake.Vote(id: id, restored: false)
        XCTAssertTrue(VM3Retake.showsAcknowledgement(reportID: id, votedID: id, vote: vote))
        XCTAssertFalse(VM3Retake.showsAcknowledgement(reportID: id, votedID: nil, vote: vote))
        XCTAssertFalse(VM3Retake.showsAcknowledgement(reportID: id, votedID: UUID(), vote: vote))
        XCTAssertFalse(VM3Retake.showsAcknowledgement(reportID: id, votedID: id,
            vote: .init(id: id, restored: true)))
    }
}
