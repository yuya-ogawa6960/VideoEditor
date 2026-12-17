import XCTest
@testable import VideoEditor

final class CaptionSourceCoverageTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/speech.mov")

    private func cue(_ start: Double, _ end: Double,
        _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    func testFrameTolerance() {
        var c = CaptionSourceCoverage(frameRate: 30)
        _ = c.take(url: url, source: 1..<4, timelineStart: 0.984)
        XCTAssertTrue(c.take(url: url, source: 1..<4, timelineStart: 0.982).isEmpty)
        XCTAssertTrue(c.take(url: url, source: 1..<4, timelineStart: 0.984 + 1.0/30).isEmpty)
        XCTAssertEqual(c.take(url: url, source: 1..<4, timelineStart: 1.025), [1..<4])
        var d = CaptionSourceCoverage(frameRate: 60)
        _ = d.take(url: url, source: 0..<4, timelineStart: 0)
        XCTAssertEqual(d.take(url: url, source: 0..<4, timelineStart: 0.02), [0..<4])
    }

    func testNearOffsetsDoNotSpread() {
        var c = CaptionSourceCoverage()
        _ = c.take(url: url, source: 0..<5, timelineStart: 0)
        XCTAssertEqual(c.take(url: url, source: 0..<8, timelineStart: 0.03), [5..<8])
        XCTAssertEqual(c.take(url: url, source: 0..<8, timelineStart: 0.06), [0..<5])
    }

    func testSpecialV1() {
        var clip = Clip(url: url, duration: 9, naturalSize: .zero,
            preferredTransform: .identity, hasAudio: true,
            thumbnail: nil, name: "V1")
        func skips(_ value: Clip, _ t: Double = 3) -> Bool {
            var c = CaptionSourceCoverage()
            c.noteV1(value, start: 2, end: 5)
            return c.skipsNarration(url: url, middle: t)
        }
        XCTAssertFalse(skips(clip))
        clip.speed = 2
        XCTAssertTrue(skips(clip, 2))
        XCTAssertFalse(skips(clip, 5))
        clip.speed = 1
        clip.speedCurve.enabled = true
        XCTAssertTrue(skips(clip))
        clip.speedCurve.enabled = false
        clip.isReversed = true
        XCTAssertTrue(skips(clip))
        clip.isMuted = true
        XCTAssertFalse(skips(clip))
    }

    func testSameAudioAtSamePositionIsProcessedOnce() {
        var coverage = CaptionSourceCoverage()
        XCTAssertEqual(
            coverage.take(url: url, source: 0..<10, timelineStart: 0),
            [0..<10]
        )
        XCTAssertTrue(
            coverage.take(url: url, source: 0..<10, timelineStart: 0).isEmpty
        )
    }

    func testOnlyUncoveredTailOfUnlinkedAudioIsProcessed() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 0..<4, timelineStart: 0)
        let remaining = coverage.take(
            url: url, source: 0..<12, timelineStart: 0
        )
        XCTAssertEqual(remaining, [4..<12])
    }

    func testBothSidesOfCoveredMiddleRemain() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 4..<7, timelineStart: 4)
        let remaining = coverage.take(
            url: url, source: 0..<10, timelineStart: 0
        )
        XCTAssertEqual(remaining, [0..<4, 7..<10])
    }

    func testRepeatedMaterialAtLaterTimeIsProcessedAgain() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 0..<5, timelineStart: 0)
        let repeated = coverage.take(
            url: url, source: 0..<5, timelineStart: 5
        )
        XCTAssertEqual(repeated, [0..<5])
    }

    func testDifferentAudioFromSameFileAtSameTimeRemains() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 0..<5, timelineStart: 0)
        let other = coverage.take(
            url: url, source: 20..<25, timelineStart: 0
        )
        XCTAssertEqual(other, [20..<25])
    }

    func testDifferentFilesAtSameTimeRemain() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 0..<5, timelineStart: 0)
        let other = URL(fileURLWithPath: "/tmp/narration.m4a")
        XCTAssertEqual(
            coverage.take(url: other, source: 0..<5, timelineStart: 0),
            [0..<5]
        )
    }

    func testOverlappingSelectedRangesDoNotDuplicateAudio() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 10..<16, timelineStart: 0)
        let remaining = coverage.take(
            url: url, source: 15..<21, timelineStart: 5
        )
        XCTAssertEqual(remaining, [16..<21])
    }

    func testMultipleCoveredRangesAreSubtracted() {
        var coverage = CaptionSourceCoverage()
        _ = coverage.take(url: url, source: 2..<4, timelineStart: 2)
        _ = coverage.take(url: url, source: 6..<8, timelineStart: 6)
        let remaining = coverage.take(
            url: url, source: 0..<10, timelineStart: 0
        )
        XCTAssertEqual(remaining, [0..<2, 4..<6, 8..<10])
        XCTAssertTrue(
            coverage.take(url: url, source: 0..<10, timelineStart: 0).isEmpty
        )
    }

    func testAddingSameTranscriptTwiceKeepsOriginalID() {
        let old = cue(1, 3, "こんにちは")
        let incoming = cue(1, 3, "こんにちは")
        let result = CaptionInsertion.merge(
            keeping: [old], incoming: [incoming]
        )
        XCTAssertEqual(result.subtitles, [old])
        XCTAssertTrue(result.applied.isEmpty)
    }

    func testExistingTranslationAndPlacementAreNotOverwritten() {
        var old = cue(1, 3, "こんにちは")
        old.translatedText = "Good afternoon"
        old.placement = NormalizedPoint(x: 0.4, y: 0.6)

        var incoming = cue(1, 3, "こんにちは")
        incoming.translatedText = "Hello"

        let result = CaptionInsertion.merge(
            keeping: [old], incoming: [incoming]
        )
        XCTAssertEqual(result.subtitles, [old])
        XCTAssertTrue(result.applied.isEmpty)
    }

    func testMissingTranslationIsFilledWithoutSecondCaption() {
        let old = cue(1, 3, "こんにちは")
        var incoming = cue(1, 3, "こんにちは")
        incoming.translatedText = "Hello"

        let result = CaptionInsertion.merge(
            keeping: [old], incoming: [incoming]
        )
        XCTAssertEqual(result.subtitles.count, 1)
        XCTAssertEqual(result.subtitles.first?.id, old.id)
        XCTAssertEqual(result.subtitles.first?.translatedText, "Hello")
        XCTAssertEqual(result.applied.count, 1)
    }

    func testPartialResultDoesNotDuplicateRetainedCaption() {
        let retained = cue(1, 3, "残す字幕です")
        let incoming = [
            cue(1, 3, "残す字幕です"),
            cue(5, 7, "新しい字幕です")
        ]
        let result = CaptionInsertion.merge(
            keeping: [retained], incoming: incoming
        )
        XCTAssertEqual(result.subtitles.count, 2)
        XCTAssertEqual(result.subtitles.first?.id, retained.id)
        XCTAssertEqual(result.applied, [incoming[1]])
    }

    func testDifferentTextAtSameTimeIsNotDiscarded() {
        let first = cue(1, 3, "一人目です")
        let second = cue(1, 3, "二人目です")
        let result = CaptionInsertion.merge(
            keeping: [first], incoming: [second]
        )
        XCTAssertEqual(result.subtitles, [first, second])
    }

    func testSameStartAndTextAreMerged() {
        let first = cue(0, 2, "おはようございます")
        let second = cue(0, 3, "おはようございます")
        let result = CaptionCleanup.mergeDuplicates([first, second])
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(result.cues.count, 1)
        XCTAssertEqual(result.cues.first?.id, first.id)
        XCTAssertEqual(result.cues.first?.end, 3)
    }

    func testEmptyInputDoesNotRemoveExistingCaptions() {
        let old = cue(1, 3, "手で入れた字幕")
        let result = CaptionInsertion.merge(keeping: [old], incoming: [])
        XCTAssertEqual(result.subtitles, [old])
        XCTAssertTrue(result.applied.isEmpty)
    }
}
