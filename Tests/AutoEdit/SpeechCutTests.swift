import XCTest
@testable import VideoEditor

// =====================================================================
// 「話の途中で切らない」の検査(1.12.138)。
// 1.12.137 までは、続いている話の中に 2 秒の穴があいていた(「今、室蘭にいます」の「室蘭」が消える)。
// 原因だった 2 か所(切れ端をつなぐ処理・1 カットの上限で切る処理)を、数字だけで確かめる。動画は使わない。
// 守り方は 2 段: 声と確かめられた音・0.6 秒以上続く音は「ひと続きの話」として、短くて声と決めきれなかった音は
// 1 つずつ(test07〜test09)。
// =====================================================================

final class SpeechCutTests: XCTestCase {

    /// 素材 0 の 0〜20 秒がひと続きの話
    private func talking(breaks: [Double] = []) -> SpeechGuard {
        SpeechGuard(testIntervals: [0: [0.0...20.0]], bounds: [0: 0.0...60.0], breaks: [0: breaks])
    }

    private func holes(_ list: [(clip: Int, start: Double, end: Double)]) -> [Double] {
        guard list.count >= 2 else { return [] }
        return (1..<list.count).map { list[$0].start - list[$0 - 1].end }
    }

    /// 同じ話の中で 0〜7 秒と 7〜12 秒が隣り合う(目安 4 秒・上限 7 秒)。7〜9 秒が消えない
    func test01_touchingPiecesInsideSpeechAreNotPushedApart() {
        let guardSpeech = talking()
        let input: [(clip: Int, start: Double, end: Double)] = [(0, 0, 7), (0, 7, 12)]
        let once = AutoEditor.mergedForTesting(input, joinGap: 2, maxOutput: 7, minOutput: 1.5, guardSpeech: guardSpeech)
        XCTAssertTrue(holes(once).allSatisfy { $0 < 0.05 }, "話の中に穴があいた: \(once)")
        XCTAssertEqual(once.first?.start ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(once.last?.end ?? -1, 12, accuracy: 0.001)
        // 2 度通しても変わらない
        let twice = AutoEditor.mergedForTesting(once, joinGap: 2, maxOutput: 7, minOutput: 1.5, guardSpeech: guardSpeech)
        XCTAssertEqual(twice.count, once.count)
        XCTAssertEqual(twice.last?.end ?? -1, 12, accuracy: 0.001)
    }

    /// 実際の動画の冒頭と同じ並び(0〜4.70、5〜9.95、11〜16.70)。4.70〜6.70 と 9.95〜11.95 が消えない
    func test02_openingOfTheOwnersVideoKeepsItsWords() {
        let guardSpeech = talking()
        let input: [(clip: Int, start: Double, end: Double)] = [(0, 0, 4.70), (0, 5, 9.95), (0, 11, 16.70)]
        let out = AutoEditor.mergedForTesting(input, joinGap: 2, maxOutput: 7, minOutput: 1.5, guardSpeech: guardSpeech)
        for piece in out {
            XCTAssertFalse(abs(piece.start - 6.70) < 0.01, "2 秒遅らせた始まりが残っている: \(out)")
            XCTAssertFalse(abs(piece.start - 11.95) < 0.01, "2 秒遅らせた始まりが残っている: \(out)")
        }
        // 穴は、もともとあった分(0.3 秒・1.05 秒)より広がらない
        XCTAssertTrue(holes(out).allSatisfy { $0 <= 1.06 }, "穴が広がった: \(out)")
    }

    /// 話していない所では、前と同じく少しあけてよい(風景のカットは短いままにできる)
    func test03_silentPiecesMayStillBeSpaced() {
        let silent = SpeechGuard(testIntervals: [0: []], bounds: [0: 0.0...60.0])
        let input: [(clip: Int, start: Double, end: Double)] = [(0, 0, 7), (0, 7, 12)]
        let out = AutoEditor.mergedForTesting(input, joinGap: 2, maxOutput: 7, minOutput: 1.5, guardSpeech: silent)
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.last?.start ?? -1, 9, accuracy: 0.001)
    }

    /// 切れ目の無い 12 秒の話を上限 7 秒で切らない(話の終わりまで延ばす)
    func test04_capNeverCutsInsideSpeechWithoutBreak() {
        let guardSpeech = SpeechGuard(testIntervals: [0: [0.0...12.0]], bounds: [0: 0.0...60.0])
        let end = guardSpeech.cappedEnd(start: 0, end: 12, clip: 0, maxLength: 7, minLength: 1.5)
        XCTAssertEqual(end, 12, accuracy: 0.001)
    }

    /// 切れ目があれば、上限の手前の切れ目で切る。上限の手前に無ければ、次の切れ目まで延ばす
    func test05_capUsesBreaks() {
        let before = talking(breaks: [5.0, 10.0])
        XCTAssertEqual(before.cappedEnd(start: 0, end: 20, clip: 0, maxLength: 7, minLength: 1.5), 5, accuracy: 0.001)
        let after = talking(breaks: [9.0])
        XCTAssertEqual(after.cappedEnd(start: 0, end: 20, clip: 0, maxLength: 7, minLength: 1.5), 9, accuracy: 0.001)
    }

    /// 話のひと区切りの端
    func test06_unitEdges() {
        let guardSpeech = talking(breaks: [5.0, 10.0])
        XCTAssertEqual(guardSpeech.unitStart(7, clip: 0), 5, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.unitEnd(7, clip: 0), 10, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.unitEnd(12, clip: 0), 20, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.unitStart(3, clip: 0), 0, accuracy: 0.001)
        // 切れ目の上・話の外は動かさない
        XCTAssertEqual(guardSpeech.unitEnd(5, clip: 0), 5, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.unitStart(30, clip: 0), 30, accuracy: 0.001)
        XCTAssertTrue(guardSpeech.sameUtterance(4.7, 6.7, clip: 0))
        XCTAssertFalse(guardSpeech.sameUtterance(19, 25, clip: 0))
    }

    /// 選ばれた所(AI カット)の端は大きく動かさない: 話の終わりが 3 秒以内ならそこまで、遠ければすぐの切れ目まで。
    /// 切れ目も遠い(切れ目の無い長い音)なら動かさない。前は話の終わりまで延ばしていて、3 秒の場面が 12 秒になった
    func test07_chosenEdgesMoveOnlyALittle() {
        let guardSpeech = talking(breaks: [5.0, 10.0])
        XCTAssertEqual(guardSpeech.nearEnd(18, clip: 0, upper: 60), 20, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.nearEnd(7, clip: 0, upper: 60), 10, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.nearStart(2, clip: 0, lower: 0), 0, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.nearStart(12, clip: 0, lower: 0), 10, accuracy: 0.001)
        // 話の外は動かさない
        XCTAssertEqual(guardSpeech.nearEnd(30, clip: 0, upper: 60), 30, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.nearStart(30, clip: 0, lower: 0), 30, accuracy: 0.001)
        let long = SpeechGuard(testIntervals: [0: [0.0...40.0]], bounds: [0: 0.0...60.0])
        XCTAssertEqual(long.nearEnd(10, clip: 0, upper: 60), 10, accuracy: 0.001)
        XCTAssertEqual(long.nearStart(30, clip: 0, lower: 0), 30, accuracy: 0.001)
    }

    /// ひと続きの話に入れなかった音(短くて声と決めきれなかった、ピッという音・物音・短い声など)は、1 つずつ守る:
    /// 音の途中なら、その音の外(前後 0.15 秒。隣の音がすぐなら、間の真ん中)へ出す
    func test08_soundsAreLeftOneByOne() {
        let guardSpeech = SpeechGuard(testIntervals: [0: []], bounds: [0: 0.0...60.0],
                                      sounds: [0: [3.0...3.35, 3.8...4.15, 7.0...9.6, 9.8...12.0]])
        XCTAssertFalse(guardSpeech.isInsideSpeech(3.2, clip: 0))
        XCTAssertEqual(guardSpeech.safeEnd(3.2, clip: 0, upper: 60), 3.2, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.soundExit(after: 3.2, clip: 0) ?? -1, 3.5, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.soundExit(before: 3.2, clip: 0) ?? -1, 2.85, accuracy: 0.001)
        // 音の外・音の端は動かさない
        XCTAssertNil(guardSpeech.soundExit(after: 3.5, clip: 0))
        XCTAssertNil(guardSpeech.soundExit(before: 3.35, clip: 0))
        XCTAssertNil(guardSpeech.soundExit(after: 20, clip: 0))
        // 隣の音が 0.2 秒先なら、間の真ん中まで
        XCTAssertEqual(guardSpeech.soundExit(after: 8.0, clip: 0) ?? -1, 9.7, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.soundExit(before: 11.0, clip: 0) ?? -1, 9.7, accuracy: 0.001)
        // 割合は、音のある所だけ(3.0〜3.35 と 3.8〜4.0)
        XCTAssertEqual(guardSpeech.soundCoverage(start: 3.0, end: 4.0, clip: 0), 0.55, accuracy: 0.001)
        XCTAssertEqual(guardSpeech.speechCoverage(start: 3.0, end: 4.0, clip: 0), 0, accuracy: 0.001)
    }

    /// ひと続きの話に入れる音: 声と確かめられた音と、確かめられなくても 0.6 秒以上続く音。
    /// 短くて確かめられなかった音(ピッという音)は入れない。15 秒より長い音は、確かめられた所が 3 分の 1 以上のときだけ
    func test09_shortUnconfirmedSoundsAreNotUtterances() {
        let sound: [ClosedRange<Double>] = [0.0...0.35, 0.8...1.15, 4.0...6.6, 7.1...9.0, 12.0...12.3,
                                            20.0...38.0, 40.0...58.0]
        let confirmed: [ClosedRange<Double>] = [4.2...6.4, 12.05...12.25, 21.0...24.0, 41.0...52.0]
        let runs = HighlightAnalyzer.utterances(sound: sound, confirmed: confirmed)
        let expected: [ClosedRange<Double>] = [4.0...6.6, 7.1...9.0, 12.0...12.3, 21.0...24.0, 40.0...58.0]
        XCTAssertEqual(runs, expected)
        // 声と確かめられた所が無くても、0.6 秒以上の音は入る(話しているのに声と決めきれなかった文)
        XCTAssertEqual(HighlightAnalyzer.utterances(sound: [1.0...3.6, 4.1...4.45], confirmed: []), [1.0...3.6])
        // 15 秒より長い音: 確かめられた所が 3 分の 1 以上(18 秒のうち 7 秒)なら入り、満たない(5 秒)なら確かめられた所だけ
        XCTAssertEqual(HighlightAnalyzer.utterances(sound: [10.0...28.0], confirmed: [12.0...19.0]), [10.0...28.0])
        XCTAssertEqual(HighlightAnalyzer.utterances(sound: [10.0...28.0], confirmed: [12.0...17.0]), [12.0...17.0])
    }
}
