import Foundation
import XCTest
@testable import VideoEditor

final class EditorPartCTests: XCTestCase {
    private let id = UUID()

    private func shot(_ a: Double, _ b: Double) -> AutoEditShotHint {
            .init(clipID: id, start: a, end: b)
    }

    private func answered() -> AutoEditTalk {
        var t = AutoEditTalk()
        let q = AutoEditTalk.Question(id: "ai1", text: "Q", choices: [])
        t.questions = [q]
        t.isStarted = true
        t.answers = [.init(question: q, text: "YES", effect: .keep([shot(1, 5)]))]
        return t
    }

    func testClearKeepsDoesNotReopenQuestions() {
        let t = answered()
        let result = EditKeeps.update(t, manual: [shot(7, 9)], selected: [])
        XCTAssertTrue(result.manual.isEmpty)
        XCTAssertTrue(result.talk.keeps.isEmpty)
        XCTAssertEqual(result.talk.questions, t.questions)
        XCTAssertTrue(result.talk.forFreeEditing().keeps.isEmpty)
        XCTAssertEqual(result.talk.answers.count, 1)
        XCTAssertNil(result.talk.current)
        XCTAssertFalse(result.talk.completeOrderText(clipIDs: [id]).contains("YES"))
    }

    func testPartialRemovalAndAnswerAgain() {
        let t = answered()
        var r = EditKeeps.update(t, manual: [shot(4, 6)], selected: [shot(1, 2), shot(3, 8)])
        XCTAssertEqual(r.talk.keeps, [shot(1, 2), shot(3, 5)])
        XCTAssertEqual(r.manual, [shot(4, 8)])
        r.talk.answers.removeLast()
        XCTAssertEqual(r.talk.current?.id, "ai1")
        XCTAssertTrue(r.talk.keeps.isEmpty)
        XCTAssertEqual(r.manual, [shot(4, 8)])
    }

    func testLockIsIndependentOfCheckmark() {
        let scene = AutoEditScene(clipIndex: 0, clipID: id, start: 4, end: 8)
        XCTAssertTrue(EditKeeps.overlaps(scene, answered().keeps))
        XCTAssertFalse(EditKeeps.overlaps(scene, [shot(0, 4)]))
        XCTAssertFalse(EditKeeps.overlaps(scene, []))
        XCTAssertTrue(EditKeeps.overlaps(scene, [shot(5, 6)]))
        XCTAssertFalse(EditKeeps.overlaps(scene, [.init(clipID: UUID(), start: 4, end: 8)]))
    }

    private func audio() -> ProjectSnapshot {
        var s = EditorProject().snapshot()
        let url = URL(fileURLWithPath: "/tmp/a.m4a")
        s.audio.bgmURL = url
        s.audio.bgmName = "A"
        s.audio.bgmStart = 2
        s.audio.bgmSourceStart = 3
        s.audio.bgmVolume = 0.2
        s.narration = (0..<4).map { i in
            var n = NarrationClip(url: url, name: String(i), start: 0, duration: 1)
            if i == 1 { n.soundRecipeID = "ping" }
            n.isMusic = i >= 2
            return n
        }
        s.markers = [.init(time: 1), .init(time: 2, fromBGM: true)]
        return s
    }

    func testNoMusicOnlyChangesBuildCopy() {
        let s = audio()
        for wish in ["ＢＧＭ なし", "BGMを外して", "音楽無し", "no music", "BGMなし、字幕は消してほしくない"] {
            let copy = EditMusic.input(s, request: wish)
            XCTAssertFalse(EditMusic.hasMusic(copy))
            XCTAssertNil(copy.audio.bgmName)
            XCTAssertEqual(copy.audio.bgmSourceStart, 0)
            XCTAssertEqual(copy.audio.bgmStart, 0)
            XCTAssertEqual(copy.narration, Array(s.narration.prefix(2)))
            XCTAssertEqual(copy.markers, [s.markers[0]])
            let plan = EditMusic.settings(.init(), for: s, request: wish)
            XCTAssertEqual(plan.wantsMusic, false)
            XCTAssertFalse(plan.useBGMBeats)
        }
        XCTAssertNotNil(s.audio.bgmURL)
        XCTAssertEqual(s.narration.count, 4)
    }

    func testFollowUpUsesCurrentTracksAndBeats() {
        let old = audio()
        var now = audio()
        now.audio.bgmName = "B"
        let base = EditMusic.copyTracks(from: now, into: old)
        XCTAssertEqual(base.audio, now.audio)
        XCTAssertEqual(base.narration, Array(old.narration.prefix(2)) + Array(now.narration.suffix(2)))
        XCTAssertEqual(base.markers, [old.markers[0], now.markers[1]])
        for wish in ["短く", "BGMなしにしないで", "piano music", "do not remove music"] {
            XCTAssertEqual(EditMusic.input(base, request: wish), base)
            XCTAssertTrue(EditMusic.settings(.init(), for: base, request: wish).useBGMBeats)
        }
        var prior = AutoEditSettings()
        prior.wantsMusic = false
        XCTAssertEqual(EditMusic.settings(prior, for: base, request: "短く").wantsMusic, true)
        now.audio.bgmURL = nil
        XCTAssertTrue(EditMusic.hasMusic(now))
        XCTAssertFalse(EditMusic.hasMusic(EditMusic.input(now, request: "BGMなし")))
    }

    func testDesignIsIdempotentAndRestoresOnlyAppearance() {
        var opening = TextClip(text: "A", start: 1)
        opening.template = .chapterLabel
        opening.style.vertical = true
        opening.edgeAnchor = .topLeft
        opening.animInDuration = 2
        XCTAssertFalse(TextDesignTrial.shouldApply(.chapterLabel, to: opening))
        XCTAssertTrue(TextDesignTrial.shouldApply(.closingBand, to: opening))
        var current = opening
        current.template = .closingBand
        current.style.vertical = false
        current.rotation = -4
        current.edgeAnchor = nil
        current.animInDuration = 1
        current.text = "B"
        current.start = 4
        current.duration = 7
        XCTAssertTrue(TextDesignTrial.differs(opening, current))
        var expected = opening
        expected.text = "B"
        expected.start = 4
        expected.duration = 7
        XCTAssertEqual(TextDesignTrial.restored(opening, current: current), expected)
        current.id = UUID()
        XCTAssertEqual(TextDesignTrial.restored(opening, current: current), current)
    }
}
