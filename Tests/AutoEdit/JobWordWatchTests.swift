import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class JobWordWatchTests: XCTestCase {

    private func clip() -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/job-words.mov"),
            duration: 30,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: "source"
        )
    }

    private func project(avoid: [String], captions: [(Double, String)] = []) -> ProjectSnapshot {
        var s = ProjectSnapshot(
            clips: [clip()],
            subtitles: captions.map { SubtitleCue(start: $0.0, end: $0.0 + 2, text: $0.1) },
            subtitleStyle: SubtitleStyle(),
            audio: AudioSettings(),
            canvas: CanvasSettings()
        )
        var brief = SponsorBrief()
        brief.avoid = avoid
        s.sponsorBrief = brief
        return s
    }

    func testNewCaptionsWithAForbiddenWordWarnOnce() {
        let before = project(avoid: ["最安値", "絶対"])
        let after = project(avoid: ["最安値", "絶対"],
                            captions: [(1, "今日は新しい美容液です"), (5, "どこよりも最安値でした")])

        let shown = JobWordWatch.next([], previous: before, current: after)
        XCTAssertEqual(shown.map(\.word), ["最安値"])
        XCTAssertEqual(shown.first?.time ?? -1, 5, accuracy: 0.001)

        // 同じ状態でもう一度呼んでも増えない
        XCTAssertEqual(JobWordWatch.next(shown, previous: after, current: after), shown)
    }

    func testFixingTheCaptionClearsTheWarning() {
        let bad = project(avoid: ["最安値"], captions: [(5, "どこよりも最安値でした")])
        let shown = JobWordWatch.next([], previous: project(avoid: ["最安値"]), current: bad)
        XCTAssertEqual(shown.count, 1)

        let fixed = project(avoid: ["最安値"], captions: [(5, "どこよりもお得でした")])
        XCTAssertTrue(JobWordWatch.next(shown, previous: bad, current: fixed).isEmpty)
    }

    func testOpeningAProjectDoesNotWarn() {
        let empty = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                    audio: AudioSettings(), canvas: CanvasSettings())
        let opened = project(avoid: ["最安値"], captions: [(5, "どこよりも最安値でした")])
        XCTAssertTrue(JobWordWatch.next([], previous: empty, current: opened).isEmpty)
    }

    func testAWordThatWasAlreadyThereDoesNotWarnAgainAfterDismissal() {
        let bad = project(avoid: ["最安値"], captions: [(5, "どこよりも最安値でした")])
        // 閉じたあと(一覧は空)、別の字幕を足しても同じ言葉では出し直さない
        let more = project(avoid: ["最安値"],
                           captions: [(5, "どこよりも最安値でした"), (9, "ぜひ使ってみてください")])
        XCTAssertTrue(JobWordWatch.next([], previous: bad, current: more).isEmpty)
    }

    func testAddingAPromiseWarnsAboutWordsAlreadyUsed() {
        let before = project(avoid: ["絶対"], captions: [(5, "どこよりも最安値でした")])
        let after = project(avoid: ["絶対", "最安値"], captions: [(5, "どこよりも最安値でした")])
        // 約束を足したら、もう入っていた言葉をすぐ知らせる
        XCTAssertEqual(JobWordWatch.next([], previous: before, current: after).map(\.word), ["最安値"])
    }

    func testNoJobOrNoWordsMeansNoWarning() {
        var plain = project(avoid: [], captions: [(5, "最安値")])
        XCTAssertTrue(JobWordWatch.next([], previous: project(avoid: []), current: plain).isEmpty)
        plain.sponsorBrief = nil
        let stale = [JobWordWatch.Hit(word: "最安値", time: 5)]
        XCTAssertTrue(JobWordWatch.next(stale, previous: plain, current: plain).isEmpty)
    }

    func testUnrelatedEditsKeepTheListAsIs() {
        let bad = project(avoid: ["最安値"], captions: [(5, "どこよりも最安値でした")])
        let shown = [JobWordWatch.Hit(word: "最安値", time: 5)]
        var louder = bad
        louder.audio.originalVolume = 0.5
        XCTAssertFalse(JobWordWatch.textChanged(bad, louder))
        XCTAssertEqual(JobWordWatch.next(shown, previous: bad, current: louder), shown)
    }
}
