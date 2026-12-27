import XCTest
@testable import VideoEditor

/// 音のパネルで決めた値: 閉じても消えない・✕ なら入らない・「元に戻す」を上書きしない
@MainActor
final class SoundPanelTests: XCTestCase {
    private final class Place {
        var effects = AudioEffects()
        var saves = 0
    }

    private func open(_ place: Place) -> SoundPanelWork {
        let work = SoundPanelWork()
        work.open(read: { place.effects }, save: { value in
            place.effects = value
            place.saves += 1
        })
        return work
    }

    private func kind(_ place: Place) -> SoundCleanup.Kind? { place.effects.shownCleanup?.kind }

    /// 決めてすぐ ✓・書き出し・一覧へ: その場で入る(音の計算は待たない)
    func testAChoiceIsKeptWhenThePanelIsClosedAtOnce() {
        let place = Place(), work = open(place)
        work.pick(.music)
        XCTAssertEqual(work.draft.shownCleanup?.kind, .music)
        XCTAssertNil(kind(place))
        work.finish()
        XCTAssertEqual(kind(place), .music)
        work.finish()
        XCTAssertEqual(place.saves, 1)
    }

    /// 手が止まったら入る。動かしている間は、入れ直しをくり返さない
    func testItIsSavedWhenTheHandStops() async throws {
        let place = Place(), work = open(place)
        for step in 1...6 {
            var next = work.draft
            next.eqLow = Double(step)
            work.change(to: next, wait: 0.3)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(place.saves, 0)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(place.effects.eqLow, 6)
        XCTAssertEqual(place.saves, 1)
    }

    /// ✕: まだ入っていない値は、あとからも入らない
    func testCancelLeavesTheProjectAlone() async throws {
        let place = Place(), work = open(place)
        work.pick(.voice)
        work.drop()
        XCTAssertTrue(work.draft.isIdentity)
        try await Task.sleep(for: .milliseconds(600))
        work.finish()
        XCTAssertEqual(place.saves, 0)
    }

    /// 「元に戻す」で変わった作品を、決めかけの値で上書きしない
    func testUndoIsNotOverwritten() {
        let place = Place(), work = open(place)
        work.pick(.music)
        work.finish()
        work.pick(.scene)
        place.effects = AudioEffects()
        work.finish()
        XCTAssertTrue(place.effects.isIdentity)
        // 画面も作品に合わせる。そのあとに選んだものは、また入る
        XCTAssertTrue(work.draft.isIdentity)
        work.pick(.voice)
        work.finish()
        XCTAssertEqual(kind(place), .voice)
    }

    /// 作品のほうが変わったあとでも、選んだものは必ず入る(前は、選んだように見えて、ずっと入らないことがあった)
    func testAChoiceAfterAnOutsideChangeIsKept() {
        let place = Place(), work = open(place)
        var outside = AudioEffects()
        outside.clean(SoundCleanup(.scene))
        place.effects = outside
        work.follow()
        XCTAssertEqual(work.draft, outside)
        place.effects = AudioEffects()
        work.pick(.music)
        work.finish()
        XCTAssertEqual(kind(place), .music)
        // 決めかけの値があるときは、作品に合わせて消してしまわない
        work.pick(.voice)
        work.follow()
        XCTAssertEqual(work.draft.shownCleanup?.kind, .voice)
    }

    /// 同じものをもう一度選ぶと、もう一度作品に入れる(作れなかった音を、もう一度作ってみる)
    func testChoosingTheSameAgainTriesAgain() {
        let place = Place(), work = open(place)
        work.pick(.music)
        work.pick(.music)
        XCTAssertEqual(place.saves, 0)
        work.finish()
        work.pick(.music)
        XCTAssertEqual(place.saves, 2)
        XCTAssertEqual(kind(place), .music)
        work.pick(nil)
        work.finish()
        work.pick(nil)
        XCTAssertEqual(place.saves, 3)
    }

    /// 聞き分けている間に「書き出し」「一覧」を押したら、選んだものが入ってから進む。やめたら進まない
    func testLeavingWaitsForTheAutomaticChoice() async throws {
        let kept = Place(), dropped = Place(), unsure = Place()
        let first = open(kept), second = open(dropped), third = open(unsure)
        var order: [String] = []
        for (work, found) in [(first, SoundCleanup.Kind.music), (second, .music), (third, nil)] as [(SoundPanelWork, SoundCleanup.Kind?)] {
            work.listen {
                try? await Task.sleep(for: .milliseconds(150))
                return found
            }
        }
        first.afterListening = { order.append("書き出し \(self.kind(kept)?.rawValue ?? "なし")") }
        second.afterListening = { order.append("やめた") }
        third.afterListening = { order.append("選べない") }
        second.drop()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(Set(order), ["書き出し \(SoundCleanup.Kind.music.rawValue)", "選べない"])
        XCTAssertNil(first.afterListening)
        XCTAssertEqual(dropped.saves, 0)
    }

    /// 種類を替えても強さはそのまま。「なし」で外れる
    func testKindsKeepTheStrength() {
        let place = Place(), work = open(place)
        work.pick(.music)
        var next = work.draft
        next.clean(SoundCleanup(.music, noise: 0.8))
        work.change(to: next)
        work.pick(.scene)
        XCTAssertEqual(work.draft.shownCleanup, SoundCleanup(.scene, noise: 0.8))
        work.pick(nil)
        XCTAssertTrue(work.draft.isIdentity)
    }

    /// おまかせ: 聞いている間に ✓ で閉じても、選んだものが入る。✕・ほかを選んだら入らない
    func testTheAutomaticChoice() async throws {
        let slow: () async -> SoundCleanup.Kind? = {
            try? await Task.sleep(for: .milliseconds(150))
            return .music
        }
        let closed = Place(), cancelled = Place(), changed = Place(), nothing = Place()
        let first = open(closed), second = open(cancelled), third = open(changed), fourth = open(nothing)
        for work in [first, second, third] {
            work.listen(slow)
            XCTAssertTrue(work.isListening)
        }
        fourth.listen { nil }
        first.finish()
        second.drop()
        third.pick(.voice)
        XCTAssertFalse(second.isListening)
        XCTAssertFalse(third.isListening)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(kind(closed), .music)
        XCTAssertEqual(cancelled.saves, 0)
        XCTAssertEqual(kind(changed), .voice)
        XCTAssertEqual(nothing.saves, 0)
        XCTAssertFalse(first.isListening || fourth.isListening)
    }
}
