import XCTest
import UIKit
@testable import VideoEditor

final class EditorPartD2Tests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/a.mov")
    private func clip() -> Clip {
        Clip(url: url, duration: 8, naturalSize: CGSize(width: 640, height: 360),
            preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: "A")
    }

    func testOverlap() {
        var s = EditorProject().snapshot()
        let a = clip()
        s.clips = [a, clip()]
        s.narration = [NarrationClip(url: url, name: "A", start: 7.95, duration: 2)]
        XCTAssertFalse(DetachedDelete.overlaps(s, ids: [a.id]))
        s.narration[0].track = 2
        XCTAssertTrue(DetachedDelete.overlaps(s, ids: [a.id]))
        s.narration[0].start = 8
        XCTAssertFalse(DetachedDelete.overlaps(s, ids: [a.id]))
        s.clips = [a]
        XCTAssertTrue(DetachedDelete.overlaps(s, ids: [a.id]))
    }

    func testKeepAudioAndUndo() throws {
        let p = EditorProject()
        var a = clip()
        a.speed = 2
        a.transition = ClipTransition(type: .dissolve, duration: 0.5, keepsContent: false)
        p.clips = [a, clip(), clip()]
        p.subtitles = [SubtitleCue(start: 1, end: 3, text: "A")]
        XCTAssertNotNil(p.detachAudio(clipID: p.clips[1].id))
        let old = p.snapshot()
        let ids = Set(old.clips.prefix(2).map(\.id))
        let q = DetachedDelete(before: old, ids: ids, multi: true, version: 0)
        var still = clip()
        still.stillImageURL = URL(fileURLWithPath: "/tmp/b.png")
        let result = try XCTUnwrap(q.replacing(with: still))
        XCTAssertTrue(result[0].isStill)
        XCTAssertFalse(result[0].hasAudio)
        XCTAssertEqual(result[0].outputDuration, 4)
        XCTAssertEqual(result[2], old.clips[2])
        let h = EditorHistory()
        h.record(p)
        p.clips = result
        XCTAssertEqual(p.narration, old.narration)
        XCTAssertEqual(p.subtitles, old.subtitles)
        XCTAssertEqual(CompositionBuilder.totalDuration(for: p.snapshot()),
            CompositionBuilder.totalDuration(for: old))
        h.undo(p)
        XCTAssertEqual(p.snapshot(), old)
        p.removeClips(ids: Set(p.clips.map(\.id)))
        XCTAssertTrue(p.narration.isEmpty)
        XCTAssertTrue(p.subtitles.isEmpty)
    }

    func testSongs() throws {
        var s = EditorProject().snapshot()
        s.audio.bgmURL = url
        func plan(_ t: Double) -> SongSpot? {
            SongSpot.find(s, at: t, seconds: 30, total: 20)
        }
        XCTAssertNil(plan(0))
        XCTAssertNil(plan(18))
        XCTAssertNotNil(plan(17))
        let voice = NarrationClip(url: url, name: "V", start: 0, duration: 19)
        var next = voice
        next.id = UUID()
        next.isMusic = true
        next.start = 12
        s.narration = [voice, next]
        XCTAssertNil(plan(12))
        let slot = try XCTUnwrap(plan(5))
        XCTAssertEqual(slot.duration, 7)
        var audio = s.audio
        var tracks = s.narration
        XCTAssertTrue(slot.trimPrevious(audio: &audio, clips: &tracks))
        XCTAssertEqual(audio.bgmEnd ?? -1, 6)
        XCTAssertEqual(tracks, s.narration)
        XCTAssertNil(plan(11))
        let late = try XCTUnwrap(plan(14))
        XCTAssertTrue(late.trimPrevious(audio: &audio, clips: &tracks))
        XCTAssertEqual(tracks[1].end, 15)
        XCTAssertEqual(tracks[0], voice)
    }

    func testEffects() {
        func spots(_ t: Double, _ d: Double) -> [EffectSpot] {
            EffectSpot.choices(at: t, seconds: d, total: 10)
        }
        XCTAssertEqual(spots(2, 1), [.init(start: 2, duration: 1)])
        XCTAssertEqual(spots(9, 3), [.init(start: 7, duration: 3), .init(start: 9, duration: 1)])
        XCTAssertEqual(spots(10, 3), [.init(start: 7, duration: 3)])
        XCTAssertEqual(spots(0, 12), [.init(start: 0, duration: 10)])
        XCTAssertTrue(spots(2, .nan).isEmpty)
    }
}
