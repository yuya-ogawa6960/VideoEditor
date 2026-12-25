import XCTest
@testable import VideoEditor

// =====================================================================
// 「話の途中で切らない」の検査(1.12.138)。
// 1.12.137 までは、続いている話の中に 2 秒の穴があいていた(「今、室蘭にいます」の「室蘭」が消える)。
// 原因だった 2 か所(切れ端をつなぐ処理・1 カットの上限で切る処理)を、数字だけで確かめる。動画は使わない。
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
}
