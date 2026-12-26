import XCTest
@testable import VideoEditor

/// 文を直しても、言葉ごとの時刻が声とずれないか(CaptionWordTiming)。文はどれも作り話
final class CaptionWordTimingTests: XCTestCase {
    private func word(_ text: String, _ start: Double, _ end: Double) -> SubtitleWord {
        SubtitleWord(text: text, start: start, end: end)
    }

    private lazy var spoken = [word("今日", 0, 0.35), word("は", 0.35, 0.5), word("とても", 1.1, 1.6), word("寒い", 1.7, 2.3)]

    private func check(_ words: [SubtitleWord], _ start: Double, _ end: Double, file: StaticString = #filePath, line: UInt = #line) {
        var cursor = start
        for word in words {
            XCTAssertGreaterThanOrEqual(word.start, cursor - 0.000001, "\(words)", file: file, line: line)
            XCTAssertGreaterThan(word.end, word.start, "\(words)", file: file, line: line)
            cursor = word.end
        }
        XCTAssertLessThanOrEqual(cursor, end + 0.000001, "\(words)", file: file, line: line)
    }

    func testAddingMarksKeepsTheTimes() throws {
        let result = try XCTUnwrap(CaptionWordTiming.align(spoken, to: ["今日", "は、", "とても", "寒い。"], start: 0, end: 2.5))
        XCTAssertEqual(result.words.map(\.start), [0, 0.35, 1.1, 1.7])
        XCTAssertEqual(result.words.map(\.end), [0.35, 0.5, 1.6, 2.3])
        XCTAssertEqual(result.kept, 1)
    }

    func testOtherWordBreaksKeepTheTimes() throws {
        let result = try XCTUnwrap(CaptionWordTiming.align(spoken, to: ["今日は", "とても寒", "い"], start: 0, end: 2.5))
        XCTAssertEqual(result.words[0].end, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.words[1].start, 1.1, accuracy: 0.001)
        XCTAssertEqual(result.words[1].end, 2, accuracy: 0.001)
        check(result.words, 0, 2.5)
    }

    func testAChangedWordTakesThePlaceOfTheOldOne() throws {
        let result = try XCTUnwrap(CaptionWordTiming.align(spoken, to: ["今日", "は", "とても", "暑い"], start: 0, end: 2.5))
        XCTAssertEqual(result.words[3].start, 1.7, accuracy: 0.001)
        XCTAssertEqual(result.words[3].end, 2.3, accuracy: 0.001)
        let heard = [word("こばは", 0, 0.9), word("みなさん", 1.2, 1.9)]
        let greeting = try XCTUnwrap(CaptionWordTiming.align(heard, to: ["こんばんは、", "みなさん"], start: 0, end: 2))
        XCTAssertEqual(greeting.words[1].start, 1.2, accuracy: 0.001)
        check(greeting.words, 0, 2)
    }

    func testAnAddedWordGetsAShortTimeOfItsOwn() throws {
        let result = try XCTUnwrap(CaptionWordTiming.align(spoken, to: ["今日", "は", "本当に", "とても", "寒い", "です"], start: 0, end: 2.6))
        XCTAssertEqual(result.words[3].start, 1.1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(result.words[2].end, 1.1 + 0.001)
        check(result.words, 0, 2.6)
        // 間の無い所に足しても、順番は崩れない
        let tight = [word("あ", 0, 0.05), word("い", 0.05, 0.1), word("う", 0.1, 0.15), word("え", 0.15, 0.2)]
        let packed = try XCTUnwrap(CaptionWordTiming.align(tight, to: ["あ", "ん", "い", "ん", "う", "え"], start: 0, end: 0.3))
        check(packed.words, 0, 0.3)
    }

    func testMarksAloneAndEmptyWords() throws {
        let result = try XCTUnwrap(CaptionWordTiming.align(spoken, to: ["「", "今日は", "」", "とても", "寒い"], start: 0, end: 2.5))
        check(result.words, 0, 2.5)
        XCTAssertNil(CaptionWordTiming.align(spoken, to: ["…"], start: 0, end: 2.5))
        XCTAssertNil(CaptionWordTiming.align([], to: ["今日"], start: 0, end: 2.5))
    }

    func testAnotherSentenceIsNotAligned() {
        XCTAssertNil(CaptionWordTiming.align(spoken, to: ["さようなら", "またね"], start: 0, end: 2.5))
    }

    // MARK: 字幕の直し

    private func spokenCue() -> SubtitleCue {
        var cue = SubtitleCue(start: 0, end: 2.5, text: "今日はとても寒い")
        cue.words = spoken
        cue.cutTimed = CutCaption.measured(spoken)
        return cue
    }

    func testACorrectedCaptionKeepsItsSpokenTimes() {
        let cue = spokenCue()
        XCTAssertTrue(cue.cutTimed)
        let fixed = SubtitlePolisher.retexted(cue, newText: "今日は、とても寒い。", language: .japanese)
        XCTAssertTrue(fixed.cutTimed, "動画を切ったときに、切った言葉だけを外せる")
        XCTAssertEqual(fixed.words.map(\.text).joined(), "今日は、とても寒い。")
        XCTAssertEqual(fixed.words.first?.start ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(fixed.words.last?.end ?? -1, 2.3, accuracy: 0.001)
        check(fixed.words, 0, 2.5)
    }

    func testEstimatedTimesStayEstimated() {
        var cue = SubtitleCue(start: 0, end: 2.4, text: "今日はとても寒い")
        // 文字数で割り振った時刻(1 文字 0.3 秒)
        cue.words = [word("今日", 0, 0.6), word("は", 0.6, 0.9), word("とても", 0.9, 1.8), word("寒い", 1.8, 2.4)]
        XCTAssertFalse(CutCaption.measured(cue.words))
        let fixed = SubtitlePolisher.retexted(cue, newText: "今日は、とても寒い。", language: .japanese)
        XCTAssertFalse(fixed.cutTimed)
    }

    func testAReplacedWordKeepsTheOtherTimes() {
        let cue = spokenCue()
        let fixed = CaptionTermDictionary.apply(to: [cue], scoped: [CaptionTerm(from: "寒い", to: "さむい")])
        XCTAssertEqual(fixed.first?.text, "今日はとてもさむい")
        XCTAssertEqual(fixed.first?.words.first?.end ?? 0, 0.35, accuracy: 0.16)
        XCTAssertEqual(fixed.first?.words.last?.end ?? 0, 2.3, accuracy: 0.001)
        XCTAssertEqual(fixed.first?.cutTimed, true)
    }

    func testCuttingACorrectedCaptionRemovesOnlyTheCutWords() throws {
        let cue = SubtitlePolisher.retexted(spokenCue(), newText: "今日は、とても寒い。", language: .japanese)
        // 1.0〜1.65 秒(「とても」)を切った
        func map(_ time: Double) -> Double { time <= 1 ? time : max(1, time - 0.65) }
        var mapped = cue
        mapped.end = map(cue.end)
        mapped.words = cue.words.compactMap { word in
            let moved = SubtitleWord(text: word.text, start: map(word.start), end: map(word.end))
            return moved.end - moved.start > 0.000001 ? moved : nil
        }
        let result = try XCTUnwrap(CutCaption.apply(cue, mapped: mapped, map: map))
        XCTAssertEqual(result.text, "今日は、寒い。")
        XCTAssertFalse(result.cutReview)
    }
}
