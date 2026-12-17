import XCTest
import CoreGraphics
@testable import VideoEditor

final class EditorPlaybackTests: XCTestCase {
    private func makeClip(_ name: String,
        seconds: Double = 20,
        from: Double = 2,
        to: Double = 17) -> Clip {
        var clip = Clip(
            url: URL(fileURLWithPath: "/tmp/\(name).mov"),
            duration: seconds,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: name
        )
        clip.startTime = from
        clip.endTime = to
        return clip
    }

    private func assertTimeMapping(_ clip: Clip,
        file: StaticString = #filePath,
        line: UInt = #line) {
        let prepared = Clip.PreparedPlayback(clip)
        XCTAssertEqual(prepared.duration, max(0, clip.outputDuration),
            accuracy: 0.0000001, file: file, line: line)

        for i in -3...103 {
            let fraction = Double(i) / 100
            let offset = clip.outputDuration * fraction
            let expected = clip.sourceTime(atOutputOffset: offset)
            let actual = prepared.sourceTime(atOutputOffset: offset)
            XCTAssertEqual(actual, expected, accuracy: 0.0000001,
                file: file, line: line)

            let source = clip.startTime + clip.trimmedDuration * fraction
            let expectedOffset = clip.outputOffset(atSourceTime: source)
            let actualOffset = prepared.outputOffset(atSourceTime: source)
            XCTAssertEqual(actualOffset, expectedOffset, accuracy: 0.0000001,
                file: file, line: line)
        }
    }

    func testConstantSpeedMatchesOriginalMapping() {
        var clip = makeClip("constant")
        for speed in [0.25, 0.5, 1.0, 1.5, 2.0, 4.0] {
            clip.speed = speed
            assertTimeMapping(clip)
        }
    }

    func testSpeedCurveMatchesOriginalMapping() {
        var clip = makeClip("curve")
        let curves: [SpeedCurve] = [
                .montage, .hero, .bullet, .flashIn, .flashOut
        ]
        for curve in curves {
            clip.speedCurve = curve
            assertTimeMapping(clip)
        }
    }

    func testEmptyTrimMatchesOriginalMapping() {
        var clip = makeClip("empty", from: 5, to: 5)
        assertTimeMapping(clip)
        clip.speedCurve = .hero
        assertTimeMapping(clip)
    }

    func testPlayheadClampsToTrimmedClip() {
        let clip = makeClip("trim", from: 4, to: 12)
        let prepared = Clip.PreparedPlayback(clip)
        let start = 7.0

        XCTAssertEqual(prepared.clampedSource(timelineTime: 2, start: start),
            4, accuracy: 0.000001)
        XCTAssertEqual(prepared.clampedSource(timelineTime: 7, start: start),
            4, accuracy: 0.000001)
        XCTAssertEqual(prepared.clampedSource(timelineTime: 10, start: start),
            7, accuracy: 0.000001)
        XCTAssertEqual(prepared.clampedSource(timelineTime: 99, start: start),
            12, accuracy: 0.000001)
    }

    func testSourceVisibilityTolerance() throws {
        let clip = makeClip("boundary", from: 4, to: 12)
        let prepared = Clip.PreparedPlayback(clip)
        let range = 7.0...15.0

        XCTAssertNil(prepared.sourceIfVisible(timelineTime: 7, range: nil))
        XCTAssertNil(prepared.sourceIfVisible(timelineTime: 6.998, range: range))
        XCTAssertNil(prepared.sourceIfVisible(timelineTime: 15.002, range: range))

        let first = try XCTUnwrap(
            prepared.sourceIfVisible(timelineTime: 6.9995, range: range)
        )
        let last = try XCTUnwrap(
            prepared.sourceIfVisible(timelineTime: 15.0005, range: range)
        )
        XCTAssertEqual(first, 4, accuracy: 0.000001)
        XCTAssertEqual(last, 12, accuracy: 0.000001)
    }

    func testKeyframeInterpolationMatchesOriginal() {
        var clip = makeClip("keys")
        var a = Keyframe(time: 3)
        a.center = NormalizedPoint(x: 0.2, y: 0.3)
        a.scale = 0.8
        a.rotation = -45
        a.opacity = 0.25

        var b = Keyframe(time: 10)
        b.center = NormalizedPoint(x: 0.7, y: 0.6)
        b.scale = 2
        b.rotation = 90
        b.opacity = 0.9

        var c = Keyframe(time: 16)
        c.center = NormalizedPoint(x: 0.4, y: 0.5)
        c.scale = 1.2
        c.rotation = 20
        c.opacity = 0.5

        for easing in KeyframeEasing.allCases {
            a.easing = easing
            b.easing = easing
            clip.keyframes = [c, a, b]
            let prepared = Clip.PreparedPlayback(clip)
            XCTAssertTrue(prepared.hasKeys)

            for i in 0...200 {
                let time = Double(i) / 10
                let expected = clip.keyframeValue(atSourceTime: time)
                let actual = prepared.keyframeValue(atSourceTime: time)

                XCTAssertEqual(actual.center.x, expected.center.x, accuracy: 0.000001)
                XCTAssertEqual(actual.center.y, expected.center.y, accuracy: 0.000001)
                XCTAssertEqual(actual.scale, expected.scale, accuracy: 0.000001)
                XCTAssertEqual(actual.rotation, expected.rotation, accuracy: 0.000001)
                XCTAssertEqual(actual.opacity, expected.opacity, accuracy: 0.000001)
            }
        }
    }

    func testNoKeyframesReturnsIdentity() {
        let clip = makeClip("identity")
        let prepared = Clip.PreparedPlayback(clip)
        let value = prepared.keyframeValue(atSourceTime: 8)
        let identity = ClipKeyframeTrack.identity

        XCTAssertFalse(prepared.hasKeys)
        XCTAssertEqual(value.center.x, identity.center.x, accuracy: 0.000001)
        XCTAssertEqual(value.center.y, identity.center.y, accuracy: 0.000001)
        XCTAssertEqual(value.scale, identity.scale, accuracy: 0.000001)
        XCTAssertEqual(value.rotation, identity.rotation, accuracy: 0.000001)
        XCTAssertEqual(value.opacity, identity.opacity, accuracy: 0.000001)
    }

    func testPreparationReflectsTrimAndSpeedChanges() {
        var clip = makeClip("changed")
        let first = Clip.PreparedPlayback(clip)

        clip.startTime = 6
        clip.endTime = 12
        clip.speed = 2
        let second = Clip.PreparedPlayback(clip)

        XCTAssertEqual(first.duration, 15, accuracy: 0.000001)
        XCTAssertEqual(second.duration, 3, accuracy: 0.000001)
        XCTAssertEqual(second.sourceTime(atOutputOffset: 1),
            8, accuracy: 0.000001)

        clip.speedCurve = .montage
        let third = Clip.PreparedPlayback(clip)
        XCTAssertEqual(third.duration, clip.outputDuration, accuracy: 0.000001)
        assertTimeMapping(clip)
    }

    @MainActor
    func testFramingSourceMatchesProjectBeforeAndAfterLayoutChange() throws {
        let project = EditorProject()
        var first = makeClip("first", from: 0, to: 8)
        var second = makeClip("second", from: 3, to: 15)
        second.speedCurve = .hero
        project.clips = [first, second]

        let prepared = Clip.PreparedPlayback(second)
        let oldRange = try XCTUnwrap(
            ClipFXTimeline.range(of: second.id, in: project)
        )

        for i in 0...200 {
            let time = Double(i) / 5
            let expected = project.sourceTime(timelineTime: time, inClip: second.id)
            let actual = prepared.sourceIfVisible(timelineTime: time, range: oldRange)
            assertOptionalTime(actual, expected)
        }

        first.endTime = 4
        project.clips[0] = first
        let newRange = try XCTUnwrap(
            ClipFXTimeline.range(of: second.id, in: project)
        )

        XCTAssertNotEqual(oldRange.lowerBound, newRange.lowerBound)

        for i in 0...200 {
            let time = Double(i) / 5
            let expected = project.sourceTime(timelineTime: time, inClip: second.id)
            let actual = prepared.sourceIfVisible(timelineTime: time, range: newRange)
            assertOptionalTime(actual, expected)
        }
    }

    @MainActor
    func testTimelineRangesAfterReordering() throws {
        let project = EditorProject()
        let a = makeClip("order-a", from: 0, to: 4)
        let b = makeClip("order-b", from: 1, to: 10)
        let c = makeClip("order-c", from: 0, to: 6)
        project.clips = [a, b, c]

        let before = TimelineView.clipRanges(for: project.snapshot())
        XCTAssertEqual(before.count, 3)
        XCTAssertEqual(before[0].start, 0, accuracy: 0.000001)
        XCTAssertEqual(before[0].end, 4, accuracy: 0.000001)

        project.clips = [c, a, b]
        let after = TimelineView.clipRanges(for: project.snapshot())
        XCTAssertEqual(after.count, 3)
        XCTAssertEqual(after[0].start, 0, accuracy: 0.000001)
        XCTAssertEqual(after[0].end, 6, accuracy: 0.000001)

        let layout = CompositionBuilder.timelineLayout(for: project.snapshot())
        XCTAssertEqual(layout.count, after.count)
        for i in after.indices {
            XCTAssertEqual(after[i].start, layout[i].start, accuracy: 0.000001)
            XCTAssertEqual(after[i].end, layout[i].end, accuracy: 0.000001)
        }
    }

    private func assertOptionalTime(_ actual: Double?, _ expected: Double?,
        file: StaticString = #filePath,
        line: UInt = #line) {
        switch (actual, expected) {
            case let (.some(a), .some(b)):
            XCTAssertEqual(a, b, accuracy: 0.000001, file: file, line: line)
            case (.none, .none):
            break
            default:
            XCTFail("Unexpected source time visibility", file: file, line: line)
        }
    }
}
