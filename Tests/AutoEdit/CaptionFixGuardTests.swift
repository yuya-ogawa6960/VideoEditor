import XCTest
@testable import VideoEditor

/// AI の直しを使ってよいかの確かめ(CaptionFixGuard)。文はどれも作り話
final class CaptionFixGuardTests: XCTestCase {
    private func keeps(_ original: String, _ candidate: String, _ terms: [String] = [],
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(CaptionFixGuard.keepsMeaning(original: original, candidate: candidate, terms: terms),
                      "使ってよい直し: \(original) → \(candidate)", file: file, line: line)
    }

    private func refuses(_ original: String, _ candidate: String, _ terms: [String] = [],
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(CaptionFixGuard.keepsMeaning(original: original, candidate: candidate, terms: terms),
                       "使わない直し: \(original) → \(candidate)", file: file, line: line)
    }

    // MARK: 数

    func testNumbersMustNotChange() {
        refuses("これで1800円でした", "これで180円でした")
        refuses("1,800円です", "1,300円です")
        refuses("12:30に集合", "30に集合")
        refuses("12時30分に集合", "12時に集合")
        refuses("三百円のアイス", "二百円のアイス")
        refuses("一時に集合", "七時に集合")
        refuses("二人で行きます", "三人で行きます")
        refuses("3.5キロ歩いた", "35キロ歩いた")
        refuses("朝から歩きました", "朝6時から歩きました")
        refuses("we paid three hundred dollars", "we paid two hundred dollars")
        refuses("it takes 15 minutes", "it takes 50 minutes")
    }

    /// 記号だけの違いでも、数の値が変わる直しは使わない
    func testMarksThatArePartOfANumberMustStay() {
        refuses("今日は-5度です", "今日は5度です")
        refuses("気温はマイナス三度", "気温は三度")
        refuses("50%引きです", "50引きです")
        refuses("30パーセント引き", "30円引き")
        refuses("it is minus five today", "it is five today")
        refuses("we got fifty percent off", "we got fifty dollars off")
        keeps("気温はマイナス三度", "気温は-3度。")
        keeps("30パーセント引き", "30%引き。")
        keeps("五パーセントくらい", "5%くらい。")
        keeps("we got fifty percent off", "We got 50% off.")
        // つなぎの「-」は、数の符号ではない
        keeps("3-4人で行く", "3〜4人で行く")
        keeps("twenty-five people", "25 people")
        keeps("10時-18時の営業", "10時〜18時の営業")
        refuses("気温-5度です", "気温5度です")
        // 漢数字 1 文字でも、符号や「パーセント」があれば数
        refuses("成長率はマイナス三パーセント", "成長率は三パーセント")
        refuses("手数料は五パーセントです", "手数料は八パーセントです")
        refuses("手数料は十パーセントです", "手数料は二十パーセントです")
        refuses("今日は氷点下5度です", "今日は5度です")
        refuses("it is negative ten degrees", "it is ten degrees")
        keeps("今日は氷点下五度です", "今日は氷点下5度です。")
        keeps("it is negative ten degrees", "It is -10 degrees.")
        XCTAssertEqual(CaptionFixGuard.numbers(in: "A-5と3-4").arabic, ["5", "3", "4"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "-5度で50%").arabic, ["-5", "50%"])
    }

    func testTheSameNumberWrittenAnotherWay() {
        keeps("千八百円でした", "1800円でした。")
        keeps("1,800円でした", "1800円でした。")
        keeps("１８００円でした", "1800円でした。")
        keeps("2万5千円もした", "25000円もした。")
        keeps("二〇二六年の冬", "2026年の冬")
        keeps("十一時からだって", "11時からだって。")
        keeps("12時30分に集合", "12:30に集合。")
        keeps("3時、3時に行きます", "3時に行きます。")
        keeps("we paid three hundred dollars", "We paid $300.")
        keeps("twenty five people came", "25 people came.")
    }

    func testNumbersInsideWordsAreNotNumbers() {
        keeps("いっしょに行こう", "一緒に行こう。")
        keeps("いちばん好き", "一番好き。")
        keeps("一緒に行こう", "いっしょに行こう")
        keeps("じゅうぶん間に合うね", "十分間に合うね。")
        keeps("ちばのほうへ行きます", "千葉のほうへ行きます。")
    }

    func testReadingNumbers() {
        XCTAssertEqual(CaptionFixGuard.numbers(in: "1億2000万").arabic, ["120000000"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "三千五百二十円").written, ["3520"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "1,2,3").arabic, ["1", "2", "3"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "1.5万人").arabic, ["15000"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "10月20日").arabic, ["10", "20"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "iPhone17").arabic, ["17"])
        XCTAssertEqual(CaptionFixGuard.numbers(in: "one hundred and five").written, ["100", "5"])
        XCTAssertFalse(CaptionFixGuard.numbers(in: "一緒に千葉へ").hasAny)
        XCTAssertTrue(CaptionFixGuard.numbers(in: "一時に").hasAny)
    }

    // MARK: 打ち消し

    func testDenialsMustNotChange() {
        refuses("今日は行かない", "今日は行く")
        refuses("今日は行く", "今日は行かない")
        refuses("行かへんで", "行くで")
        refuses("それは行かんなあ、行かんよ", "それは行くよ")
        refuses("まだ食べてません", "まだ食べてます")
        refuses("予約なしで入れます", "予約ありで入れます")
        refuses("ううん", "うん")
        refuses("ううん、あの店は休みやで", "うん、あの店は休みやで")
        refuses("明日行く。いや、明後日行く", "明日行く。明後日行く")
        refuses("食べずに帰った", "食べて帰った")
        refuses("そんなの知らねえ", "そんなの知ってる")
        refuses("できひんかった", "できた")
        refuses("行かないし、聞かないよ", "行かないし、聞くよ")
        refuses("I don't like it", "I do like it")
        refuses("we never went", "we went")
    }

    func testTheSameDenialStays() {
        keeps("行かない行かないよ", "行かないよ。")
        keeps("いかない", "行かない。")
        keeps("わかんない", "分かんない。")
        keeps("すみません通ります", "通ります。")
        keeps("がんばって食べる", "頑張って食べる。")
        keeps("みんなで泣いてた", "みんなで泣いてた。")
        keeps("ないてる子がいた", "泣いてる子がいた。")
        keeps("お話しします", "お話しします。")
        keeps("皆さんと時間を過ごす", "皆さんと、時間を過ごす。")
        keeps("お母さんとごはん", "お母さんとごはん。")
        // 返事のあとに「、」を足しただけ
        keeps("いやそれは違うよ", "いや、それは違うよ。")
        keeps("いいえまだです", "いいえ、まだです。")
        refuses("いやそれは行かないよ", "いや、それは行くよ")
        keeps("いやいや全然だいじょうぶ", "いやいや、全然大丈夫。")
        refuses("いやいやそれは行かないよ", "いやいや、それは行くよ")
        keeps("I do not know", "I don't know.")
        keeps("i can not see", "I can't see.")
    }

    // MARK: 登録した言葉

    func testRegisteredWordsStay() {
        refuses("今日は喫茶ミナモに来ました", "今日は喫茶店に来ました。", ["喫茶ミナモ"])
        keeps("今日は喫茶ミナモに来ました", "今日は喫茶ミナモに来ました。", ["喫茶ミナモ"])
        keeps("今日は海に来ました", "今日は海に来ました。", ["喫茶ミナモ", ""])
    }

    // MARK: 短い言葉

    func testShortWords() {
        func same(_ a: String, _ b: String, reading: Bool = false) -> Bool {
            CaptionFixGuard.isSameShortText(Array(a), Array(b)) { reading }
        }
        XCTAssertTrue(same("こばは", "こんばんは"))
        XCTAssertTrue(same("ちゃと", "ちゃんと"))
        XCTAssertTrue(same("はい", "はい"))
        XCTAssertTrue(same("いく", "行く", reading: true))
        XCTAssertFalse(same("うん", "はい"))
        XCTAssertFalse(same("海", "空"))
    }

    // MARK: 終わりの印

    func testQuestionStaysAQuestion() {
        XCTAssertEqual(CaptionFixGuard.restoringEnding(original: "ここ入る？", candidate: "ここ入る。"), "ここ入る？")
        XCTAssertEqual(CaptionFixGuard.restoringEnding(original: "待って！", candidate: "待って"), "待って！")
        XCTAssertEqual(CaptionFixGuard.restoringEnding(original: "ここ入る？", candidate: "ここ、入る？"), "ここ、入る？")
        XCTAssertEqual(CaptionFixGuard.restoringEnding(original: "ここに入る", candidate: "ここに入る？"), "ここに入る？")
        XCTAssertEqual(CaptionFixGuard.restoringEnding(original: "えっ！？", candidate: "えっ。"), "えっ！？")
    }
}
