import XCTest
import SwiftUI
@testable import VideoEditor

final class IndividualSubtitleStyleTests: XCTestCase {
    private func makeCue() -> SubtitleCue {
        SubtitleCue(start: 1, end: 5,
            text: "今日は良い天気です",
            translatedText: "It is sunny today")
    }

    private func makeStyle() -> SubtitleStyle {
        var style = SubtitleStyle()
        style.color = .yellow
        style.sizeRatio = 0.075
        style.hasBackground = true
        style.position = .top
        style.template = .outlineBig
        style.fontName = "HiraginoSans-W6"
        style.highlightColorHex = "#FF3300"
        style.offsetX = 0.05
        style.offsetY = -0.08
        return style
    }

    private func version(_ data: Data) throws -> Int {
        let object = try JSONSerialization.jsonObject(with: data)
        let dictionary = try XCTUnwrap(object as? [String: Any])
        return try XCTUnwrap(dictionary["version"] as? Int)
    }

    func testGlobalStyleIsDefault() {
        let cue = makeCue()
        XCTAssertEqual(cue.resolvedStyle(makeStyle()), makeStyle())
    }

    func testIndividualStyleSurvivesGlobalChange() {
        var cue = makeCue()
        let local = makeStyle()
        var global = SubtitleStyle.starter
        cue.applyIndividualStyle(local, global: global)

        global.color = .cyan
        global.sizeRatio = 0.03
        global.position = .bottom
        global.hasBackground = false

        let actual = cue.resolvedStyle(global)
        XCTAssertEqual(actual.color, .yellow)
        XCTAssertEqual(actual.position, .top)
        XCTAssertTrue(actual.hasBackground)
        XCTAssertEqual(actual.sizeRatio, 0.075, accuracy: 0.000001)
    }

    func testTranslationFollowsGlobalUnlessExplicitlyChanged() {
        var cue = makeCue()
        var global = SubtitleStyle.starter
        cue.applyIndividualStyle(makeStyle(), global: global)

        global.displayMode = .both
        XCTAssertEqual(cue.resolvedStyle(global).displayMode, .both)
        XCTAssertEqual(cue.displayLines(mode: cue.resolvedStyle(global).displayMode).count, 2)

        cue.setIndividualDisplayMode(true, global: global)
        var local = cue.resolvedStyle(global)
        local.displayMode = .translated
        cue.applyIndividualStyle(local, global: global)
        global.displayMode = .original

        XCTAssertEqual(cue.resolvedStyle(global).displayMode, .translated)
        XCTAssertEqual(cue.displayLines(mode: cue.resolvedStyle(global).displayMode),
            ["It is sunny today"])

        cue.setIndividualDisplayMode(false, global: global)
        XCTAssertEqual(cue.resolvedStyle(global).displayMode, .original)
        XCTAssertEqual(cue.resolvedStyle(global).color, .yellow)
    }

    func testResetRemovesOnlyIndividualAppearance() {
        var cue = makeCue()
        let original = cue
        cue.individualStyle = makeStyle()
        cue.ownsDisplayMode = true
        cue.placement = NormalizedPoint(x: 0.3, y: 0.4)
        cue.resetIndividualAppearance()

        XCTAssertNil(cue.individualStyle)
        XCTAssertNil(cue.placement)
        XCTAssertFalse(cue.ownsDisplayMode)
        XCTAssertEqual(cue.id, original.id)
        XCTAssertEqual(cue.text, original.text)
        XCTAssertEqual(cue.translatedText, original.translatedText)
        XCTAssertEqual(cue.start, original.start)
        XCTAssertEqual(cue.end, original.end)
    }

    func testSplitPreservesBothStylesAndTranslation() throws {
        var cue = makeCue()
        cue.individualStyle = makeStyle()
        cue.ownsDisplayMode = true
        cue.placement = NormalizedPoint(x: 0.5, y: 0.25)

        let parts = try XCTUnwrap(CaptionSplit.split(cue, at: 3, time: 2.5))
        XCTAssertEqual(parts.head.id, cue.id)
        XCTAssertNotEqual(parts.tail.id, cue.id)

        for part in [parts.head, parts.tail] {
            XCTAssertEqual(part.individualStyle, cue.individualStyle)
            XCTAssertEqual(part.placement, cue.placement)
            XCTAssertTrue(part.ownsDisplayMode)
            XCTAssertNotNil(part.translatedText)
        }
    }

    func testMergedStylePrefersFirstSpecifiedAppearance() {
        var first = makeCue()
        var second = makeCue()
        second.individualStyle = makeStyle()
        second.ownsDisplayMode = true

        first.inheritMergedAppearance(from: second)
        XCTAssertEqual(first.individualStyle, second.individualStyle)
        XCTAssertTrue(first.ownsDisplayMode)

        var other = makeStyle()
        other.color = .cyan
        second.individualStyle = other
        first.inheritMergedAppearance(from: second)
        XCTAssertEqual(first.individualStyle?.color, .yellow)
    }

    func testDuplicateIsIndependent() {
        var original = makeCue()
        original.individualStyle = makeStyle()
        var copy = original
        copy.id = UUID()
        copy.individualStyle?.color = .cyan
        XCTAssertEqual(original.individualStyle?.color, .yellow)
        XCTAssertEqual(copy.individualStyle?.color, .cyan)
    }

    func testIndividualKaraokeCreatesWordTiming() {
        var cue = makeCue()
        var style = makeStyle()
        style.template = .karaoke
        XCTAssertTrue(cue.words.isEmpty)
        cue.applyIndividualStyle(style, global: .starter)
        XCTAssertFalse(cue.words.isEmpty)
    }

}
