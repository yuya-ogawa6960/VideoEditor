import XCTest
@testable import VideoEditor

final class RevisionSpotsTests: XCTestCase {
    private func project(changes: [String]?) -> ProjectSnapshot {
        var s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        if let changes {
            var brief = SponsorBrief()
            brief.changesMade = changes.isEmpty ? nil : changes
            s.sponsorBrief = brief
        }
        return s
    }

    private func spot(_ id: Int, _ time: Double) -> RevisionSpots.Spot {
        RevisionSpots.Spot(id: id, time: time, label: "x")
    }

    func testOnlyANewlyAppliedRevisionCounts() {
        let none = project(changes: nil)
        let empty = project(changes: [])
        let one = project(changes: ["a"])
        let two = project(changes: ["a", "b"])

        XCTAssertTrue(RevisionSpots.applied(previous: empty, current: one))
        XCTAssertTrue(RevisionSpots.applied(previous: one, current: two))
        // ふつうの編集(記録は同じ)
        XCTAssertFalse(RevisionSpots.applied(previous: one, current: one))
        // 元に戻す(記録が減る)
        XCTAssertFalse(RevisionSpots.applied(previous: two, current: one))
        XCTAssertFalse(RevisionSpots.applied(previous: one, current: empty))
        XCTAssertFalse(RevisionSpots.applied(previous: one, current: none))
        XCTAssertFalse(RevisionSpots.applied(previous: none, current: empty))
    }

    func testSpotsAreSortedMergedAndLimitedToChangedText() {
        var before = project(changes: [])
        before.subtitles = [SubtitleCue(start: 40, end: 42, text: "安いです"),
                            SubtitleCue(start: 10, end: 12, text: "安いよ"),
                            SubtitleCue(start: 11, end: 13, text: "安いね"),
                            SubtitleCue(start: 70, end: 72, text: "そのまま")]
        before.audio.bgmURL = URL(fileURLWithPath: "/tmp/spots.mp3")
        before.audio.bgmVolume = 0.8

        var after = before
        after.subtitles[0].text = "お手頃です"
        after.subtitles[1].text = "お手頃だよ"
        after.subtitles[2].text = "お手頃だね"
        // 場所の無い修正は一覧に入らない
        after.audio.bgmVolume = 0.2

        let spots = RevisionSpots.spots(previous: before, current: after)
        XCTAssertEqual(spots.map(\.time), [10, 40])
        XCTAssertEqual(spots.map(\.id), [0, 1])
    }

    func testNoTextChangeMeansNoSpots() {
        var before = project(changes: [])
        before.audio.bgmURL = URL(fileURLWithPath: "/tmp/spots.mp3")
        var after = before
        after.audio.bgmVolume = 0.1
        XCTAssertTrue(RevisionSpots.spots(previous: before, current: after).isEmpty)
    }

    func testSpotCountIsCapped() {
        let before = project(changes: [])
        var after = before
        after.subtitles = (0..<50).map {
            SubtitleCue(start: Double($0) * 10, end: Double($0) * 10 + 2, text: "追加 \($0)")
        }
        XCTAssertEqual(RevisionSpots.spots(previous: before, current: after).count, RevisionSpots.limit)
    }

    func testWindowStaysInsideTheVideo() {
        let middle = RevisionSpots.window(spot(0, 10), duration: 60)
        XCTAssertEqual(middle.lowerBound, 8.5, accuracy: 0.001)
        XCTAssertEqual(middle.upperBound, 13, accuracy: 0.001)

        let head = RevisionSpots.window(spot(0, 0.4), duration: 60)
        XCTAssertEqual(head.lowerBound, 0, accuracy: 0.001)

        let tail = RevisionSpots.window(spot(0, 59), duration: 60)
        XCTAssertEqual(tail.upperBound, 60, accuracy: 0.001)
        XCTAssertLessThan(tail.lowerBound, tail.upperBound)

        // 長さがまだ分からないときも、幅のある範囲を返す
        let unknown = RevisionSpots.window(spot(0, 5), duration: 0)
        XCTAssertEqual(unknown.upperBound, 8, accuracy: 0.001)
    }

    func testStepsThroughEverySpotAndThenFinishes() {
        let spots = [spot(0, 10), spot(1, 40)]
        XCTAssertEqual(RevisionSpots.step(index: 0, time: 9, spots: spots, duration: 60), .stay)
        XCTAssertEqual(RevisionSpots.step(index: 0, time: 12.9, spots: spots, duration: 60), .stay)
        XCTAssertEqual(RevisionSpots.step(index: 0, time: 13, spots: spots, duration: 60), .jump(1))
        XCTAssertEqual(RevisionSpots.step(index: 1, time: 41, spots: spots, duration: 60), .stay)
        XCTAssertEqual(RevisionSpots.step(index: 1, time: 43.1, spots: spots, duration: 60), .finish)
        // 一覧が変わって番号が外れたら終わる
        XCTAssertEqual(RevisionSpots.step(index: 5, time: 0, spots: spots, duration: 60), .finish)
    }

    func testReachingTheEndOfTheVideoFinishesTheLastSpot() {
        let spots = [spot(0, 59.5)]
        XCTAssertEqual(RevisionSpots.step(index: 0, time: 59.97, spots: spots, duration: 60), .finish)
    }

    func testSpotsAreClearedWhenLaterEditsMoveOrChangeThem() {
        let spots = [spot(0, 10), spot(1, 40)]

        var base = project(changes: ["a"])
        base.clips = [clip(30), clip(30)]
        base.subtitles = [SubtitleCue(start: 10, end: 12, text: "お手頃です")]
        base.textClips = [TextClip(text: "見出し", start: 40)]

        // 時刻に関係のない編集(BGM の音量など)では残す
        var volume = base
        volume.audio.bgmVolume = 0.2
        XCTAssertEqual(RevisionSpots.kept(spots, previous: base, current: volume), spots)

        // 冒頭を切って全体がずれた
        var cut = base
        cut.clips.removeFirst()
        XCTAssertTrue(RevisionSpots.kept(spots, previous: base, current: cut).isEmpty)

        // 字幕の時刻を動かした
        var moved = base
        moved.subtitles[0].start = 5
        XCTAssertTrue(RevisionSpots.kept(spots, previous: base, current: moved).isEmpty)

        // 直した文字をさらに変えた
        var rewritten = base
        rewritten.subtitles[0].text = "別の文"
        XCTAssertTrue(RevisionSpots.kept(spots, previous: base, current: rewritten).isEmpty)

        var retitled = base
        retitled.textClips[0].text = "別の見出し"
        XCTAssertTrue(RevisionSpots.kept(spots, previous: base, current: retitled).isEmpty)

        XCTAssertTrue(RevisionSpots.kept([], previous: base, current: base).isEmpty)
    }

    private func clip(_ seconds: Double) -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/revision-spots.mov"),
            duration: seconds,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: "source"
        )
    }
}
