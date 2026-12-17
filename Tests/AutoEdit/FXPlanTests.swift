import XCTest
@testable import VideoEditor

final class FXPlanTests: XCTestCase {
    let url = URL(fileURLWithPath: "/tmp/long.mov")

    func testSharedKey() async {
        let u = url
        let f = AudioEffects()
        let a = AudioEffectsRenderer.cacheKey(for: u, effects: f)
        let b = await FXPlan.$span.withValue(90..<330) {
            await Task { AudioEffectsRenderer.cacheKey(for: u, effects: f) }.value
        }
        let c = FXPlan.$span.withValue(90..<330) {
            AudioEffectsRenderer.cacheKey(for: u, effects: f)
        }
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(b, c)
    }

    @MainActor
    func testGroupedRanges() async {
        let p = EditorProject()
        var fx = AudioEffects()
        fx.eqLow = 2
        let k = FXPlan.Key(url: url, fx: fx)
        var c = Clip(url: url, duration: 900, naturalSize: .zero,
            preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: "A")
        c.audio.effects = fx
        for i in 0..<200 {
            c.startTime = 100 + Double(i)
            c.endTime = c.startTime + 0.7
            p.clips.append(c.duplicated())
        }
        let first = FXPlan(p.snapshot())
        XCTAssertEqual(first.range(k, duration: 900), 90..<330)
        XCTAssertEqual(first.range(k, duration: 480), 90..<330)
        XCTAssertNil(first.range(k, duration: 479))
        p.clips[0].startTime -= 0.1
        XCTAssertEqual(FXPlan(p.snapshot()).range(k, duration: 900), 90..<330)
        var n = NarrationClip(url: url, name: "N", start: 0, sourceStart: 400, duration: 9)
        p.narration = [n]
        n.effects = fx
        let panel = FXPlan(p.snapshot(), changing: n.id, to: fx)
        XCTAssertEqual(FXPlan(p.snapshot()).range(k, duration: 900), 90..<330)
        p.narration = [n]
        XCTAssertEqual(panel.range(k, duration: 900), 90..<420)
        XCTAssertEqual(panel.range(k, duration: 900), FXPlan(p.snapshot()).range(k, duration: 900))
        p.clips[10].speedCurve.enabled = true
        XCTAssertNil(FXPlan(p.snapshot()).range(k, duration: 900))
        p.clips[10].speedCurve.enabled = false
        p.clips[10].isReversed = true
        XCTAssertNil(FXPlan(p.snapshot()).range(k, duration: 900))
    }
}
