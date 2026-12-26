import XCTest
@testable import VideoEditor

/// 登録した名前の書き方(CaptionTermDictionary・CaptionNames・CaptionReading)。名前はどれも作り話
final class CaptionNamesTests: XCTestCase {
    private func name(_ value: String) -> CaptionTerm { CaptionTerm(from: "", to: value) }

    private func written(_ text: String, _ names: [String], _ pieces: [String]) -> String {
        CaptionNames(names).spelled(text) { _ in pieces }
    }

    func testANameHeardInAnotherKana() {
        XCTAssertEqual(written("みなもに行きます", ["ミナモ"], ["みなも", "に", "行きます"]), "ミナモに行きます")
        XCTAssertEqual(written("みな もに", ["ミナモ"], ["x"]), "みな もに", "単語に分けられないときは変えない")
        XCTAssertEqual(written("ソラノワに着いた。", ["そらのわ"], ["ソラ", "ノワ", "に", "着いた。"]), "そらのわに着いた。")
        // 伸ばす音の書き方が違っても、同じ名前
        XCTAssertEqual(written("ソラノコオヒイ、おいしい", ["そらのこーひー"], ["ソラノ", "コオヒイ、", "おいしい"]), "そらのこーひー、おいしい")
    }

    func testOtherWordsDoNotBecomeTheName() {
        // 漢字で書かれた同じ読みの言葉は、名前のことか分からない
        XCTAssertEqual(written("水面が光ってる", ["ミナモ"], ["水面", "が", "光ってる"]), "水面が光ってる")
        // 名前の前後につながった、別の言葉
        XCTAssertEqual(written("みなもとさんです", ["ミナモ"], ["みなもと", "さん", "です"]), "みなもとさんです")
        // 短い名前は、ふつうの言葉と見分けられない
        XCTAssertEqual(written("ここに行きます", ["ココ"], ["ここ", "に", "行きます"]), "ここに行きます")
        XCTAssertTrue(CaptionNames(["ココ", " ", "👍"]).isEmpty)
    }

    func testSpacesStay() {
        let names = CaptionNames(["ミナモ"])
        XCTAssertEqual(names.spelled("昨日 みなも  で") { [$0] }, "昨日 ミナモ  で")
    }

    func testNamesInTheDictionary() {
        let terms = [CaptionTerm(from: "そらのは", to: "空ノ葉"), name("ミナモ"), name(" ミナモ "), CaptionTerm(from: "えっとね", to: "")]
        XCTAssertEqual(CaptionTermDictionary.names(in: terms), ["空ノ葉", "ミナモ"])
        let added = CaptionTermDictionary.adding(name: " ソラノワ ", to: terms)
        XCTAssertEqual(added.last?.to, "ソラノワ")
        XCTAssertEqual(CaptionTermDictionary.adding(name: "ソラノワ", to: added), added)
        XCTAssertEqual(CaptionTermDictionary.adding(name: "  ", to: added), added)
    }

    func testANameDoesNotReplaceAnything() {
        let cue = SubtitleCue(start: 0, end: 2, text: "今日は晴れです")
        XCTAssertEqual(CaptionTermDictionary.apply(to: [cue], scoped: [name("ソラノワ")]), [cue])
    }

    #if canImport(SwiftUI)
    func testNamesOfEveryScopeAreKept() {
        let merged = CaptionScopes.merge([[name("ミナモ"), CaptionTerm(from: "a", to: "b")],
                                          [name("ミナモ"), name("ソラノワ"), CaptionTerm(from: "a", to: "c")]])
        XCTAssertEqual(merged.map(\.to), ["ミナモ", "b", "ソラノワ"])
    }
    #endif

    // MARK: 読み

    func testReadingOfKana() {
        XCTAssertTrue(CaptionReading.isSame("ミナモ", "みなも"))
        XCTAssertTrue(CaptionReading.isSame("こうえん", "コーエン"))
        XCTAssertTrue(CaptionReading.isSame("おおきい", "おーきー"))
        XCTAssertFalse(CaptionReading.isSame("みなも", "みなと"))
        XCTAssertFalse(CaptionReading.isSame("", ""))
        XCTAssertEqual(CaptionReading.moraCount("きゃっと"), 3)
        XCTAssertFalse(CaptionReading.isKana("水面"))
        XCTAssertFalse(CaptionReading.isKana(""))
    }

    #if canImport(Darwin)
    func testReadingOfKanji() {
        XCTAssertTrue(CaptionReading.isSame("合う", "会う"))
        XCTAssertTrue(CaptionReading.isSame("行く", "いく"))
        XCTAssertFalse(CaptionReading.isSame("行く", "来る"))
        XCTAssertEqual(CaptionReading.key("青空"), CaptionReading.key("あおぞら"))
        XCTAssertNil(CaptionReading.key("123"))
    }

    func testANameInKanjiHeardAsKana() {
        let cue = SubtitleCue(start: 0, end: 3, text: "アオゾラコーヒーに着きました")
        let fixed = CaptionTermDictionary.apply(to: [cue], scoped: [name("青空珈琲")])
        XCTAssertEqual(fixed.first?.text, "青空珈琲に着きました")
        // 3 拍のひらがなは、ふつうの言葉のことが多い
        let quiet = SubtitleCue(start: 0, end: 3, text: "しずかにしてください")
        XCTAssertEqual(CaptionTermDictionary.apply(to: [quiet], scoped: [name("静香")]).first?.text, "しずかにしてください")
    }
    #endif
}
