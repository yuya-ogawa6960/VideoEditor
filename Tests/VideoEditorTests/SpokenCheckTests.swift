import XCTest
@testable import VideoEditor

// =====================================================================
// できあがりをつなげて聞き直す確認(SpokenCheck)の検査。作った例文と数字だけで確かめる。動画も音声も使わない。
// =====================================================================

final class SpokenCheckTests: XCTestCase {

    /// 切れ端 1 つ。said は話した言葉(できあがりの秒)で、それ以外は音のない所
    private func part(_ start: Double, _ end: Double, _ said: [(String, Double, Double)], continues: Bool = false,
                      headRoom: Double = 0, tailRoom: Double = 0) -> SpokenCheck.Part {
        var part = SpokenCheck.Part(start: start, end: end, headRoom: headRoom, tailRoom: tailRoom, continues: continues)
        var cursor = start
        for (text, from, to) in said {
            part.words.append(TimedToken(text: text, start: from, end: to))
            if from > cursor { part.quiet.append(cursor...from) }
            cursor = to
        }
        if end > cursor { part.quiet.append(cursor...end) }
        return part
    }

    private func assertCuts(_ found: [(start: Double, end: Double)], _ expected: [(Double, Double)], _ note: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(note) \(found)", file: file, line: line)
        for (item, want) in zip(found, expected) {
            XCTAssertEqual(item.start, want.0, accuracy: 0.001, note, file: file, line: line)
            XCTAssertEqual(item.end, want.1, accuracy: 0.001, note, file: file, line: line)
        }
    }

    private let first = ("昨日の夜に見た映画が", 1.6, 3.6)
    private let again = ("昨日の夜に見た映画がすごく長かった", 4.2, 7.5)

    /// 長い間をあけて話し直した所は、間を切ると続けて聞こえる。前の切れ端の終わりから、話し直す手前までを外す
    func test01_retakeAcrossAJoin() {
        let parts = [part(0, 3.8, [("みなさんこんにちは", 0.2, 1.2), first], continues: true), part(3.8, 8, [again])]
        assertCuts(SpokenCheck.retakes(parts: parts, cuts: [], level: 0), [(1.45, 4.05)])
        // 前に話が無ければ、切れ端の頭から
        let alone = [part(0, 3.8, [first], continues: true), part(3.8, 8, [again])]
        assertCuts(SpokenCheck.retakes(parts: alone, cuts: [], level: 0), [(0, 4.05)])
        // 切る強さが「強め」でも、ここでは標準で見る
        assertCuts(SpokenCheck.retakes(parts: parts, cuts: [], level: 1), [(1.45, 4.05)])
    }

    /// またがない: 別の素材・ほかの場面をはさんだ所、話し直すまでに見せ場が残っている所
    func test02_leavesOtherScenesAlone() {
        let apart = [part(0, 3.8, [first]), part(3.8, 8, [again])]
        assertCuts(SpokenCheck.retakes(parts: apart, cuts: [], level: 0), [], "ひと続きでない切れ端")
        // 間に 2 秒、食べている所が残っている
        let eating = [part(0, 5.6, [first], continues: true), part(5.6, 9.4, [("昨日の夜に見た映画がすごく長かった", 5.8, 9)])]
        assertCuts(SpokenCheck.retakes(parts: eating, cuts: [], level: 0), [], "見せ場をはさんでいる")
        // 素材の上でもう見てある所(つなぎ目も詰めた所も無い)は、ここでは切らない
        let single = [part(0, 8, [first, again])]
        assertCuts(SpokenCheck.retakes(parts: single, cuts: [], level: 0), [], "1 つの切れ端の中")
        // 違う話
        let other = [part(0, 3.8, [first], continues: true), part(3.8, 8, [("今日の朝に食べたパンがおいしかった", 4.2, 7.5)])]
        assertCuts(SpokenCheck.retakes(parts: other, cuts: [], level: 0), [], "別の話")
        XCTAssertTrue(SpokenCheck.retakes(parts: [], cuts: [], level: 0).isEmpty)
    }

    /// 整理で詰める間をはさんでいれば、詰めたあとの並びで見る。返すのは詰める前の秒で、間も一緒に外す
    func test03_retakeAcrossACutPause() {
        let whole = part(0, 14, [("これは去年の秋に", 2, 4), ("これは去年の秋に買った帽子です", 9, 12.5)])
        // 詰める前は 5 秒あいているので、別の話とみなす
        assertCuts(SpokenCheck.retakes(parts: [whole], cuts: [], level: 0), [])
        assertCuts(SpokenCheck.retakes(parts: [whole], cuts: [(4.15, 8.85)], level: 0), [(0, 8.85)])
        // 前に詰めた所があっても、時刻がずれない
        let later = part(0, 30, [("おはようございます", 1, 3), ("これは去年の秋に", 12, 14), ("これは去年の秋に買った帽子です", 19, 22.5),
                                 ("気に入っています", 23, 25)])
        assertCuts(SpokenCheck.retakes(parts: [later], cuts: [(3.15, 11.85), (14.15, 18.85), (25.15, 30)], level: 0), [(3.15, 18.85)])
    }

    /// つなぎで前後と重なっている所には、かけない(言葉の切れ端だけが残るため)
    func test04_staysOutOfTransitions() {
        let near = [part(0, 3.8, [first], continues: true, headRoom: 1), part(3.8, 8, [again])]
        assertCuts(SpokenCheck.retakes(parts: near, cuts: [], level: 0), [], "頭が前の場面と重なっている")
        let far = [part(0, 3.8, [("みなさんこんにちは", 0.2, 1.2), first], continues: true, headRoom: 1), part(3.8, 8, [again], tailRoom: 1)]
        assertCuts(SpokenCheck.retakes(parts: far, cuts: [], level: 0), [(1.45, 4.05)], "重なりにかからない")
    }

    /// 決めきれない所は、切れ端をまたいでいても 1 か所として返す
    func test05_doubts() {
        let talk: [(String, Double, Double)] = [
            ("いつも行くあのお店の名前は", 1, 3.4), ("なんだっけ", 4.4, 5.2), ("えーと", 6, 6.6),
            ("いつも行くあのお店の名前は駅前食堂です", 8, 12)
        ]
        let whole = [part(0, 14, talk)]
        let found = SpokenCheck.doubts(parts: whole, level: 0)
        XCTAssertEqual(found.count, 1, "\(found)")
        XCTAssertEqual(found.first?.kind, .again)
        XCTAssertEqual(found.first?.start ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(found.first?.end ?? -1, 7.85, accuracy: 0.001)
        // 同じ話を 2 つの切れ端に分けても同じ
        let split = [part(0, 5.6, Array(talk.prefix(2)), continues: true), part(5.6, 14, Array(talk.suffix(2)))]
        XCTAssertEqual(SpokenCheck.doubts(parts: split, level: 0), found)
        // ひと続きでなければ、またいで聞かない
        let apart = [part(0, 5.6, Array(talk.prefix(2))), part(5.6, 14, Array(talk.suffix(2)))]
        XCTAssertFalse(SpokenCheck.doubts(parts: apart, level: 0).contains { $0.end > 5.6 && $0.start < 5.6 })
        // ふつうの話では聞かない
        let plain = [part(0, 9, [("今日は近くの公園に来ました", 1, 3.5), ("桜がきれいに咲いています", 4, 7)])]
        XCTAssertTrue(SpokenCheck.doubts(parts: plain, level: 0).isEmpty)
        XCTAssertTrue(SpokenCheck.doubts(parts: whole, level: 0, limit: 0).isEmpty)
    }

    /// 詰めた時刻と、その逆
    func test06_squeeze() {
        let squeeze = SpokenCheck.Squeeze([(5, 6), (2, 3), (2.5, 4), (9, 9)])
        XCTAssertEqual(squeeze.cuts.map { $0.start }, [2, 5])
        XCTAssertEqual(squeeze.cuts.map { $0.end }, [4, 6])
        for (time, moved) in [(1.0, 1.0), (2, 2), (3, 2), (4, 2), (4.5, 2.5), (5.5, 3), (6, 3), (8, 5)] {
            XCTAssertEqual(squeeze.moved(time), moved, accuracy: 1e-9)
        }
        XCTAssertEqual(squeeze.original(2, after: false), 2, accuracy: 1e-9)
        XCTAssertEqual(squeeze.original(2, after: true), 4, accuracy: 1e-9)
        XCTAssertEqual(squeeze.original(3, after: false), 5, accuracy: 1e-9)
        XCTAssertEqual(squeeze.original(3, after: true), 6, accuracy: 1e-9)
        XCTAssertEqual(squeeze.original(5, after: true), 8, accuracy: 1e-9)
        XCTAssertTrue(squeeze.hides(3))
        XCTAssertFalse(squeeze.hides(4.5))
    }
}
