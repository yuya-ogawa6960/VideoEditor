import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class EditorPartDTests: XCTestCase {

    private func sample() -> SubtitleCue {
        var c = SubtitleCue(start: 0, end: 4, text: "昨日は東京に行きました", translatedText: "Tokyo")
        c.words = [
                .init(text: "昨日は", start: 0, end: 0.8),
                .init(text: "東京に", start: 1, end: 2),
                .init(text: "行きました", start: 2.2, end: 4)
        ]
        c.cutTimed = CutCaption.measured(c.words)
        return c
    }

    func testCutWords() throws {
        let p = EditorProject()
        p.subtitles = [sample()]
        p.removeTimelineRange(from: 1, to: 2)
        let c = try XCTUnwrap(p.subtitles.first)
        XCTAssertEqual(c.text, "昨日は行きました")
        XCTAssertNil(c.translatedText)
        XCTAssertEqual(c.words.count, 2)
        XCTAssertEqual(c.words[1].start, 1.2, accuracy: 0.001)
        XCTAssertFalse(c.cutReview)
    }

    func testCutInPauseAndCompleteRemoval() throws {
        let p = EditorProject()
        p.subtitles = [sample()]
        p.removeTimelineRange(from: 0.8, to: 1)
        let c = try XCTUnwrap(p.subtitles.first)
        XCTAssertEqual(c.text, sample().text)
        XCTAssertEqual(c.translatedText, "Tokyo")
        XCTAssertTrue(c.cutTimed)
        p.removeTimelineRange(from: 0, to: 4)
        XCTAssertTrue(p.subtitles.isEmpty)
    }

    func testProtectCorrections() throws {
        var manual = sample()
        manual.text = "昨日は大阪に行きました"
        manual.issueDismissed = true
        var old = sample()
        old.cutTimed = false
        for cue in [manual, old, sample()] {
            let p = EditorProject()
            p.subtitles = [cue]
            p.removeTimelineRange(from: cue.cutTimed ? 1.2 : 1, to: 2)
            let c = try XCTUnwrap(p.subtitles.first)
            XCTAssertEqual(c.text, cue.text)
            XCTAssertEqual(c.translatedText, cue.translatedText)
            XCTAssertEqual(CaptionIssueCheck.issue(for: c, previous: nil), .afterCut)
        }
        XCTAssertFalse(CutCaption.measured([
                        .init(text: "A", start: 0, end: 1), .init(text: "BB", start: 1, end: 3)
                ]))
    }

    func testDelivery() throws {
        var b = SponsorBrief()
        b.mustSay = ["ABC"]
        let data = try JSONEncoder().encode(b)
        XCTAssertEqual(try JSONDecoder().decode(SponsorBrief.self, from: data).mode("ABC"), .either)
        let p = EditorProject()
        let url = URL(fileURLWithPath: "/tmp/a.mov")
        p.clips = [Clip(url: url, duration: 10, naturalSize: CGSize(width: 720, height: 1280),
                preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: "a")]
        p.subtitles = [SubtitleCue(start: 0, end: 2, text: "ABC", translatedText: "XYZ")]
        func status() -> SponsorCheckItem.Status? {
            SponsorCheck.run(b, snapshot: p.snapshot()).first { $0.kind == .mustSay }?.status
        }
        p.canvas.burnInSubtitles = true
        p.subtitleStyle.displayMode = .original
        XCTAssertEqual(status(), .pass)
        b.delivery = ["ABC": .voice]
        XCTAssertEqual(status(), .unknown)
        b.delivery = ["ABC": .screen]
        p.canvas.burnInSubtitles = false
        XCTAssertEqual(status(), .unknown)
        p.canvas.burnInSubtitles = true
        var style = p.subtitleStyle
        style.displayMode = .translated
        p.subtitles[0].individualStyle = style
        p.subtitles[0].ownsDisplayMode = true
        XCTAssertEqual(status(), .unknown)
        b.mustSay = ["XYZ"]
        b.delivery = ["XYZ": .screen]
        XCTAssertEqual(status(), .pass)
        p.canvas.burnInSubtitles = false
        XCTAssertEqual(status(), .unknown)
        p.textClips = [TextClip(text: "XYZ", start: 0)]
        XCTAssertEqual(status(), .pass)
        XCTAssertEqual(try JSONDecoder().decode(SponsorBrief.self, from: JSONEncoder().encode(b)), b)
    }

    func testQuestionAndCutBudget() {
        XCTAssertFalse(EditBudget.allows(nil, question: 20, cut: 100))
        XCTAssertFalse(EditBudget.allows(119, question: 20, cut: 100))
        XCTAssertTrue(EditBudget.allows(120, question: 20, cut: 100))
        XCTAssertTrue(EditBudget.allows(100, question: 0, cut: 100))
        XCTAssertFalse(EditBudget.allows(99, question: 0, cut: 100))
    }
}
