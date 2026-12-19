import XCTest
@testable import VideoEditor

final class CoverAutoTests: XCTestCase {
    private func grid(_ value: (Int, Int) -> UInt8) -> [UInt8] {
        var out = [UInt8]()
        for y in 0..<32 { for x in 0..<32 { out.append(value(x, y)) } }
        return out
    }

    func testTimesSkipTheVeryStartAndEnd() {
        let times = CoverAuto.times(duration: 100, count: 4)
        XCTAssertEqual(times.count, 4)
        XCTAssertTrue(times.first! > 4 && times.last! < 96)
        XCTAssertEqual(times, times.sorted())
        XCTAssertTrue(CoverAuto.times(duration: 0).isEmpty)
        XCTAssertTrue(CoverAuto.times(duration: .nan).isEmpty)
    }

    func testBlackAndBlownOutFramesScoreLow() {
        let black = CoverAuto.score(luma: grid { _, _ in 4 }, width: 32, height: 32)
        let white = CoverAuto.score(luma: grid { _, _ in 252 }, width: 32, height: 32)
        let detailed = CoverAuto.score(luma: grid { x, y in (x / 4 + y / 4) % 2 == 0 ? 60 : 190 }, width: 32, height: 32)
        XCTAssertTrue(detailed > black * 5)
        XCTAssertTrue(detailed > white * 5)
    }

    func testFlatGreyScoresBelowADetailedFrame() {
        let flat = CoverAuto.score(luma: grid { _, _ in 128 }, width: 32, height: 32)
        let detailed = CoverAuto.score(luma: grid { x, _ in x % 2 == 0 ? 90 : 170 }, width: 32, height: 32)
        XCTAssertTrue(detailed > flat)
    }

    func testWrongSizedInputIsZero() {
        XCTAssertEqual(CoverAuto.score(luma: [1, 2, 3], width: 32, height: 32), 0)
    }

    func testBestPicksTheHighestAndIgnoresUnusableFrames() {
        XCTAssertEqual(CoverAuto.best([(1, 0.2), (5, 0.6), (9, 0.6)]), 5)
        XCTAssertNil(CoverAuto.best([(1, 0.01), (2, .nan)]))
        XCTAssertNil(CoverAuto.best([]))
    }

    func testTitleIsCutAtPunctuationOrTheLimit() {
        XCTAssertEqual(CoverAuto.shortened("\n  京都の朝ごはん。おいしかった"), "京都の朝ごはん")
        XCTAssertEqual(CoverAuto.shortened("今日は京都に来ました、朝ごはんを食べます"), "今日は京都に来ました")
        XCTAssertEqual(CoverAuto.shortened(String(repeating: "あ", count: 40)).count, CoverAuto.titleLimit)
        XCTAssertEqual(CoverAuto.shortened("   "), "")
    }

    func testTitlePrefersBigOnScreenTextOverCaptions() {
        var s = ProjectSnapshot(clips: [], subtitles: [SubtitleCue(start: 0, end: 2, text: "こんにちは")],
                                subtitleStyle: SubtitleStyle(), audio: AudioSettings(), canvas: CanvasSettings())
        XCTAssertEqual(CoverAuto.title(s), "こんにちは")
        var small = TextClip(text: "小さい注記", start: 1)
        small.style.sizeRatio = 0.03
        var big = TextClip(text: "京都ひとり旅", start: 2)
        big.style.sizeRatio = 0.12
        let late = TextClip(text: "あとの文字", start: 30)
        s.textClips = [small, big, late]
        XCTAssertEqual(CoverAuto.title(s), "京都ひとり旅")
    }
}
