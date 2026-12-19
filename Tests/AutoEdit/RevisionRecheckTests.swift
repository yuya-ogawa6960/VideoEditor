import XCTest
@testable import VideoEditor

final class RevisionRecheckTests: XCTestCase {
    private func project(_ changes: [String], pending: [String]? = nil) -> ProjectSnapshot {
        var s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        var brief = SponsorBrief()
        brief.changesMade = changes
        brief.pendingRevisions = pending
        s.sponsorBrief = brief
        return s
    }

    func testReplacementThatStayedIsConfirmed() {
        var s = project(["「安い」を「お手頃」に統一"])
        s.subtitles = [SubtitleCue(start: 3, end: 5, text: "とてもお手頃です")]
        let rows = RevisionRecheck.rows(s)
        XCTAssertEqual(rows.map(\.status), [.confirmed])
        XCTAssertEqual(rows.first?.line, "「安い」を「お手頃」に統一")
    }

    func testReplacementThatCameBackDiffersAndPointsAtTheTime() {
        var s = project(["「安い」を「お手頃」に統一"])
        s.subtitles = [SubtitleCue(start: 3, end: 5, text: "とてもお手頃です"),
                       SubtitleCue(start: 12, end: 14, text: "本当に安いです")]
        let row = RevisionRecheck.rows(s)[0]
        XCTAssertEqual(row.status, .differs)
        XCTAssertEqual(row.time ?? -1, 12, accuracy: 0.001)
    }

    func testReplacementWithNothingToSeeIsNeverConfirmed() {
        // 字幕を消してしまったなど、どちらの言葉も無いときは「確認済み」にしない
        let s = project(["「安い」を「お手頃」に統一"])
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.needsEye])
    }

    func testTimedReplacementWithOldWordElsewhereNeedsAnEyeCheck() {
        var s = project(["12秒の「安い」を「お手頃」に変更"])
        s.textClips = [TextClip(text: "お手頃", start: 12), TextClip(text: "安い", start: 30)]
        let row = RevisionRecheck.rows(s)[0]
        XCTAssertEqual(row.status, .needsEye)
        XCTAssertEqual(row.time ?? -1, 30, accuracy: 0.001)
    }

    func testTimedReplacementIsConfirmedOnlyNearTheRequestedTime() {
        // 12 秒の字幕を直した
        var fixed = project(["12秒の「安い」を「お手頃」に変更"])
        fixed.subtitles = [SubtitleCue(start: 11, end: 14, text: "とてもお手頃です")]
        let ok = RevisionRecheck.rows(fixed)[0]
        XCTAssertEqual(ok.status, .confirmed)
        XCTAssertEqual(ok.time ?? -1, 11, accuracy: 0.001)

        // 12 秒の字幕ごと消して、40 秒に元から「お手頃」があるだけ
        var removed = project(["12秒の「安い」を「お手頃」に変更"])
        removed.subtitles = [SubtitleCue(start: 40, end: 42, text: "お手頃な別の話")]
        XCTAssertEqual(RevisionRecheck.rows(removed).map(\.status), [.needsEye])

        // 何も残っていない
        XCTAssertEqual(RevisionRecheck.rows(project(["12秒の「安い」を「お手頃」に変更"])).map(\.status), [.needsEye])

        // 12 秒の近くに古い書き方が戻っている
        var back = project(["12秒の「安い」を「お手頃」に変更"])
        back.subtitles = [SubtitleCue(start: 11, end: 14, text: "とても安いです")]
        let row = RevisionRecheck.rows(back)[0]
        XCTAssertEqual(row.status, .differs)
        XCTAssertEqual(row.time ?? -1, 11, accuracy: 0.001)
    }

    func testMusicRequests() {
        var s = project(["BGMを20%に変更"])
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.needsEye])

        s.audio.bgmURL = URL(fileURLWithPath: "/tmp/recheck-song.mp3")
        s.audio.bgmVolume = 0.2
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.confirmed])

        s.audio.bgmVolume = 0.6
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.differs])

        var quiet = project(["BGMなし"])
        XCTAssertEqual(RevisionRecheck.rows(quiet).map(\.status), [.confirmed])
        quiet.audio.bgmURL = URL(fileURLWithPath: "/tmp/recheck-song.mp3")
        XCTAssertEqual(RevisionRecheck.rows(quiet).map(\.status), [.differs])
    }

    func testOpeningLabel() {
        var s = project(["冒頭にPRを5秒"])
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.differs])

        var label = TextClip(text: "PR", start: 0)
        label.duration = 5
        s.textClips = [label]
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.confirmed])

        s.textClips[0].duration = 2
        XCTAssertEqual(RevisionRecheck.rows(s).map(\.status), [.differs])
    }

    func testPendingAndFreeTextAlwaysNeedAnEyeCheck() {
        let s = project(["もっと明るい雰囲気に"], pending: ["ロゴを大きく", "20秒を確認"])
        let rows = RevisionRecheck.rows(s)
        XCTAssertEqual(rows.map(\.status), [.needsEye, .needsEye, .needsEye])
        XCTAssertEqual(rows.map(\.pending), [false, true, true])
        XCTAssertEqual(rows.map(\.id), [0, 1, 2])

        let count = RevisionRecheck.counts(rows)
        XCTAssertEqual(count.confirmed, 0)
        XCTAssertEqual(count.differs, 0)
        XCTAssertEqual(count.needsEye, 3)
    }

    func testNoJobMeansNoRows() {
        let s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        XCTAssertTrue(RevisionRecheck.rows(s).isEmpty)
        XCTAssertTrue(RevisionRecheck.rows(project([])).isEmpty)
    }

    func testPendingListStaysUniqueAndBounded() {
        XCTAssertNil(RevisionRecheck.pending(nil, adding: []))
        XCTAssertEqual(RevisionRecheck.pending(["a"], adding: ["a", "b", ""]) ?? [], ["a", "b"])
        let many = (0..<60).map { "line \($0)" }
        let kept = RevisionRecheck.pending(nil, adding: many) ?? []
        XCTAssertEqual(kept.count, 40)
        XCTAssertEqual(kept.last, "line 59")
    }

    func testOlderProjectsWithoutThePendingFieldStillDecode() throws {
        let old = try JSONEncoder().encode(SponsorBrief())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        object.removeValue(forKey: "pendingRevisions")
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(SponsorBrief.self, from: data).pendingRevisions)
    }
}
