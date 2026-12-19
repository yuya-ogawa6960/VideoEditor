import XCTest
@testable import VideoEditor

final class JobDiffTests: XCTestCase {
    private func empty() -> ProjectSnapshot {
        ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    func testSameProjectHasNoDifferences() {
        var s = empty()
        s.subtitles = [SubtitleCue(start: 1, end: 3, text: "こんにちは")]
        s.textClips = [TextClip(text: "見出し", start: 0)]
        XCTAssertTrue(JobDiff.rows(old: s, new: s).isEmpty)
    }

    func testCaptionsThatOnlyMovedAreNotCounted() {
        // カットで時刻がずれただけの字幕は「変えた」に数えない
        var old = empty()
        old.subtitles = [SubtitleCue(start: 10, end: 12, text: "同じ文")]
        var new = empty()
        new.subtitles = [SubtitleCue(start: 4, end: 6, text: "同じ文")]
        XCTAssertTrue(JobDiff.rows(old: old, new: new).isEmpty)
    }

    func testRewrittenCaptionIsPairedWithTheOldOne() {
        var old = empty()
        old.subtitles = [SubtitleCue(start: 5, end: 7, text: "とても安いです"),
                         SubtitleCue(start: 20, end: 22, text: "そのまま")]
        var new = empty()
        new.subtitles = [SubtitleCue(start: 6, end: 8, text: "とてもお手頃です"),
                         SubtitleCue(start: 20, end: 22, text: "そのまま")]

        let rows = JobDiff.rows(old: old, new: new)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .caption)
        XCTAssertEqual(rows.first?.time ?? -1, 6, accuracy: 0.001)
        XCTAssertTrue(rows.first?.title.contains("とても安いです") == true)
        XCTAssertTrue(rows.first?.title.contains("とてもお手頃です") == true)
    }

    func testAddedAndRemovedText() {
        let changes = JobDiff.textChanges(
            old: [(time: 2, text: "消える文"), (time: 30, text: "残る文")],
            new: [(time: 30, text: "残る文"), (time: 50, text: "新しい文")]
        )
        XCTAssertEqual(changes, [
            JobDiff.TextChange(old: nil, new: "新しい文", time: 50),
            JobDiff.TextChange(old: "消える文", new: nil, time: nil)
        ])
    }

    func testRepeatedCaptionsAreMatchedOneByOne() {
        let changes = JobDiff.textChanges(
            old: [(time: 1, text: "はい"), (time: 5, text: "はい")],
            new: [(time: 1, text: "はい")]
        )
        XCTAssertEqual(changes, [JobDiff.TextChange(old: "はい", new: nil, time: nil)])
    }

    func testTextMovedToAnotherTimeIsReported() {
        // 商品名のテロップを 10 秒から 40 秒へ動かしただけ
        var old = empty()
        old.textClips = [TextClip(text: "商品名", start: 10), TextClip(text: "そのまま", start: 20)]
        var new = old
        new.textClips[0].start = 40

        let rows = JobDiff.rows(old: old, new: new)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .text)
        XCTAssertEqual(rows.first?.time ?? -1, 40, accuracy: 0.001)
        XCTAssertTrue(rows.first?.title.contains("0:10") == true)
        XCTAssertTrue(rows.first?.title.contains("0:40") == true)
    }

    func testMovesPairRepeatedTextInOrderAndIgnoreSmallShifts() {
        XCTAssertEqual(
            JobDiff.moves(
                old: [(time: 5, text: "PR"), (time: 30, text: "PR"), (time: 50, text: "A")],
                new: [(time: 5.4, text: "PR"), (time: 42, text: "PR"), (time: 50, text: "A")]
            ),
            [JobDiff.Move(text: "PR", from: 30, to: 42)]
        )
        // 数が違うときは、どれが動いたか決めない
        XCTAssertTrue(JobDiff.moves(
            old: [(time: 5, text: "PR")],
            new: [(time: 5, text: "PR"), (time: 60, text: "PR")]
        ).isEmpty)
    }

    func testStickersAreIgnored() {
        var old = empty()
        var sticker = TextClip(text: "⭐️", start: 3)
        sticker.isSticker = true
        old.textClips = [sticker]
        XCTAssertTrue(JobDiff.rows(old: old, new: empty()).isEmpty)
    }

    func testMusicChanges() {
        var old = empty()
        var new = empty()
        new.audio.bgmURL = URL(fileURLWithPath: "/tmp/diff-a.mp3")
        new.audio.bgmVolume = 0.5
        XCTAssertEqual(JobDiff.rows(old: old, new: new).map(\.kind), [.music])

        old.audio.bgmURL = URL(fileURLWithPath: "/tmp/diff-a.mp3")
        old.audio.bgmVolume = 0.5
        XCTAssertTrue(JobDiff.rows(old: old, new: new).isEmpty)

        new.audio.bgmVolume = 0.2
        XCTAssertEqual(JobDiff.rows(old: old, new: new).map(\.kind), [.music])

        new.audio.bgmURL = URL(fileURLWithPath: "/tmp/diff-b.mp3")
        XCTAssertEqual(JobDiff.rows(old: old, new: new).map(\.kind), [.music, .music])

        XCTAssertEqual(JobDiff.rows(old: old, new: empty()).map(\.kind), [.music])
    }

    func testOpeningLabelChanges() {
        var label = TextClip(text: "PR", start: 0)
        label.duration = 3

        var with = empty()
        with.textClips = [label]

        // 追加した PR は、文字の追加としても、冒頭の PR としても出る
        let added = JobDiff.rows(old: empty(), new: with)
        XCTAssertEqual(added.map(\.kind), [.text, .label])

        var longer = with
        longer.textClips[0].duration = 5
        XCTAssertEqual(JobDiff.rows(old: with, new: longer).map(\.kind), [.label])

        XCTAssertEqual(JobDiff.rows(old: with, new: empty()).map(\.kind), [.text, .label])
    }

    func testRowsAreNumberedAndCapped() {
        var new = empty()
        new.subtitles = (0..<40).map { SubtitleCue(start: Double($0) * 10, end: Double($0) * 10 + 2, text: "追加 \($0)") }
        let rows = JobDiff.rows(old: empty(), new: new)
        XCTAssertEqual(rows.count, 40)
        XCTAssertEqual(rows.map(\.id), Array(0..<40))

        let shown = JobDiff.shown(rows)
        XCTAssertEqual(shown.rows.count, JobDiff.limit)
        XCTAssertEqual(shown.hidden, 40 - JobDiff.limit)
    }
}
