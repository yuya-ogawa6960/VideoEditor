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

    /// 残した所のすぐ前・すぐ後ろの、切った言葉が、縁まで伸びて入ってこない
    func testAStretchedWordOfTheCutPartStaysOut() {
        func texts(_ heard: [TimedToken], _ pieces: [(start: Double, end: Double)]) -> [[String]] {
            ListeningPlan.divided(heard, among: pieces).map { $0.map(\.text) }
        }
        // 「です。」は 4.7〜5 秒で話した。残したのは 6 秒から
        XCTAssertEqual(texts([token("です。", 4.7, 7), token("明日", 7, 7.4)], [(start: 6, end: 12)]), [["明日"]])
        // 「それで」は 5.6〜6 秒で話した。残したのは 5 秒まで
        let end = [token("楽しかった", 3.2, 4.2), token("です。", 4.2, 4.7), token("それで", 4.7, 6)]
        XCTAssertEqual(texts(end, [(start: 0, end: 5)]), [["楽しかった", "です。"]])
        // 句点が無くても、「です」の後ろは次の文
        let bare = [token("楽しかった", 3.2, 4.2), token("です", 4.2, 4.7), token("それで", 4.7, 6.4), token("海", 6.42, 6.7)]
        XCTAssertEqual(texts(bare, [(start: 0, end: 5)]), [["楽しかった", "です"]])
        XCTAssertEqual(texts(bare, [(start: 0, end: 4.9), (start: 5.9, end: 9)]), [["楽しかった", "です"], ["それで", "海"]])
        // 前の言葉も伸びているとき
        XCTAssertEqual(texts([token("です。", 4.6, 5.9), token("それで", 5.9, 7.4)], [(start: 0, end: 5.1), (start: 7, end: 12)]),
                       [["です。"], ["それで"]])
        // 助詞の前の言葉は、助詞に続けて話している
        XCTAssertEqual(texts([token("昨日", 3, 3.5), token("海", 3.52, 6.2), token("に", 6.2, 6.33)], [(start: 0, end: 3.7), (start: 5.8, end: 9)]),
                       [["昨日"], ["海", "に"]])
    }

    /// 冒頭の見せ場と本編のように、同じ所を 2 回使うと、どちらにも言葉が入る
    func testAHookAndTheWholeVideoBothGetTheirWords() {
        let heard = [token("今日", 3.2, 3.7), token("は", 3.7, 3.83), token("雨", 4.2, 4.45), token("です。", 4.7, 6.2), token("明日", 6.2, 6.7)]
        let kept = ListeningPlan.divided(heard, among: [(start: 2.9, end: 5.25), (start: 0, end: 30)])
        XCTAssertEqual(kept[0].map(\.text), ["今日", "は", "雨", "です。"])
        XCTAssertEqual(kept[1].map(\.text), heard.map(\.text))
        // 文がひとかたまりで届いても、見せ場には、そこで話している所だけが入る
        let phrase = [token("今日は友達とカフェに行きます", 4, 7.4)]
        let parts = ListeningPlan.divided(phrase, among: [(start: 3.8, end: 5.5), (start: 0, end: 30)])
        XCTAssertEqual(parts[1], phrase)
        XCTAssertFalse(parts[0].isEmpty)
        XCTAssertTrue(parts[0].first?.text.hasPrefix("今日") == true)
        XCTAssertFalse(parts[0].contains { $0.text.contains("行きます") })
        // 並べ替えただけなら、間の言葉は 1 か所にだけ入る
        let shuffled = ListeningPlan.divided([token("雨", 4.2, 4.7), token("です。", 4.7, 5.95), token("明日", 5.95, 6.5)],
                                             among: [(start: 5.85, end: 9), (start: 0, end: 5.15)])
        XCTAssertEqual(shuffled.map { $0.map(\.text) }, [["明日"], ["雨", "です。"]])
    }

    /// 間の途中の一言は残す。景色だけの長い切れ端には、言葉を入れない
    func testALoneWordBetweenTwoPauses() {
        let heard = [token("海", 3, 3.25), token("です。", 3.27, 3.6), token("でも", 3.62, 7), token("今日", 7.02, 7.5)]
        func texts(_ middle: (start: Double, end: Double)) -> [[String]] {
            ListeningPlan.divided(heard, among: [(start: 0, end: 3.7), middle, (start: 6.95, end: 9)]).map { $0.map(\.text) }
        }
        XCTAssertEqual(texts((start: 5.2, end: 5.8)), [["海", "です。"], ["でも"], ["今日"]])
        XCTAssertEqual(texts((start: 4.3, end: 6.3)), [["海", "です。"], [], ["今日"]])
    }

    /// 「はい。」のような一言の文を切ったら、間まで伸びた分が、残した所に戻ってこない
    func testAOneWordSentenceThatWasCutStaysOut() {
        func texts(_ heard: [TimedToken], _ pieces: [(start: Double, end: Double)]) -> [[String]] {
            ListeningPlan.divided(heard, among: pieces).map { $0.map(\.text) }
        }
        // 前の言葉が、前の間を持っている →「はい。」は頭で話した
        let early = [token("行きます。", 1, 2.9), token("はい。", 2.9, 4.4), token("それで", 4.42, 4.8)]
        XCTAssertEqual(texts(early, [(start: 0, end: 1.8), (start: 4, end: 6)]), [["行きます。"], ["それで"]])
        XCTAssertEqual(texts(early, [(start: 0, end: 1.8), (start: 2.8, end: 3.4), (start: 4.3, end: 6)]), [["行きます。"], ["はい。"], ["それで"]])
        // 後ろの言葉が、後ろの間を持っている →「はい。」は終わりで話した
        let late = [token("行きます。", 1, 1.7), token("はい。", 1.72, 3.4), token("明日", 3.4, 5)]
        XCTAssertEqual(texts(late, [(start: 0, end: 2.2), (start: 4.4, end: 6)]), [["行きます。"], ["明日"]])
        // 後ろに間が残っている →「はい。」は終わりで話した
        let apart = [token("行きます。", 1, 1.7), token("はい。", 1.72, 3.4), token("明日", 3.9, 4.4)]
        XCTAssertEqual(texts(apart, [(start: 0, end: 2.2), (start: 3.8, end: 6)]), [["行きます。"], ["明日"]])
        XCTAssertEqual(texts(apart, [(start: 0, end: 1.75), (start: 3, end: 6)]), [["行きます。"], ["はい。", "明日"]])
    }

    /// 数と「円」、「twenty-」と「five」の間では分けない
    func testNumbersAreNotCutApart() {
        for text in ["1800円", "twenty-five", "12:30"] {
            let parts = ListeningPlan.divided([token(text, 4.4, 5.3)], among: [(start: 0, end: 5.1), (start: 5.1, end: 9)])
            XCTAssertEqual(parts.map { $0.map(\.text) }, [[text], []], text)
        }
        // 「ました。」のような短い言葉も分けない
        XCTAssertEqual(ListeningPlan.divided([token("ました。", 4.4, 5)], among: [(start: 0, end: 4.8), (start: 4.8, end: 9)]).map { $0.map(\.text) },
                       [["ました。"], []])
    }

    // MARK: 作り物の会話で数える

    private struct Dice {
        var seed: UInt32
        mutating func roll() -> Double {
            seed = (seed &* 1_103_515_245 &+ 12_345) & 0x7fff_ffff
            return Double(seed) / Double(0x7fff_ffff)
        }
    }

    private struct Talk {
        /// 本当に話した言葉
        var said: [TimedToken] = []
        /// 文の終わりの言葉の番号
        var ends: [Int] = []
        /// 音声認識から届いた言葉(間が前後の言葉に含まれる。いくつかの言葉がひとかたまりのこともある)と、その中身(said の番号)
        var heard: [TimedToken] = []
        var groups: [ClosedRange<Int>] = []
    }

    /// 6 文の会話。marks: 句点を付けるか。joins: 言葉をひとかたまりにまとめる割合。slow: 話す長さ(1 がふつう。小さいほど早口)
    private func madeUpTalk(_ dice: inout Dice, marks: Bool, joins: Double, slow: Double) -> Talk {
        let heads = ["それで", "今日", "あと", "でも", "まず", "明日"]
        let middles = ["今日", "は", "海", "に", "とても", "暑い", "友達", "と", "カフェ", "行って", "食べた", "ケーキ", "が", "美味しい"]
        let tails = ["です", "ます", "ました", "よね", "だよ"]
        func pick(_ words: [String], _ value: Double) -> String { words[min(words.count - 1, Int(value * Double(words.count)))] }
        var talk = Talk()
        var time = 0.3
        for _ in 0..<6 {
            let count = 3 + Int(dice.roll() * 3.99)
            for i in 0..<count {
                let value = dice.roll()
                let text = i == 0 ? pick(heads, value) : i == count - 1 ? pick(tails, value) + (marks ? "。" : "") : pick(middles, value)
                let length = max(0.1, ListeningPlan.spokenSeconds(text) * slow * (0.8 + dice.roll() * 0.4))
                let index = talk.said.count
                talk.said.append(token(text, time, time + length))
                if i > 0, joins > 0, dice.roll() < joins, let last = talk.groups.last {
                    talk.groups[talk.groups.count - 1] = last.lowerBound...index
                } else {
                    talk.groups.append(index...index)
                }
                time += length + 0.02
            }
            talk.ends.append(talk.said.count - 1)
            time += 0.6 + dice.roll() * 2
        }
        talk.heard = talk.groups.map { group in
            token(talk.said[group].map(\.text).joined(), talk.said[group.lowerBound].start, talk.said[group.upperBound].end)
        }
        for i in talk.heard.indices.dropLast() {
            let from = talk.said[talk.groups[i].upperBound].end
            let to = talk.said[talk.groups[i + 1].lowerBound].start
            guard to - from > 0.4 else { continue }
            let kind = dice.roll()
            if kind < 0.45 {
                talk.heard[i].end = to
            } else if kind < 0.7 {
                talk.heard[i + 1].start = from
            } else if kind < 0.8 {
                let middle = from + (to - from) * dice.roll()
                talk.heard[i].end = middle
                talk.heard[i + 1].start = middle
            }
        }
        return talk
    }

    /// 間を詰めた動画・見せ場を先に出した動画・1 か所だけ残した動画で、話した言葉がそのまま字幕に残らない切れ端の割合
    private func wrongShare(marks: Bool, joins: Double, slow: Double = 1) -> (share: Double, example: String) {
        var dice = Dice(seed: 11)
        var wrong = 0
        var total = 0
        var example = ""
        for _ in 0..<250 {
            let talk = madeUpTalk(&dice, marks: marks, joins: joins, slow: slow)
            let starts = [0] + talk.ends.dropLast().map { $0 + 1 }
            func sentence(_ k: Int, pad: Double) -> (start: Double, end: Double) {
                let before = k > 0 ? talk.said[talk.ends[k - 1]].end + 0.02 : 0
                let after = k + 1 < starts.count ? talk.said[starts[k + 1]].start - 0.02 : .infinity
                return (start: max(before, talk.said[starts[k]].start - pad), end: min(after, talk.said[talk.ends[k]].end + pad))
            }
            let body = starts.indices.map { sentence($0, pad: 0.12) }
            let k = min(4, Int(dice.roll() * 5))
            let hook = sentence(k, pad: 0.15)
            let lone = sentence(k, pad: [0.12, 0.3, 0.5][min(2, Int(dice.roll() * 3))])
            // 1 か所だけ残した動画では、前後 1.5 秒までしか聞いていない
            let near = zip(talk.groups, talk.heard)
                .filter { talk.said[$0.0.lowerBound].start >= lone.start - 1.5 && talk.said[$0.0.upperBound].end <= lone.end + 1.5 }
                .map { token($0.1.text, max($0.1.start, lone.start - 1.5), min($0.1.end, lone.end + 1.5)) }
            let whole = (start: 0.0, end: 60.0)
            let builds: [(pieces: [(start: Double, end: Double)], heard: [TimedToken])] = [
                (body, talk.heard), ([hook] + body, talk.heard), ([hook, whole], talk.heard), ([lone], near),
            ]
            for (pieces, heard) in builds {
                for (piece, words) in zip(pieces, ListeningPlan.divided(heard, among: pieces)) {
                    let expected = talk.said.filter { ($0.start + $0.end) / 2 >= piece.start && ($0.start + $0.end) / 2 < piece.end }
                        .map(\.text).joined()
                    let shown = words.map(\.text).joined()
                    total += 1
                    if shown != expected {
                        wrong += 1
                        example = "\(expected) → \(shown)"
                    }
                }
            }
        }
        XCTAssertGreaterThan(total, 3_000)
        return (Double(wrong) / Double(max(1, total)), example)
    }

    func testNoWordIsLostOrComesBackInMadeUpTalks() {
        for marks in [true, false] {
            let result = wrongShare(marks: marks, joins: 0)
            XCTAssertLessThanOrEqual(result.share, 0.005, "\(marks ? "印あり" : "印なし") 例: \(result.example)")
        }
    }

    /// いくつかの言葉がひとかたまりで届いても、間を詰めた動画から抜けない(早口の人・ゆっくり話す人でも)
    func testPhrasesAreNotLostInMadeUpTalks() {
        for (marks, slow) in [(true, 1.0), (false, 1.0), (true, 0.75), (true, 1.4)] {
            let result = wrongShare(marks: marks, joins: 0.6, slow: slow)
            print("ひとかたまり", marks ? "印あり" : "印なし", slow, "違う切れ端:", result.share, "例:", result.example)
            XCTAssertLessThanOrEqual(result.share, 0.06, "\(marks ? "印あり" : "印なし") \(slow) 例: \(result.example)")
        }
    }

    /// 間まで伸びたひとかたまりの文は、話している所が残っている切れ端に、まるごと入る
    func testAPhraseStretchedOverAPauseStaysWhole() {
        func texts(_ heard: [TimedToken], _ pieces: [(start: Double, end: Double)]) -> [String] {
            ListeningPlan.divided(heard, among: pieces).map { $0.map(\.text).joined() }
        }
        let sentence = "それで今日は海に行きます。"
        // 話したのは 4〜6 秒。後ろの間まで伸びている
        XCTAssertEqual(texts([token(sentence, 4, 8)], [(start: 3.9, end: 6.3), (start: 7.9, end: 10)]), [sentence, ""])
        // 話したのは 5.9〜8 秒。前の間まで伸びている
        let before = token("楽しかったです。", 1, 4)
        XCTAssertEqual(texts([before, token("それで今日は海に行く", 4, 8)], [(start: 0.9, end: 2.3), (start: 5.7, end: 8.1)]),
                       ["楽しかったです。", "それで今日は海に行く"])
        // 前後の間の両方まで伸びている
        XCTAssertEqual(texts([before, token(sentence, 4, 9)], [(start: 0.9, end: 2.3), (start: 5.4, end: 7.8), (start: 8.9, end: 12)]),
                       ["楽しかったです。", sentence, ""])
        // 切った文は、間まで伸びていても戻ってこない
        XCTAssertEqual(texts([before, token("それで今日は海に行く", 4, 8)], [(start: 0.9, end: 2.3), (start: 8.1, end: 12)]), ["楽しかったです。", ""])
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
