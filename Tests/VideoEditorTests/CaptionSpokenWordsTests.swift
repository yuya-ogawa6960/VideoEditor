import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import VideoEditor

/// 話した言葉が字幕から消えないか(SubtitleSegmenter と SpokenWordRules)。文はどれも作り話
final class CaptionSpokenWordsTests: XCTestCase {
    /// 「|」で区切った言葉を、1 文字 0.12 秒・言葉の間 0.02 秒で並べる。「_0.8_」は 0.8 秒の間
    private func tokens(_ script: String, separator: Character = "|", from start: Double = 0) -> [TimedToken] {
        var time = start
        var result: [TimedToken] = []
        for piece in script.split(separator: separator).map(String.init) {
            if piece.hasPrefix("_"), piece.hasSuffix("_"), let pause = Double(piece.dropFirst().dropLast()) {
                time += pause
                continue
            }
            let length = 0.12 * Double(max(1, piece.count))
            result.append(TimedToken(text: piece, start: time, end: time + length))
            time += length + 0.02
        }
        return result
    }

    private func captions(_ script: String, _ language: TranscriptionLanguage = .japanese) -> [String] {
        SubtitleSegmenter(language: language).segment(tokens(script)).map(\.text)
    }

    private func check(_ script: String, _ expected: [String], _ language: TranscriptionLanguage = .japanese,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(captions(script, language), expected, script, file: file, line: line)
    }

    // MARK: 指し示す言葉

    func testWordsThatPointAtSomethingStay() {
        check("あの|店|は|休み|やで", ["あの店は休みやで"])
        check("この|道|を|まっすぐ|行きます", ["この道をまっすぐ行きます"])
        check("駅|の|あの|日|は|暑かった", ["駅のあの日は暑かった"])
        check("ええ|天気|や|な", ["ええ天気やな"])
        check("なんか|食べる？", ["なんか食べる？"])
        check("まあ|いい|か", ["まあいいか"])
    }

    func testHesitationsAreStillRemoved() {
        check("あの、|えっと、|明日|行きます", ["明日行きます"])
        check("えー|_0.4_|今日|は|海|に|来ました", ["今日は海に来ました"])
        check("うーん|_0.5_|どっち|が|いい|かな", ["どっちがいいかな"])
        check("あの|今日|は|雨|です", ["今日は雨です"])
    }

    func testPartsOfOtherWordsStay() {
        check("これ|から|行く|ん|です", ["これから行くんです"])
        check("ここ|に|にんじん|を|入れます", ["ここににんじんを入れます"])
        check("パ|パ|が|来た|よ", ["パパが来たよ"])
        check("た|た|く|音|が|する", ["たたく音がする"])
    }

    // MARK: 返事と驚きの声

    func testAnswersToAQuestionStay() {
        check("ここ|入る？|_0.6_|ううん", ["ここ入る？", "ううん"])
        check("ここ|入る？|_0.6_|うん、|入る", ["ここ入る？", "うん、入る"])
        check("準備|できました|か|_0.8_|はい", ["準備できましたか", "はい"])
    }

    /// 「そうです」「ええよ」のように、続く言葉と 1 つの言い方になる返事の中に「、」を入れない
    func testAnswersThatRunOnAreNotDivided() {
        check("これ|で|いい|ですか？|_0.6_|そう|です", ["これでいいですか？", "そうです"])
        check("これ|で|いい|ですか？|_0.6_|そう|なん|です|よ", ["これでいいですか？", "そうなんですよ"])
        check("これ|で|いい|ですか？|_0.6_|ええ|よ", ["これでいいですか？", "ええよ"])
        check("ここ|入る？|_0.6_|いや|だ", ["ここ入る？", "いやだ"])
        // 続けて言った短い言葉・ごく短い問いかけは、これまでどおりつなぐ
        check("これ|何？|_0.1_|ねえ", ["これ何？ねえ"])
        check("何？|_0.4_|ねえ", ["何？ねえ"])
        check("これ|何？|_0.6_|いやだ", ["これ何？", "いやだ"])
        XCTAssertTrue(SpokenWordRules.takesMark("うん", next: "じゃあ", gap: 0))
        XCTAssertTrue(SpokenWordRules.takesMark("いいえ", next: "違い", gap: 0))
        XCTAssertTrue(SpokenWordRules.takesMark("いや", next: "今日", gap: 0.5))
        XCTAssertFalse(SpokenWordRules.takesMark("いや", next: "今日", gap: 0.1))
        XCTAssertFalse(SpokenWordRules.takesMark("そう", next: "思います", gap: 0.5))
        XCTAssertFalse(SpokenWordRules.takesMark("はい", next: "って", gap: 0))
    }

    /// 間をおいた短い返事は、次の文とつながらない(「いやでもおいしそう」になったり、返事ごと消えたりしない)
    func testAShortAnswerIsNotJoinedToTheNextSentence() {
        for (answer, rest) in [("いや", "でも|おいしそう"), ("そう", "じゃあ|行こう"), ("いや", "いっぱい|食べた"), ("そう", "なんで|かな")] {
            let shown = captions("これ|食べる？|_0.8_|\(answer)|_1.0_|\(rest)")
            XCTAssertEqual(shown.count, 3, "\(shown)")
            XCTAssertEqual(shown.dropFirst().first?.trimmingCharacters(in: .punctuationCharacters), answer, "\(shown)")
        }
        XCTAssertTrue(captions("一人|で|作った|ん|ですか？|_0.6_|ええ|_0.6_|なるほど").joined().contains("ええ"))
        // 間があっても 1 つの言い方
        check("これ|食べる？|_0.6_|そう|_0.35_|だね", ["これ食べる？", "そうだね"])
        check("これ|食べる？|_0.6_|そう|する", ["これ食べる？", "そうする"])
        XCTAssertFalse(SpokenWordRules.takesMark("そう", next: "なんです", gap: 0.5))
        XCTAssertFalse(SpokenWordRules.takesMark("いや", next: "だ", gap: 0.5))
        XCTAssertTrue(SpokenWordRules.takesMark("いや", next: "だって", gap: 0.5))
        XCTAssertTrue(SpokenWordRules.takesMark("ええ", next: "いい", gap: 0.5))
    }

    /// 問いかけと返事の間で動画を切っても、返事は残る(切れ端ごとに字幕を作るので、前の切れ端の終わりを渡している)
    func testAnAnswerAfterACutStays() {
        var second = SubtitleSegmenter(language: .japanese)
        XCTAssertEqual(second.segment(tokens("ううん", from: 2)).map(\.text), [])
        second.earlier = (text: "ここ入る？", end: 1.6)
        XCTAssertEqual(second.segment(tokens("ううん", from: 2)).map(\.text), ["ううん"])
        XCTAssertEqual(second.segment(tokens("うん|じゃあ|行こう", from: 2)).map(\.text).joined(), "うん、じゃあ行こう")
        // 問いかけでない・ずっと前・時間が戻っているときは、これまでと同じ
        for earlier in [(text: "着きました。", end: 1.6), (text: "ここ入る？", end: -9), (text: "ここ入る？", end: 30)] {
            second.earlier = earlier
            XCTAssertEqual(second.segment(tokens("うん", from: 2)).map(\.text), [], "\(earlier)")
        }
    }

    func testListeningNoisesAreStillRemoved() {
        check("今日|は|雨|です。|_0.9_|うん|_1.2_|明日|は|晴れます。", ["今日は雨です。", "明日は晴れます。"])
        check("今日|は|雨|です。|_0.9_|へえ|_1.2_|明日|は|晴れます。", ["今日は雨です。", "明日は晴れます。"])
    }

    func testCriesOfSurpriseStay() {
        check("これ|全部|手作り|です。|_0.9_|へえ！", ["これ全部手作りです。", "へえ！"])
    }

    // MARK: 繰り返し

    func testWordsSaidTwiceOnPurposeStay() {
        XCTAssertEqual(captions("待って！|待って！|置いて|行かないで").joined(), "待って！待って！置いて行かないで")
        XCTAssertEqual(captions("早く|早く|始まる|よ").joined(), "早く早く始まるよ")
        XCTAssertEqual(captions("もっと|もっと|近く|で|見たい").joined(), "もっともっと近くで見たい")
        XCTAssertEqual(captions("it|was|very|very|good", .english).joined(separator: " "), "it was very very good")
        XCTAssertEqual(captions("it|rained,|so,|some|people|left", .english).joined(separator: " "), "it rained, so, some people left")
    }

    func testStumblesAreStillRemoved() {
        XCTAssertEqual(captions("わ、|わたし|は|元気|です").joined(), "わたしは元気です")
        XCTAssertEqual(captions("今日|_0.2_|今日|は|雨|です").joined(), "今日は雨です")
        XCTAssertEqual(captions("I|I|think|so", .english).joined(separator: " "), "I think so")
        XCTAssertEqual(captions("I,|I|think|so", .english).joined(separator: " "), "I think so")
        XCTAssertEqual(captions("we|went|to|the,|the|shop", .english).joined(separator: " "), "we went to the shop")
        // わざと繰り返した言葉と、文法どおりの「had had」は残す
        XCTAssertEqual(captions("an|old,|old|house", .english).joined(separator: " "), "an old, old house")
        XCTAssertEqual(captions("she|had|had|lunch", .english).joined(separator: " "), "she had had lunch")
    }

    /// 前の文の終わりの言葉と、次の文の頭の言葉が同じだけのもの
    func testTheEndOfAClauseIsNotAStumble() {
        for text in ["I|got|it,|it|works", "look|at|that,|that|is|huge", "thank|you,|you|guys|are|great", "I|got|it,|it's|great",
                     "we'll|try|plan|B,|but|later", "I'd|love|to,|to|be|honest"] {
            XCTAssertEqual(captions(text, .english).joined(separator: " "), text.replacingOccurrences(of: "|", with: " "))
        }
        XCTAssertEqual(captions("we,|we're|late", .english).joined(separator: " "), "we're late")
        XCTAssertEqual(captions("it's,|it's|fine", .english).joined(separator: " "), "it's fine")
    }

    // MARK: 間と長さ

    func testASentenceIsNotStretchedAcrossALongPause() {
        // 1.6 秒の間なら同じ文、3 秒の間なら別の字幕
        check("今日|の|東京|は|_1.6_|とても|暑い|です", ["今日の東京はとても暑いです"])
        check("今日|の|東京|は|_3_|とても|暑い|です", ["今日の東京は", "とても暑いです"])
        let cues = SubtitleSegmenter(language: .japanese).segment(tokens("今日|の|東京|は|_3_|とても|暑い|です"))
        XCTAssertGreaterThan(cues.last?.start ?? 0, 3, "後ろの言葉が、話すより前に出ない")
    }

    /// 長い文を分けるとき、助詞や語尾から始まる字幕を作らない
    func testALongSentenceIsNotDividedBeforeAParticle() {
        let made = captions("昨日|は|友達|と|駅|の|近く|に|新しく|できた|カフェ|に|行って|コーヒー|と|ケーキ|を|ゆっくり|食べて|きました")
        XCTAssertGreaterThan(made.count, 1)
        XCTAssertEqual(made.joined(), "昨日は友達と駅の近くに新しくできたカフェに行ってコーヒーとケーキをゆっくり食べてきました")
        for text in made {
            XCTAssertLessThanOrEqual(text.count, SubtitleSegmenter.characterLimit(.japanese), text)
            XCTAssertFalse(["は", "と", "の", "に", "を", "た", "が"].contains(String(text.prefix(1))), text)
        }
    }

    #if canImport(UIKit)
    /// 2 行に分けるときも、「でき／た」のように言葉の途中では分けない
    func testLinesAreNotBrokenInsideAWord() {
        let text = "今日は友達と新しくできたカフェに行ってきました"
        let tiers = SubtitleRenderer.lineBreakCandidates(Array(text), text: text, japanese: true)
        let good = Set(tiers.prefix(3).flatMap { $0 })
        XCTAssertFalse(good.contains(11), "でき／た: \(tiers)")
        XCTAssertTrue(good.contains(12), "できた／カフェ: \(tiers)")
        XCTAssertFalse(good.contains(15), "カフェ／に: \(tiers)")
        XCTAssertTrue(good.contains(16), "カフェに／行って: \(tiers)")
        XCTAssertFalse(good.contains(19), "行って／きました: \(tiers)")
        // 読点の後ろは、助詞と同じ字でも分けてよい
        let other = "そうだね、でももう行こう"
        XCTAssertTrue(SubtitleRenderer.lineBreakCandidates(Array(other), text: other, japanese: true)[0].contains(5))
        let shop = "私はこのお店が好き"
        let places = SubtitleRenderer.lineBreakCandidates(Array(shop), text: shop, japanese: true)
        XCTAssertFalse(Set(places.prefix(3).flatMap { $0 }).contains(4), "この／お店: \(places)")
    }

    /// 実際に 2 行に分けた結果
    func testTwoLinesReadNaturally() {
        let font = UIFont.systemFont(ofSize: 40)
        for (text, width) in [("今日は友達と新しくできたカフェに行ってきました", 14), ("このお店の一番人気のメニューを食べてみました", 13),
                              ("明日は朝から海に行きたいと思っています", 12), ("そこで買ったお土産を家族にあげました", 11)] {
            let lines = SubtitleRenderer.brokenLines(text, font: font, maxWidth: CGFloat(width) * 40 + 4)
            XCTAssertEqual(lines.joined(), text)
            XCTAssertEqual(lines.count, 2, "\(lines)")
            guard let second = lines.last else { continue }
            for start in ["た", "に", "を", "ま", "て", "は", "と", "が", "み", "き", "い", "た"] where second.hasPrefix(start) {
                XCTFail("言葉の途中で改行した: \(lines)")
            }
        }
    }
    #endif

    func testMeasuredTimesAreMarked() {
        let cues = SubtitleSegmenter(language: .japanese).segment([
            TimedToken(text: "今日", start: 0.1, end: 0.42), TimedToken(text: "は", start: 0.42, end: 0.55),
            TimedToken(text: "とても", start: 0.9, end: 1.5), TimedToken(text: "寒い", start: 1.52, end: 2.2),
        ])
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.cutTimed, true)
    }
}
