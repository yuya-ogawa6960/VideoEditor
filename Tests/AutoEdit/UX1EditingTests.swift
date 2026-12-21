import Foundation
import XCTest
@testable import VideoEditor

final class UX1EditingTests: XCTestCase {
    private func cue(_ text: String) -> SubtitleCue {
        SubtitleCue(start: 0, end: 1, text: text)
    }

    func testOnlyTheActualVisibleNeighborMayBeJoined() {
        let a = cue("a"), b = cue("b"), c = cue("c")
        let all = [a, b, c]
        XCTAssertTrue(SubtitleEditorView.visibleMergeSources(in: all, visibleIDs: [a.id, c.id]).isEmpty)
        XCTAssertEqual(SubtitleEditorView.visibleMergeSources(in: all, visibleIDs: [b.id, c.id]), [b.id])
        XCTAssertEqual(SubtitleEditorView.visibleMergeSources(in: all, visibleIDs: [a.id, b.id, c.id]), [a.id, b.id])
        XCTAssertTrue(SubtitleEditorView.visibleMergeSources(in: [], visibleIDs: []).isEmpty)
    }

    func testInlineLineBreakKeepsBeforeTextAcrossKeystrokesButNotReplacedRows() {
        var a = cue("今日は晴れです")
        let first = VM2LineMemory.InlineEdit(previous: nil, cue: a, after: "今日は晴れ")
        a.text = first.after
        let second = VM2LineMemory.InlineEdit(previous: first, cue: a, after: "今日は晴れ\nです")
        XCTAssertEqual(second.before, "今日は晴れです")
        XCTAssertFalse(second.matches(a))
        a.text = second.after
        XCTAssertTrue(second.matches(a))
        var memory = VM2LineMemory()
        memory.learn(a.id, second.before, a.text)
        XCTAssertEqual(memory.samples.first?.width, 5)
        let other = cue(a.text)
        XCTAssertFalse(second.matches(other))
        a.text = "別の文"
        XCTAssertEqual(VM2LineMemory.InlineEdit(previous: second, cue: a, after: "別").before, "別の文")
    }

    @MainActor func testOnlyPartialDropNeedsConfirmationAndPreservesOrder() throws {
        let files = ["b", "a"].map { URL(fileURLWithPath: "/tmp/" + $0) }
        XCTAssertNil(ProjectLibraryView.PartialDrop(requested: 2, loaded: []))
        XCTAssertNil(ProjectLibraryView.PartialDrop(requested: 2, loaded: files))
        let batch = try XCTUnwrap(ProjectLibraryView.PartialDrop(requested: 4, loaded: files))
        XCTAssertEqual(batch.urls, files)
        XCTAssertEqual(batch.missing, 2)
    }

    func testSkipOnlyTheFirstFreeMethodSelection() {
        var talk = AutoEditTalk(request: "依頼")
        XCTAssertTrue(talk.skipMethodSelection(aiAvailable: false))
        XCTAssertFalse(talk.skipMethodSelection(aiAvailable: true))
        talk.isFollowUp = true
        XCTAssertFalse(talk.skipMethodSelection(aiAvailable: false))
        XCTAssertFalse(talk.skipMethodSelection(aiAvailable: true))
    }

    func testProtectionAndOriginalHaveDifferentNotices() {
        XCTAssertNotEqual(AutoEditTalk.rebuildNotice(protecting: true),
                          AutoEditTalk.rebuildNotice(protecting: false))
    }

    @MainActor func testOnlyAIWaitHidesFraction() {
        var p = ClipFXProgress(title: "作成", fraction: 0.22, robot: .workshop)
        XCTAssertEqual(AutoEditSheetView.displayProgress(p, ai: false), p)
        XCTAssertNil(AutoEditSheetView.displayProgress(p, ai: true).fraction)
        p.fraction = 0.2
        XCTAssertEqual(AutoEditSheetView.displayProgress(p, ai: true).fraction, 0.2)
        p.fraction = 0.4
        XCTAssertEqual(AutoEditSheetView.displayProgress(p, ai: true), p)
    }

    func testSelectedWindowUsesOnlyItsPlaybackTime() {
        var selection = VM3Window()
        selection.lower = 0.25
        selection.upper = 0.75
        XCTAssertEqual(selection.duration(80), 80)
        selection.active = true
        XCTAssertEqual(selection.duration(80), 40)
        selection.upper = 0.5
        XCTAssertEqual(selection.duration(80), 20)
    }

    @MainActor func testSeriesSeparatesWriteAndReadFailures() {
        XCTAssertTrue(VM3Series.saveFailed(CocoaError(.fileWriteUnknown)))
        XCTAssertTrue(VM3Series.saveFailed(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertFalse(VM3Series.saveFailed(CocoaError(.fileReadUnknown)))
    }

    @MainActor func testReportSkipsAbsentOrOverriddenPreferences() {
        var p = PatternPreferences()
        var result = EditorProject().snapshot()
        var settings = AutoEditSettings()
        p.size = Double(result.subtitleStyle.sizeRatio)
        p.music = true
        p.volume = 0.3
        p.length = 30
        p.keepRetakes = true
        settings.automaticLength = false
        settings.targetDuration = 30
        settings.cutRetakes = true
        XCTAssertTrue(p.matchingResult(result, settings: settings, seconds: 48).fields.isEmpty)
        result.subtitles = [cue("話")]
        settings.cutRetakes = false
        let matched = p.matchingResult(result, settings: settings, seconds: 30)
        XCTAssertEqual(Set(matched.fields), [.size, .length, .retakes])
        result.subtitleStyle.sizeRatio += 0.01
        settings.targetDuration = 40
        XCTAssertEqual(p.matchingResult(result, settings: settings, seconds: 30).fields, [.retakes])
        XCTAssertEqual(p.length, 30)
    }

    @MainActor func testSeriesVolumeUsesAllMusicAndNoNarrationAndHonorsNoMusic() {
        let url = URL(fileURLWithPath: "/tmp/vol.m4a")
        var result = EditorProject().snapshot()
        result.audio.bgmURL = url
        result.audio.bgmVolume = 0.7
        var second = NarrationClip(url: url, name: "曲", start: 0, duration: 1)
        second.isMusic = true
        second.volume = 0.6
        var voice = NarrationClip(url: url, name: "声", start: 0, duration: 1)
        voice.volume = 0.8
        result.narration = [second, voice]
        var p = PatternPreferences()
        p.volume = 0.25
        var settings = AutoEditSettings()
        settings.wantsMusic = false
        let original = result
        p.applyPreferredVolume(to: &result, settings: settings)
        XCTAssertEqual(result, original)
        settings.wantsMusic = true
        XCTAssertTrue(p.matchingResult(result, settings: settings, seconds: 10).fields.isEmpty)
        p.applyPreferredVolume(to: &result, settings: settings)
        XCTAssertEqual(result.audio.bgmVolume, 0.25)
        XCTAssertEqual(result.narration.map(\.volume), [0.25, 0.8])
        XCTAssertEqual(p.matchingResult(result, settings: settings, seconds: 10).fields, [.volume])
    }
}
