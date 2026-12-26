import XCTest
@testable import VideoEditor

/// 細かく切った動画を、前後の音も一緒に聞くための範囲の決め方(ListeningPlan)
final class ListeningPlanTests: XCTestCase {
    private func piece(_ start: Double, _ end: Double, _ source: String = "a", length: Double? = 100) -> ListeningPlan.Piece {
        ListeningPlan.Piece(source: source, start: start, end: end, sourceLength: length)
    }

    private func token(_ text: String, _ start: Double, _ end: Double) -> TimedToken {
        TimedToken(text: text, start: start, end: end)
    }

    func testNearPiecesAreHeardTogether() {
        let groups = ListeningPlan.groups([piece(10, 13), piece(14, 18), piece(22, 25)])
        XCTAssertEqual(groups, [ListeningPlan.Group(members: [0, 1, 2], start: 8.5, end: 26.5)])
    }

    func testFarPiecesAndOtherSourcesAreHeardApart() {
        let groups = ListeningPlan.groups([piece(10, 13), piece(40, 44), piece(12, 15, "b")])
        XCTAssertEqual(groups.map(\.members), [[0], [1], [2]])
        XCTAssertEqual(groups[1].start, 38.5)
    }

    func testTheEdgesOfTheSource() {
        let groups = ListeningPlan.groups([piece(0.5, 4), piece(97, 99.4)])
        XCTAssertEqual(groups[0].start, 0)
        XCTAssertEqual(groups[1].end, 100)
        // 素材の長さが分からない・記録より長いときも、残した所より短くはならない
        XCTAssertEqual(ListeningPlan.groups([piece(5, 9, length: nil)])[0].end, 10.5)
        XCTAssertEqual(ListeningPlan.groups([piece(5, 9, length: 8)])[0].end, 9)
    }

    func testReorderedAndRepeatedPieces() {
        // 並べ替えたり、同じ所を 2 回使ったりしても、どの切れ端もちょうど 1 回ずつ入る
        let pieces = [piece(30, 34), piece(10, 12), piece(31, 33), piece(35, 36), piece(13, 20)]
        let groups = ListeningPlan.groups(pieces)
        XCTAssertEqual(groups.flatMap(\.members).sorted(), [0, 1, 2, 3, 4])
        for group in groups {
            for member in group.members {
                XCTAssertLessThanOrEqual(group.start, pieces[member].start)
                XCTAssertGreaterThanOrEqual(group.end, pieces[member].end)
            }
        }
        XCTAssertEqual(groups.count, 2)
    }

    func testAVeryLongVideoIsHeardInParts() {
        let pieces = (0..<400).map { piece(Double($0) * 10, Double($0) * 10 + 8, length: 4_000) }
        let groups = ListeningPlan.groups(pieces)
        XCTAssertGreaterThan(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { $0.end - $0.start <= ListeningPlan.longestGroup + ListeningPlan.margin * 2 })
        XCTAssertEqual(ListeningPlan.groups([piece(0, 3_600, length: 3_600)]).count, 1)
    }

    // MARK: 言葉を分ける

    func testOnlyTheWordsThatAreStillInTheVideo() {
        let heard = [token("昨日", 8.6, 9.2), token("今日", 9.8, 10.4), token("は", 10.4, 10.5), token("雨", 12.8, 13.3), token("です", 13.4, 13.8)]
        let kept = ListeningPlan.words(heard, from: 10, to: 13)
        XCTAssertEqual(kept.map(\.text), ["今日", "は"])
        XCTAssertEqual(kept[0].start, 10)
        XCTAssertEqual(ListeningPlan.words(heard, from: 10, to: 13.2).map(\.text), ["今日", "は", "雨"])
        XCTAssertEqual(ListeningPlan.words(heard, from: 10, to: 13.2).last?.end, 13.2)
        XCTAssertTrue(ListeningPlan.words(heard, from: 11, to: 12).isEmpty)
    }

    func testNextPiecesShareNoWord() {
        let heard = (0..<40).map { token("語\($0)", Double($0) * 0.5, Double($0) * 0.5 + 0.5) }
        let first = ListeningPlan.words(heard, from: 0, to: 7.75)
        let second = ListeningPlan.words(heard, from: 7.75, to: 20)
        XCTAssertEqual((first + second).map(\.text), heard.map(\.text))
    }

    /// 言葉の時刻が前後の間まで伸びていても、間を詰めた動画の字幕から消えない
    func testAWordStretchedOverATrimmedPauseStays() {
        // 「です」は 4.7〜5 秒で話したのに、次の言葉の頭まで伸びて届いた。間は 5.15〜5.85 秒を外してある
        let pieces = [(start: 0.0, end: 5.15), (start: 5.85, end: 9.0)]
        func texts(_ heard: [TimedToken]) -> [[String]] { ListeningPlan.divided(heard, among: pieces).map { $0.map(\.text) } }
        XCTAssertEqual(texts([token("雨", 4.2, 4.7), token("です", 4.7, 5.95), token("明日", 5.95, 6.5)]), [["雨", "です"], ["明日"]])
        XCTAssertEqual(ListeningPlan.divided([token("です", 4.7, 5.95)], among: pieces)[0].first?.end, 5.15)
        // 途中の文字で切れて「あり」にならない
        XCTAssertEqual(texts([token("ありがとう", 4.5, 5.95)]), [["ありがとう"], []])
        // 頭が前の間まで伸びて届いた言葉は、後ろの切れ端
        XCTAssertEqual(texts([token("です。", 4.6, 5), token("それで", 5, 6.35), token("ね", 6.35, 6.5)]), [["です。"], ["それで", "ね"]])
        // 「〜です。」の印があれば、後ろの方が長く重なっていても、間の前
        XCTAssertEqual(texts([token("雨", 4.2, 4.7), token("です。", 4.7, 7), token("明日", 7, 7.5)]), [["雨", "です。"], ["明日"]])
    }

    /// 切った言葉が、縁まで伸びて戻ってこない
    func testTrimmedWordsDoNotComeBack() {
        // 3〜5.8 秒の言い直しの前を切ってある。「に」は 6.2 秒まで伸びて届いた
        let heard = [token("今日", 3, 3.5), token("は", 3.5, 3.7), token("海", 3.7, 4), token("に", 4, 6.2), token("今日", 6.2, 6.7), token("は", 6.7, 6.9)]
        let kept = ListeningPlan.divided(heard, among: [(start: 0, end: 2.9), (start: 5.8, end: 9)])
        XCTAssertEqual(kept.map { $0.map(\.text) }, [[], ["今日", "は"]])
        // 間に挟まった「あのー」は、縁に少しかかっていても戻さない
        let filler = ListeningPlan.divided([token("雨", 4.2, 4.95), token("あのー", 4.95, 6)], among: [(start: 0, end: 5.1), (start: 5.9, end: 9)])
        XCTAssertEqual(filler.map { $0.map(\.text) }, [["雨"], []])
    }

    func testAPieceUsedTwiceGetsTheWordTwice() {
        let heard = [token("雨", 4.2, 4.7), token("です", 4.7, 5.95)]
        let kept = ListeningPlan.divided(heard, among: [(start: 4, end: 5.15), (start: 0, end: 5.15), (start: 5.85, end: 9)])
        XCTAssertEqual(kept.map { $0.map(\.text) }, [["雨", "です"], ["雨", "です"], []])
    }

    /// 文がひとかたまりで届いて縁にかかるときは、単語の切れ目で分ける
    func testAPhraseOnTheEdgeIsDividedBetweenWords() {
        let text = "今日は友達とカフェに行きます"
        let heard = [token(text, 10, 13)]
        let parts = ListeningPlan.divided(heard, among: [(start: 9, end: 11.6), (start: 11.6, end: 20)])
        let first = parts[0].map(\.text).joined()
        let second = parts[1].map(\.text).joined()
        XCTAssertEqual(first + second, text)
        XCTAssertFalse(first.isEmpty)
        XCTAssertTrue(second.contains("カフェ") || first.contains("カフェ"), "\(first)|\(second)")
        XCTAssertFalse(second.hasPrefix("に") || second.hasPrefix("ます") || second.hasPrefix("は"), "\(first)|\(second)")
        XCTAssertEqual(parts[0].last?.end ?? 0, parts[1].first?.start ?? 1, accuracy: 0.6)
        // 動画に残した所にまるごと入るときは、そのまま
        XCTAssertEqual(ListeningPlan.words(heard, from: 9, to: 20), heard)
    }

    func testHowLongAWordTakes() {
        XCTAssertEqual(ListeningPlan.spokenSeconds("です。"), 0.26, accuracy: 0.001)
        XCTAssertEqual(ListeningPlan.spokenSeconds("海へ"), 0.38, accuracy: 0.001)
        XCTAssertFalse(ListeningPlan.isStretched(token("ありがとう", 1, 1.8)))
        XCTAssertTrue(ListeningPlan.isStretched(token("ありがとう", 1, 2.6)))
        XCTAssertFalse(ListeningPlan.isStretched(token("strawberry", 1, 1.9)))
    }

    // MARK: 50 秒ごとの境目

    func testAWordOnTheBorderIsNeitherLostNorDoubled() {
        // 境目(50 秒)にかかる「珈琲」を、前の部分も後ろの部分も聞いている
        let first = [token("朝", 48.2, 48.6), token("の", 48.6, 48.7), token("珈琲", 49.6, 50.3), token("が", 50.3, 50.5)]
        let second = [token("の", 49, 49.1), token("珈琲", 49.62, 50.33), token("が", 50.34, 50.5), token("好き", 50.6, 51.2)]
        let result = ListeningPlan.joined([(core: 0...50, words: first), (core: 50...100, words: second)])
        XCTAssertEqual(result.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
        XCTAssertTrue(zip(result, result.dropFirst()).allSatisfy { $0.start <= $1.start })
        // 2 回目の時刻が半分よりずれて届いても、同じ言葉は 1 つ
        let shifted = [token("お店", 49.55, 49.95), token("は", 49.95, 50.1)]
        let again = [token("お店", 49.82, 50.22), token("は", 50.22, 50.35), token("今日", 50.4, 50.9)]
        XCTAssertEqual(ListeningPlan.joined([(core: 0...50, words: shifted), (core: 50...100, words: again)]).map(\.text), ["お店", "は", "今日"])
        // 本当に続けて 2 回言った言葉は残す
        let twice = [token("早く", 49.1, 49.5), token("早く", 49.55, 49.95)]
        XCTAssertEqual(ListeningPlan.joined([(core: 0...50, words: twice), (core: 50...100, words: [token("早く", 49.56, 49.96), token("行こう", 50.1, 50.7)])]).map(\.text),
                       ["早く", "早く", "行こう"])
        // 後ろの部分だけが聞き取れたとき
        let late = ListeningPlan.joined([(core: 0...50, words: Array(first.prefix(2))), (core: 50...100, words: second)])
        XCTAssertEqual(late.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
        // 前の部分だけが聞き取れたとき
        let early = ListeningPlan.joined([(core: 0...50, words: first), (core: 50...100, words: Array(second.suffix(1)))])
        XCTAssertEqual(early.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
    }
}
