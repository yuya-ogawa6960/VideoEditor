import XCTest
@testable import VideoEditor

final class UX1SettingsAndQualityTests: XCTestCase {
    func testPersonalKeyRejectsEmptyClipboardTextLinksAndJoinedKeys() {
        for value in ["", "  ", "sk-", "https://platform.openai.com/", "sk-abc def", "sk-abc\nsk-xyz"] {
            XCTAssertNil(UX1TranscriptionKey.normalized(value))
        }
    }

    func testPersonalKeyKeepsDifferentPrefixesAndTrimsEdges() {
        for key in ["sk-dummy", "sk-proj-test_1", "sk-svcacct-test-2"] {
            XCTAssertEqual(UX1TranscriptionKey.normalized("  " + key + "\n"), key)
        }
    }

    func testSavingKeyShowsDifferentGuidanceWhenStillUsingPoints() {
        XCTAssertNotEqual(UX1TranscriptionKey.savedMessage(usesPoints: true),
                          UX1TranscriptionKey.savedMessage(usesPoints: false))
    }

    private func project(burnIn: Bool) -> ProjectSnapshot {
        var canvas = CanvasSettings()
        canvas.burnInSubtitles = burnIn
        return ProjectSnapshot(clips: [], subtitles: [SubtitleCue(start: 0, end: 1, text: "字幕")],
                               subtitleStyle: SubtitleStyle.starter, audio: AudioSettings(), canvas: canvas)
    }

    func testReviewChecksSubtitlesWithoutChangingTheOriginal() {
        let original = project(burnIn: false)
        let urls = [URL(fileURLWithPath: "/tmp/review.mp4")]
        let source = ExportSource(projectID: nil, snapshot: original, variant: .review(number: 2))
        let copy = VM2Quality.inspectionSnapshot(original, urls: urls, outputURLs: urls, source: source)
        XCTAssertTrue(copy.canvas.burnInSubtitles)
        XCTAssertFalse(original.canvas.burnInSubtitles)
        XCTAssertEqual(copy.subtitles.map { $0.text }, original.subtitles.map { $0.text })
    }

    func testNormalExportAndUnrelatedReviewKeepOriginalSettings() {
        let urls = [URL(fileURLWithPath: "/tmp/video.mp4")]
        for setting in [false, true] {
            let original = project(burnIn: setting)
            let source = ExportSource(projectID: nil, snapshot: original)
            XCTAssertEqual(VM2Quality.inspectionSnapshot(original, urls: urls, outputURLs: urls, source: source), original)
            let other = ExportSource(projectID: nil, snapshot: original, variant: .review(number: 1))
            let reviewURLs = [URL(fileURLWithPath: "/tmp/other.mp4")]
            XCTAssertEqual(VM2Quality.inspectionSnapshot(original, urls: urls, outputURLs: reviewURLs, source: other), original)
        }
    }
}
