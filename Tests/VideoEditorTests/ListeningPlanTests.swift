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
        let heard = [token("昨日", 8.6, 9.2), token("今日", 9.8, 10.4), token("は", 10.4, 10.5), token("雨", 12.7, 13.4), token("です", 13.5, 13.9)]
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

    func testALongRunOnTheEdgeIsDividedByLetter() {
        let heard = [token("あいうえおかきくけこ", 10, 15)]
        XCTAssertEqual(ListeningPlan.words(heard, from: 10, to: 12.5).map(\.text), ["あいうえお"])
        XCTAssertEqual(ListeningPlan.words(heard, from: 12.5, to: 20).map(\.text), ["かきくけこ"])
        XCTAssertEqual(ListeningPlan.words(heard, from: 9, to: 20), heard)
    }

    // MARK: 50 秒ごとの境目

    func testAWordOnTheBorderIsNeitherLostNorDoubled() {
        // 境目(50 秒)にかかる「珈琲」を、前の部分も後ろの部分も聞いている
        let first = [token("朝", 48.2, 48.6), token("の", 48.6, 48.7), token("珈琲", 49.6, 50.3), token("が", 50.3, 50.5)]
        let second = [token("の", 49, 49.1), token("珈琲", 49.62, 50.33), token("が", 50.34, 50.5), token("好き", 50.6, 51.2)]
        let result = ListeningPlan.joined([(core: 0...50, words: first), (core: 50...100, words: second)])
        XCTAssertEqual(result.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
        XCTAssertTrue(zip(result, result.dropFirst()).allSatisfy { $0.start <= $1.start })
        // 後ろの部分だけが聞き取れたとき
        let late = ListeningPlan.joined([(core: 0...50, words: Array(first.prefix(2))), (core: 50...100, words: second)])
        XCTAssertEqual(late.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
        // 前の部分だけが聞き取れたとき
        let early = ListeningPlan.joined([(core: 0...50, words: first), (core: 50...100, words: Array(second.suffix(1)))])
        XCTAssertEqual(early.map(\.text), ["朝", "の", "珈琲", "が", "好き"])
    }
}
