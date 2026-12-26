import XCTest
@testable import VideoEditor

// =====================================================================
// 話していない間の動き(QuietAction)の検査。0.25 秒ごとの数字だけで確かめる。動画は使わない。
// =====================================================================

final class QuietActionTests: XCTestCase {

    private func assertParts(_ values: [Double], start: Double = 10, _ expected: [(Double, Double)],
                             _ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let parts = QuietAction.movingParts(values, start: start)
        XCTAssertEqual(parts.count, expected.count, "\(note) \(parts)", file: file, line: line)
        for (part, want) in zip(parts, expected) {
            XCTAssertEqual(part.lowerBound, want.0, accuracy: 0.001, note, file: file, line: line)
            XCTAssertEqual(part.upperBound, want.1, accuracy: 0.001, note, file: file, line: line)
        }
    }

    /// 止まっている画の中の動きを、前後 0.25 秒を付けて見つける
    func test01_findsTheAction() {
        // 1 秒止まって、1.5 秒動いて、また止まる
        let values: [Double] = [0.3, 0.4, 0.3, 0.3, 4, 6, 5, 3, 4, 5, 0.4, 0.3, 0.3, 0.4]
        assertParts(values, [(10.75, 12.75)])
        // 途中の 0.75 秒までの休みは、ひと続き(持ち上げて、口に運んで、かむ)
        assertParts([4, 4, 0.2, 0.2, 0.2, 5, 5, 0.2, 0.2, 0.2, 0.2, 0.2], [(10, 12)])
        // それより長い休みがあれば、別の動き
        assertParts([4, 4, 0.2, 0.2, 0.2, 0.2, 5, 5, 0.2, 0.2, 0.2, 0.2], [(10, 10.75), (11.25, 12.25)])
    }

    /// 動きとみなさないもの: ずっと揺れている画・息づかい・1 マスだけの跳ね・短すぎる並び
    func test02_ignoresShakeAndFlicker() {
        assertParts(Array(repeating: 5, count: 20), [], "ずっと同じだけ揺れている")
        assertParts([4, 5, 6, 5, 4, 5, 7, 6, 5, 4, 5, 6], [], "手持ちの揺れ")
        assertParts([0.4, 0.6, 1.2, 1.4, 0.9, 0.5, 1.1, 0.4], [], "息づかい")
        assertParts([0.3, 0.3, 9, 0.3, 0.3, 0.3, 0.3, 0.3], [], "明るさが 1 回だけ変わった")
        assertParts([9, 9, 9], [])
        // 揺れている画でも、はっきり大きい動きは見つける
        assertParts([2, 2, 2, 2, 9, 9, 8, 2, 2, 2, 2, 2], [(10.75, 12)])
    }

    /// 話が終わってから 1 秒までに始まった動きの、落ち着く所。始まりが遅い・長すぎるときは、今までどおりの長さにまかせる
    func test03_settles() {
        let moving = [10.5...13.0, 16.0...17.0]
        XCTAssertEqual(QuietAction.settles(after: 10, by: 14, moving: moving), 13)
        XCTAssertEqual(QuietAction.settles(after: 10, by: 13, moving: moving), 13)
        XCTAssertNil(QuietAction.settles(after: 10, by: 12, moving: moving), "まだ落ち着かない")
        XCTAssertNil(QuietAction.settles(after: 9, by: 14, moving: moving), "1 秒より後に始まる")
        XCTAssertEqual(QuietAction.settles(after: 12.8, by: 20, moving: moving), nil, "もう終わりかけ・次の動きは遠い")
        XCTAssertNil(QuietAction.settles(after: 10, by: 14, moving: []))
    }

    /// 見せる長さは、動きが落ち着くまで延びる。短くはならず、次の話の手前を越えない
    func test04_glimpseWaitsForTheAction() {
        let runs = [2.0...5.0, 15.0...18.0]
        func scenes(_ calm: Double?) -> [ClosedRange<Double>] {
            TalkPlanner.quietScenes(after: runs, upper: 18, settled: { _ in calm })
        }
        XCTAssertEqual(scenes(nil), TalkPlanner.quietScenes(after: runs, upper: 18))
        XCTAssertEqual(scenes(nil).first?.upperBound ?? 0, 7, accuracy: 0.001)
        XCTAssertEqual(scenes(8.5).first?.upperBound ?? 0, 8.5, accuracy: 0.001)
        XCTAssertEqual(scenes(6).first?.upperBound ?? 0, 7, accuracy: 0.001, "動きが早く終わっても、今までの長さは見せる")
        XCTAssertEqual(scenes(40).first?.upperBound ?? 0, 15, accuracy: 0.001, "次の話には入らない")
    }
}
