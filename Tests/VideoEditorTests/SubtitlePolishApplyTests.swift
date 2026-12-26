import XCTest
@testable import VideoEditor

/// AI 仕上げの返事を字幕に入れるところ(SubtitlePolishApply)。文はどれも作り話
final class SubtitlePolishApplyTests: XCTestCase {
    private func cue(_ text: String, _ start: Double = 0, _ end: Double = 3) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    private func fixed(_ original: String, _ reply: String, terms: [String] = [],
                       language: TranscriptionLanguage = .japanese) -> [String] {
        SubtitlePolisher.apply([0: reply], to: [cue(original)], language: language, terms: terms).map(\.text)
    }

    // MARK: 直しを使うか

    func testUsualCorrectionsAreUsed() {
        XCTAssertEqual(fixed("こばは", "こんばんは。"), ["こんばんは。"])
        XCTAssertEqual(fixed("ちゃと食べました", "ちゃんと食べました。"), ["ちゃんと食べました。"])
        XCTAssertEqual(fixed("今日は天気がいいですね", "今日は、天気がいいですね。"), ["今日は、天気がいいですね。"])
        XCTAssertEqual(fixed("we went to the park", "We went to the park.", language: .english), ["We went to the park."])
    }

    func testCorrectionsThatChangeTheMeaningAreNotUsed() {
        XCTAssertEqual(fixed("これで1800円でした", "これで180円でした。"), ["これで1800円でした"])
        XCTAssertEqual(fixed("明日は行かんと思う", "明日は行くと思う。"), ["明日は行かんと思う"])
        XCTAssertEqual(fixed("それは食べない", "それは食べる。"), ["それは食べない"])
        XCTAssertEqual(fixed("うん", "はい。"), ["うん"])
        XCTAssertEqual(fixed("I don't like it", "I like it.", language: .english), ["I don't like it"])
    }

    /// 記号を外しただけの直しで、数の値が変わることがある
    func testMarksInsideNumbersStay() {
        XCTAssertEqual(fixed("3.5キロ歩いた", "35キロ歩いた。"), ["3.5キロ歩いた"])
        XCTAssertEqual(fixed("12:30に集合", "1230に集合。"), ["12:30に集合"])
        XCTAssertEqual(fixed("今日は-5度です", "今日は5度です。"), ["今日は-5度です"])
        XCTAssertEqual(fixed("1,800円でした", "1800円でした。"), ["1800円でした。"])
    }

    /// 問いかけと返事を、1 つの文につながない
    func testAQuestionIsNotJoinedToItsAnswer() {
        let result = SubtitlePolisher.apply([0: "ここ入る" + SubtitlePolisher.continuationMarker, 1: "うん、入る。"],
                                            to: [cue("ここ入る？", 0, 1), cue("うん入る", 1.2, 2.2)], language: .japanese)
        XCTAssertEqual(result.map(\.text), ["ここ入る？", "うん、入る。"])
    }

    func testAnEmptyReplyDoesNotRemoveACaption() {
        XCTAssertEqual(fixed("ううん", ""), ["ううん"])
        XCTAssertEqual(fixed("うん", " \n "), ["うん"])
    }

    func testRegisteredNamesStay() {
        XCTAssertEqual(fixed("ミナモに行きます", "水面に行きます。", terms: ["ミナモ"]), ["ミナモに行きます"])
        XCTAssertEqual(fixed("ミナモに行きます", "ミナモに行きます。", terms: ["ミナモ"]), ["ミナモに行きます。"])
    }

    func testAQuestionStaysAQuestion() {
        XCTAssertEqual(fixed("ここ入る？", "ここ、入る。"), ["ここ、入る？"])
        XCTAssertEqual(fixed("やばい！", "やばい。"), ["やばい！"])
        XCTAssertEqual(fixed("ここ入る", "ここ、入る？"), ["ここ、入る？"])
    }

    #if canImport(Darwin)
    func testTheSameReadingInKanjiIsUsed() {
        XCTAssertEqual(fixed("いく", "行く。"), ["行く。"])
        XCTAssertEqual(fixed("合う", "会う。"), ["会う。"])
    }
    #endif

    // MARK: 番号と改行

    func testATimeAtTheHeadIsNotTheNumberOfTheLine() {
        var cues = (0..<13).map { cue("話の\($0)番目です", Double($0) * 4, Double($0) * 4 + 3) }
        cues[12].text = "12:30に集合"
        let result = SubtitlePolisher.apply([12: "12:30に集合。", 3: "3: 話の3番目です。"], to: cues, language: .japanese)
        XCTAssertEqual(result[12].text, "12:30に集合。")
        XCTAssertEqual(result[3].text, "話の3番目です。")
        XCTAssertEqual(SubtitlePolisher.stripLeadingIndex("5:10に出発", index: 5, original: "五時十分に出発"), "5:10に出発")
        XCTAssertEqual(SubtitlePolisher.stripLeadingIndex("5: こんにちは", index: 5, original: "こんにちは"), "こんにちは")
    }

    func testALineBreakDoesNotSplitAShortCaption() {
        XCTAssertEqual(fixed("今日は海に行ってきました", "今日は\n海に行ってきました。"), ["今日は海に行ってきました。"])
    }

    func testALongCaptionIsSplitWhereTheWordsWereSpoken() throws {
        let head = "昨日は朝からずっと雨が降っていたので"
        let tail = "家で映画を三本も続けて見ていました"
        var long = cue(head + tail, 0, 6)
        // 前半を 4 秒かけて、後半を 2 秒で話した
        long.words = [SubtitleWord(text: "昨日は朝からずっと", start: 0, end: 2.6),
                      SubtitleWord(text: "雨が降っていたので", start: 2.6, end: 4),
                      SubtitleWord(text: "家で映画を三本も", start: 4.2, end: 5),
                      SubtitleWord(text: "続けて見ていました", start: 5, end: 5.9)]
        let result = SubtitlePolisher.apply([0: head + "、\n" + tail + "。"], to: [long], language: .japanese)
        XCTAssertEqual(result.count, 2)
        let second = try XCTUnwrap(result.last)
        XCTAssertEqual(second.start, 4.2, accuracy: 0.25)
        XCTAssertTrue(second.words.allSatisfy { $0.start >= second.start - 0.001 && $0.end <= second.end + 0.001 })
    }

    func testTwoAnswersForOneLineAreNotUsed() throws {
        let reply = #"{"items":[{"i":14,"t":"一つ目です。"},{"i":15,"t":"二つ目です。"},{"i":15,"t":"三つ目です。"},{"i":17,"t":"四つ目です。"}]}"#
        let items = try XCTUnwrap(SubtitlePolisher.parseItems(reply))
        XCTAssertEqual(items[14], "一つ目です。")
        XCTAssertNil(items[15])
        XCTAssertEqual(items[17], "四つ目です。")
    }

    // MARK: 分かれた文をつなぐ

    func testASentenceSplitByAPauseIsStillJoined() {
        let cues = [cue("今日の東京は", 0, 1.5), cue("とても暑いです", 2, 3.5)]
        let result = SubtitlePolisher.apply([0: "今日の東京は", 1: "とても暑いです。"], to: cues, language: .japanese)
        XCTAssertEqual(result.map(\.text), ["今日の東京はとても暑いです。"])
        XCTAssertEqual(result.first?.end, 3.5)
    }
}
