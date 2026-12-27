import XCTest
@testable import VideoEditor

/// 途中を切る・トリミングする・消すときに、上に置いた部品が付いて行くこと(TimelineRipple)
final class TimelineRippleTests: XCTestCase {

    private func clip(_ name: String) -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: 10, naturalSize: CGSize(width: 1080, height: 1920),
             preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: name)
    }

    /// 10 秒の動画 3 つに、短いものを 12 秒と 25 秒に
    private func project() -> EditorProject {
        let project = EditorProject()
        project.clips = [clip("a"), clip("b"), clip("c")]
        project.narration = [12.0, 25].map {
            NarrationClip(url: URL(fileURLWithPath: "/tmp/tick.m4a"), name: "チッ", start: $0, duration: 0.06)
        }
        project.textClips = [TextClip(text: "!", start: 12, duration: 0.1)]
        return project
    }

    private func check(_ project: EditorProject, sounds: [Double], text: Double?, _ message: String, line: UInt = #line) {
        XCTAssertEqual(project.narration.count, sounds.count, message, line: line)
        for (sound, start) in zip(project.narration, sounds) {
            XCTAssertEqual(sound.start, start, accuracy: 0.001, message, line: line)
            XCTAssertEqual(sound.duration, 0.06, accuracy: 0.001, message, line: line)
        }
        XCTAssertEqual(project.textClips.count, text == nil ? 0 : 1, message, line: line)
        if let text { XCTAssertEqual(project.textClips.first?.start ?? -1, text, accuracy: 0.001, message, line: line) }
    }

    /// もともと短い効果音や文字は、離れた所を切っても消えない(前は、0.2 秒より短いものが作品じゅうから消えていた)
    func testShortItemsSurviveACutElsewhere() {
        let cut = project()
        cut.removeTimelineRange(from: 2, to: 4)
        check(cut, sounds: [10, 23], text: 10, "途中を切る")
        cut.removeTimelineRange(from: 9.9, to: 10.2)
        check(cut, sounds: [22.7], text: nil, "効果音の所を切る")

        let trimmed = project()
        let layout = trimmed.captureClipLayout()
        trimmed.clips[0].endTime = 6
        trimmed.rippleTimelineItems(from: layout)
        check(trimmed, sounds: [8, 21], text: 8, "トリミング")

        let removed = project()
        removed.removeClip(id: removed.clips[0].id)
        check(removed, sounds: [2, 15], text: 2, "クリップを消す")
    }

    /// 切り口に少しだけ残った切れ端は、今までどおり消える
    func testLeftoversAreStillRemoved() {
        let project = self.project()
        project.narration = [NarrationClip(url: URL(fileURLWithPath: "/tmp/voice.m4a"), name: "声", start: 5, duration: 3)]
        project.removeTimelineRange(from: 5.1, to: 9)
        XCTAssertTrue(project.narration.isEmpty)
        XCTAssertTrue(EditorProject.keepsItem(0.3, original: 3))
        XCTAssertFalse(EditorProject.keepsItem(0.1, original: 3))
        XCTAssertTrue(EditorProject.keepsItem(0.06, original: 0.06))
        XCTAssertFalse(EditorProject.keepsItem(0.03, original: 0.06))
        XCTAssertFalse(EditorProject.keepsItem(0, original: 0))
    }

    /// 動きを付けた写真・ロゴ: 途中を切っても、終わりの動きまで最後に届く(前は、動きの途中で終わった)
    func testAPictureFinishesItsMotionAfterACut() throws {
        let project = self.project()
        func overlay(isImage: Bool) -> OverlayClip {
            var item = OverlayClip(url: URL(fileURLWithPath: "/tmp/logo.png"), isImage: isImage, name: "logo", naturalSize: CGSize(width: 100, height: 100),
                                   preferredTransform: .identity, sourceDuration: 3600, start: 2, duration: 6)
            item.keyframes = [Keyframe(time: 0, center: NormalizedPoint(x: 0.2, y: 0.5), easing: .linear),
                              Keyframe(time: 6, center: NormalizedPoint(x: 0.8, y: 0.5), easing: .linear)]
            return item
        }
        project.overlays = [overlay(isImage: true), overlay(isImage: false)]
        project.removeTimelineRange(from: 4, to: 6)
        func x(_ item: OverlayClip, _ time: Double) -> Double {
            KeyframeInterpolator.value(at: time, keyframes: item.keyframes,
                                       fallback: KeyframeInterpolator.Value(center: .center, scale: 1, rotation: 0, opacity: 1)).center.x
        }
        let picture = try XCTUnwrap(project.overlays.first { $0.isImage }), movie = try XCTUnwrap(project.overlays.first { !$0.isImage })
        XCTAssertEqual(picture.duration, 4, accuracy: 0.001)
        XCTAssertEqual(x(picture, 1), 0.3, accuracy: 0.01)
        XCTAssertEqual(x(picture, 3), 0.7, accuracy: 0.01)
        XCTAssertEqual(x(picture, 4), 0.8, accuracy: 0.01)
        // 重ねた動画は中身が続いているので、動きも変えない
        XCTAssertEqual(movie.duration, 4, accuracy: 0.001)
        XCTAssertEqual(x(movie, 3), 0.5, accuracy: 0.01)
    }
}
