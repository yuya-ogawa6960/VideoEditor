import XCTest
@testable import VideoEditor

/// 話し声が入っているのに字幕が無い所の見つけ方(字幕の抜けを探す)
final class MissedSpeechTests: XCTestCase {
    private func spots(_ voices: [MissedSpeech.Span], _ captions: [MissedSpeech.Span]) -> [MissedSpeech.Spot] {
        MissedSpeech.spots(voices: voices, captions: captions)
    }

    func testAPlaceWithAVoiceAndNoCaptionIsFound() {
        // 0〜4 秒と 10〜12 秒に話し声。字幕は最初の話だけ
        XCTAssertEqual(spots([(0, 4), (10, 12)], [(0, 3.8)]), [MissedSpeech.Spot(start: 10, end: 12)])
    }

    func testTheEdgesOfACaptionAreNotReported() {
        // 音の分類は 1 秒ごとなので、声の端は字幕より少しはみ出す
        XCTAssertEqual(spots([(0, 5)], [(0.6, 3.8)]), [])
        // 1 秒以上続くなら、同じ声の続きでも出す
        XCTAssertEqual(spots([(0, 8)], [(0, 4)]), [MissedSpeech.Spot(start: 4.5, end: 8)])
    }

    func testAHoleBetweenTwoCaptionsIsFound() {
        XCTAssertEqual(spots([(0, 12)], [(8, 12), (0, 4)]), [MissedSpeech.Spot(start: 4.5, end: 7.5)])
    }

    func testShortSoundsAreLeftOut() {
        XCTAssertEqual(spots([(3, 3.9), (7, 7.4)], []), [])
        // 近い声は 1 つの話としてまとめる
        XCTAssertEqual(spots([(3, 3.6), (4.1, 4.7)], []), [MissedSpeech.Spot(start: 3, end: 4.7)])
    }

    func testOverlappingCaptionsAndEmptyLists() {
        XCTAssertEqual(spots([(0, 6)], [(0, 3), (1, 6), (2, 4)]), [])
        XCTAssertEqual(spots([], [(0, 3)]), [])
        XCTAssertEqual(spots([(0, 2)], []), [MissedSpeech.Spot(start: 0, end: 2)])
    }

    func testOnlyTheLoudPartOfTheClassifiedWindowsIsKept() {
        // 分類の窓 2〜5 秒のうち、音が鳴っているのは 2.4〜3.1 秒と 3.5〜4.2 秒
        XCTAssertEqual(MissedSpeech.overlap([2...5], [0...1, 2.4...3.1, 3.5...4.2, 6...7]), [2.4...3.1, 3.5...4.2])
        XCTAssertEqual(MissedSpeech.overlap([], [0...1]), [])
    }
}
