import XCTest
import UIKit
@testable import VideoEditor

final class EditorPartATests: XCTestCase {
    private func clip(_ name: String = "A") -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: 10,
            naturalSize: CGSize(width: 1920, height: 1080), preferredTransform: .identity,
            hasAudio: true, thumbnail: nil, name: name)
    }

    func testShareRequiresSameOutput() {
        let p = EditorProject()
        p.clips = [clip()]
        let id = UUID()
        let original = ExportSource(projectID: id, snapshot: p.snapshot())
        func check(_ source: ExportSource?, _ done: Bool = true, _ file: Bool = true) -> ExportSource.Status {
            ExportSource.status(finished: done, hasFile: file, source: source,
                now: ExportSource(projectID: id, snapshot: p.snapshot()))
        }
        XCTAssertEqual(check(original), .current)
        XCTAssertEqual(check(nil), .unavailable)
        XCTAssertEqual(check(original, false), .unavailable)
        XCTAssertEqual(check(original, true, false), .unavailable)
        XCTAssertEqual(check(ExportSource(projectID: UUID(), snapshot: p.snapshot())), .unavailable)
        p.canvas.burnInSubtitles.toggle()
        XCTAssertEqual(check(original), .changed)
        p.canvas.burnInSubtitles.toggle()
        XCTAssertEqual(check(original), .current)
        p.canvas.frameRate = 60
        XCTAssertEqual(check(original), .changed)
        p.canvas.frameRate = original.snapshot.canvas.frameRate
        p.clips[0].endTime = 7
        XCTAssertEqual(check(original), .changed)
    }

    func testPackAndGIF() {
        let p = EditorProject()
        let dual = ExportSource(projectID: nil, snapshot: p.snapshot(),
            variant: .pack(landscape: true, portrait: true, cover: true, srt: false, chapters: false))
        var now = dual
        XCTAssertEqual(ExportSource.status(finished: true, hasFile: true, source: dual, now: now), .current)
        now.variant = .pack(landscape: false, portrait: true, cover: true, srt: false, chapters: false)
        XCTAssertEqual(ExportSource.status(finished: true, hasFile: true, source: dual, now: now), .changed)
        now.variant = .gif(start: 0, end: 4, fps: 12, width: 480)
        let gif = now
        now.variant = .gif(start: 1, end: 4, fps: 12, width: 480)
        XCTAssertNotEqual(gif, now)
    }

    func testClipCut() {
        var s = AutoEditSettings()
        s.addTitleCard = true
        s.titleText = "Intro"
        s.cutLookups = true
        s.wantsMusic = true
        s.storyOrder = .hookFirst
        s.targetDuration = 17
        let c = s.forClipCut(hasBGM: false)
        XCTAssertFalse(c.addTitleCard || c.addTransitions || c.applyLook || c.useBGMBeats)
        XCTAssertFalse(c.cutNonSpeech || c.cutRetakes || c.cutLookups)
        XCTAssertTrue(c.titleText.isEmpty)
        XCTAssertNil(c.wantsMusic)
        XCTAssertEqual(c.storyOrder, .chronological)
        XCTAssertEqual(c.targetDuration, 17)
        XCTAssertTrue(c.preferFaces && c.preferSpeech)
        XCTAssertTrue(s.forClipCut(hasBGM: true).useBGMBeats)
        XCTAssertTrue(s.addTitleCard && s.addTransitions && s.applyLook)
    }

    func testFailedSplitPreservesRedo() {
        let p = EditorProject()
        let h = EditorHistory()
        var c = clip()
        c.speed = 8
        p.clips = [c]
        XCTAssertFalse(p.splitClip(id: c.id, atSourceTime: 0.8, recording: h))
        XCTAssertFalse(h.canUndo)
        XCTAssertTrue(p.splitClip(id: c.id, atSourceTime: 5, recording: h))
        XCTAssertEqual(p.clips.count, 2)
        h.undo(p)
        XCTAssertEqual(p.clips, [c])
        XCTAssertFalse(p.splitClip(id: c.id, atSourceTime: 9.5, recording: h))
        XCTAssertFalse(h.canUndo)
        XCTAssertTrue(h.canRedo)
    }

    func testSplitLimits() {
        var c = clip()
        XCTAssertNotNil(c.splitFailure(atSourceTime: 0.2))
        c.stillImageURL = c.url
        XCTAssertNotNil(c.splitFailure(atSourceTime: 0.1))
        XCTAssertNil(c.splitFailure(atSourceTime: 0.15))
        c.stillImageURL = nil
        c.speed = 8
        c.speedCurve.enabled = true
        XCTAssertNil(c.splitFailure(atSourceTime: 0.3))
        c.isReversed = true
        XCTAssertNil(c.splitFailure(atSourceTime: 5))
        c.reversedURL = c.url
        XCTAssertNotNil(c.splitFailure(atSourceTime: 5))
    }

    func testColorCounts() throws {
        let a = clip()
        let b = clip("B")
        var other = b.duplicated()
        other.filter.adjustments.brightness = 0.3
        let input = [a, b, other, clip("C"), clip("D")]
        let plan = try XCTUnwrap(AllColorMatchPlan(clips: input, referenceID: a.id))
        var now = input
        now[4].endTime = 8
        let key = AllColorMatchPlan.Key(b)
        let values = AllColorMatchPlan.Values(b.filter.adjustments)
        let r = try XCTUnwrap(plan.applying([key: values], to: now))
        XCTAssertEqual(r.changedCount, 1)
        XCTAssertEqual(r.unchangedCount, 1)
        XCTAssertEqual(r.unreadableCount, 1)
        XCTAssertEqual(r.editedCount, 1)
        XCTAssertEqual(r.clips[4], now[4])
        let failed = try XCTUnwrap(plan.applying([:], to: input))
        XCTAssertEqual(failed.unreadableCount, 4)
        XCTAssertEqual(failed.clips, input)
        XCTAssertEqual(failed.changedCount, 0)
        XCTAssertEqual(failed.unchangedCount, 0)
    }
}
