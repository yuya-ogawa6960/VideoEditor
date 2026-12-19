import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

@MainActor
final class VideoPatternUpdateTests: XCTestCase {

    private func clip() -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/pattern-update.mov"),
            duration: 30,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: "source"
        )
    }

    private func snapshot() -> ProjectSnapshot {
        ProjectSnapshot(
            clips: [clip()],
            subtitles: [],
            subtitleStyle: SubtitleStyle(),
            audio: AudioSettings(),
            canvas: CanvasSettings()
        )
    }

    /// 型で作った直後の作品(記録つき)
    private func made(with pattern: VideoPattern, from source: ProjectSnapshot) -> ProjectSnapshot {
        var result = source
        var report = AutoEditReport(
            original: source,
            recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        )
        VideoPatternRules.stamp(&report, pattern: pattern, previousID: nil, result: result)
        result.autoEditReport = report
        return result
    }

    func testStampRecordsTheStyleAndCarriesItOver() throws {
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "型")
        let project = made(with: pattern, from: base)

        let recipe = try XCTUnwrap(project.autoEditReport?.recipe)
        XCTAssertEqual(recipe.patternID, pattern.id)
        XCTAssertNotNil(VideoPatternObservation.decode(recipe.patternStart))
        XCTAssertTrue(VideoPatternHistoryRules.usedPattern(project))

        // 直しの依頼(型なし)でも、前の型の記録を引き継ぐ
        var again = AutoEditReport(
            original: base,
            recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        )
        VideoPatternRules.stamp(&again, pattern: nil, previousID: pattern.id, result: base)
        XCTAssertEqual(again.recipe?.patternID, pattern.id)

        // 型を使っていない作品には何も書かない
        var plain = AutoEditReport(
            original: base,
            recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        )
        VideoPatternRules.stamp(&plain, pattern: nil, previousID: nil, result: base)
        XCTAssertNil(plain.recipe?.patternID)
        XCTAssertNil(plain.recipe?.patternStart)
    }

    func testNothingIsOfferedWhenNothingWasChanged() {
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "型")
        let project = made(with: pattern, from: base)

        XCTAssertTrue(VideoPatternUpdate.items(
            snapshot: project, projectID: UUID(), pattern: pattern
        ).isEmpty)

        // 型を使っていない作品でも出さない
        XCTAssertTrue(VideoPatternUpdate.items(
            snapshot: base, projectID: UUID(), pattern: pattern
        ).isEmpty)
    }

    func testChangedItemsAreOfferedAndMergedOnlyWhenChosen() {
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "型")
        var project = made(with: pattern, from: base)

        project.subtitleStyle.sizeRatio += 0.02
        for i in project.clips.indices {
            project.clips[i].filter.adjustments.brightness += 0.2
        }

        let items = VideoPatternUpdate.items(
            snapshot: project, projectID: UUID(), pattern: pattern
        )
        XCTAssertEqual(items, [.subtitle, .color])

        // 字幕だけ選ぶと、色は型のまま
        let onlyCaption = VideoPatternUpdate.merged(pattern, from: project, items: [.subtitle])
        XCTAssertEqual(
            Double(onlyCaption.subtitle.value.sizeRatio),
            Double(project.subtitleStyle.sizeRatio),
            accuracy: 0.0001
        )
        XCTAssertEqual(onlyCaption.color, pattern.color)
        XCTAssertEqual(onlyCaption.id, pattern.id)
        XCTAssertEqual(onlyCaption.name, pattern.name)

        // 取り込んだ項目は、もう出さない
        let both = VideoPatternUpdate.merged(pattern, from: project, items: [.subtitle, .color])
        XCTAssertTrue(VideoPatternUpdate.items(
            snapshot: project, projectID: UUID(), pattern: both
        ).isEmpty)
    }

    func testCaptionOnlyStylesNeverTakeColourOrMusic() {
        let base = snapshot()
        var pattern = VideoPattern(source: base, name: "型")
        pattern.captionOnly = true
        var project = made(with: pattern, from: base)

        project.subtitleStyle.sizeRatio += 0.02
        for i in project.clips.indices {
            project.clips[i].filter.adjustments.brightness += 0.2
        }
        project.audio.bgmURL = URL(fileURLWithPath: "/tmp/other-song.mp3")

        XCTAssertEqual(
            VideoPatternUpdate.items(snapshot: project, projectID: UUID(), pattern: pattern),
            [.subtitle]
        )
    }

    func testADifferentSongIsOffered() {
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "型")
        var project = made(with: pattern, from: base)
        project.audio.bgmURL = URL(fileURLWithPath: "/tmp/other-song.mp3")

        let items = VideoPatternUpdate.items(
            snapshot: project, projectID: UUID(), pattern: pattern
        )
        XCTAssertTrue(items.contains(.song))
        XCTAssertTrue(items.contains(.music))

        let song = VideoPatternSong(file: "x.mp3", name: "Song", start: 0)
        let next = VideoPatternUpdate.merged(pattern, from: project, items: [.song], song: song)
        XCTAssertEqual(next.song, song)
        XCTAssertTrue(next.music.enabled)
        XCTAssertEqual(next.settings.wantsMusic, true)
    }

    func testUpdatedItemsWinOverOlderPreferences() {
        var accepted = PatternPreferences()
        accepted.size = 0.05
        accepted.volume = 0.3
        accepted.pace = "fast"

        let cleared = VideoPatternUpdate.cleared(accepted, items: [.subtitle])
        XCTAssertNil(cleared.size)
        XCTAssertEqual(cleared.volume, 0.3)
        XCTAssertEqual(cleared.pace, "fast")

        var noMusic = PatternPreferences()
        noMusic.music = false
        XCTAssertNil(VideoPatternUpdate.cleared(noMusic, items: [.song]).music)
    }

    func testSaveReplacesTheStoredStyleAndKeepsItsName() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-style-update-" + UUID().uuidString)
            .appendingPathComponent("v1.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let suite = "vm-style-update-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = VideoPatternStore(file: file)
        let base = snapshot()
        let pattern = VideoPattern(source: base, name: "いつもの")
        try store.add(pattern, tier: .pro)

        var choice = PatternChoice()
        choice.accepted.size = 0.05
        choice.save(pattern.id, defaults: defaults)

        var project = made(with: pattern, from: base)
        project.subtitleStyle.sizeRatio += 0.02

        let saved = try VideoPatternUpdater.save(
            patternID: pattern.id,
            snapshot: project,
            items: [.subtitle],
            store: store,
            defaults: defaults
        )
        XCTAssertEqual(saved.name, "いつもの")

        let reloaded = VideoPatternStore(file: file)
        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertEqual(
            Double(try XCTUnwrap(reloaded.items.first).subtitle.value.sizeRatio),
            Double(project.subtitleStyle.sizeRatio),
            accuracy: 0.0001
        )
        XCTAssertNil(PatternChoice.read(pattern.id, defaults: defaults).accepted.size)

        XCTAssertThrowsError(try VideoPatternUpdater.save(
            patternID: UUID(), snapshot: project, items: [.subtitle],
            store: store, defaults: defaults
        ))
    }
}
