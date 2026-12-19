import XCTest
@testable import VideoEditor

final class ReviewCopyTests: XCTestCase {
    private func clip(_ seconds: Double) -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/review-copy.mov"),
            duration: seconds,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: "source"
        )
    }

    private func project(_ seconds: Double) -> ProjectSnapshot {
        ProjectSnapshot(clips: [clip(seconds)], subtitles: [], subtitleStyle: SubtitleStyle(),
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    func testStampsCoverTheWholeVideoWithoutGapsOrOverlap() {
        let stamps = ReviewCopy.stamps(number: 2, duration: 12.4)
        XCTAssertEqual(stamps.count, 13)
        XCTAssertEqual(stamps.first?.start, 0)

        for (a, b) in zip(stamps, stamps.dropFirst()) {
            XCTAssertEqual(a.start + a.duration, b.start, accuracy: 0.0001)
        }

        let last = stamps[stamps.count - 1]
        XCTAssertEqual(last.start + last.duration, 12.4, accuracy: 0.0001)
        XCTAssertTrue(stamps.allSatisfy { $0.duration > 0 })
    }

    func testEachStampShowsTheDraftNumberAndItsOwnTime() {
        let stamps = ReviewCopy.stamps(number: 3, duration: 75)
        XCTAssertTrue(stamps[0].text.hasSuffix("0:00"))
        XCTAssertTrue(stamps[12].text.hasSuffix("0:12"))
        XCTAssertTrue(stamps[61].text.hasSuffix("1:01"))
        XCTAssertTrue(stamps.allSatisfy { $0.text.contains("3") })
        XCTAssertEqual(Set(stamps.map(\.text)).count, stamps.count)
        XCTAssertTrue(stamps.allSatisfy { $0.edgeAnchor == .topRight && !$0.isSticker })
    }

    func testLongVideosUseACoarserStep() {
        XCTAssertEqual(ReviewCopy.step(duration: 60), 1)
        XCTAssertEqual(ReviewCopy.step(duration: 600), 1)
        XCTAssertEqual(ReviewCopy.step(duration: 601), 2)
        XCTAssertEqual(ReviewCopy.step(duration: 3600), 6)
        XCTAssertEqual(ReviewCopy.step(duration: 0), 1)

        let stamps = ReviewCopy.stamps(number: 1, duration: 3600)
        XCTAssertLessThanOrEqual(stamps.count, ReviewCopy.maxStamps)
        XCTAssertEqual(stamps[1].start, 6)
    }

    func testNothingForAnEmptyOrBrokenLength() {
        XCTAssertTrue(ReviewCopy.stamps(number: 1, duration: 0).isEmpty)
        XCTAssertTrue(ReviewCopy.stamps(number: 1, duration: .nan).isEmpty)
        XCTAssertTrue(ReviewCopy.stamps(number: 1, duration: .infinity).isEmpty)

        let empty = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                    audio: AudioSettings(), canvas: CanvasSettings())
        XCTAssertNil(ReviewCopy.snapshot(empty, number: 1))
    }

    func testTheCopyKeepsTheWorkAndOnlyAddsStamps() throws {
        var source = project(20)
        source.textClips = [TextClip(text: "見出し", start: 0)]
        source.subtitles = [SubtitleCue(start: 1, end: 3, text: "字幕")]
        source.canvas.resolution = .uhd4k
        source.canvas.quality = .high
        source.canvas.bitrateMbps = 40
        source.canvas.burnInSubtitles = false
        source.canvas.aspect = .portrait9x16
        let before = source

        let copy = try XCTUnwrap(ReviewCopy.snapshot(source, number: 2))

        // 元の作品は変わらない
        XCTAssertEqual(source, before)

        // 元の文字はそのまま、時刻の文字だけ増える
        XCTAssertEqual(copy.textClips.first?.text, "見出し")
        let length = CompositionBuilder.playbackDuration(for: source)
        XCTAssertGreaterThan(length, 0)
        XCTAssertEqual(copy.textClips.count, 1 + ReviewCopy.stamps(number: 2, duration: length).count)
        XCTAssertEqual(copy.subtitles, source.subtitles)
        XCTAssertEqual(copy.clips, source.clips)

        // 送りやすい軽さにして、字幕は必ず入れる。比率は変えない
        XCTAssertEqual(copy.canvas.resolution, .hd720)
        XCTAssertEqual(copy.canvas.quality, .standard)
        XCTAssertNil(copy.canvas.bitrateMbps)
        XCTAssertTrue(copy.canvas.burnInSubtitles)
        XCTAssertEqual(copy.canvas.aspect, .portrait9x16)

        // 長さは変わらない
        XCTAssertEqual(CompositionBuilder.playbackDuration(for: copy),
                       CompositionBuilder.playbackDuration(for: source), accuracy: 0.0001)
    }

    func testLowerResolutionIsNotRaised() throws {
        var source = project(5)
        source.canvas.resolution = .hd720
        XCTAssertEqual(try XCTUnwrap(ReviewCopy.snapshot(source, number: 1)).canvas.resolution, .hd720)
    }

    func testDraftNumberIsAtLeastOne() throws {
        let copy = try XCTUnwrap(ReviewCopy.snapshot(project(3), number: 0))
        XCTAssertEqual(copy.textClips.first?.text, ReviewCopy.label(number: 1, time: 0))
    }
}
