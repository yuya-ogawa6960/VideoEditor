import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class VideoPatternHistoryTests: XCTestCase {

    private func clip() -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/pattern-source.mov"),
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

    private func recipe(
        patternID: UUID,
        before: ProjectSnapshot
    ) -> AutoEditReport.Recipe {
        var value = AutoEditReport.Recipe(
            settings: AutoEditSettings(),
            order: "",
            keeps: []
        )

        value.patternID = patternID
        value.patternStart = VideoPatternObservation(
            snapshot: before,
            settings: value.settings
        ).encoded

        return value
    }

    private func makeChange(
        patternID: UUID,
        projectID: UUID
    ) -> VideoPatternChange {
        let start = snapshot()

        var final = start
        final.subtitleStyle.sizeRatio = 0.07

        return VideoPatternChange(
            projectID: projectID,
            patternID: patternID,
            before: VideoPatternObservation(
                snapshot: start,
                settings: AutoEditSettings()
            ),
            after: VideoPatternObservation(
                snapshot: final,
                settings: AutoEditSettings()
            ),
            cutKinds: [],
            restoredKinds: [],
            exportedAt: Date()
        )
    }

    func testCannotStartWithoutMaterial() {
        XCTAssertFalse(
            VideoPatternRules.canStart(
                hasPattern: true,
                clipCount: 0,
                importing: false,
                loading: false,
                busy: false,
                unreadable: false
            )
        )
    }

    func testCannotStartDuringImportOrLoading() {
        for flags in [
            (true, false, false, false),
            (false, true, false, false),
            (false, false, true, false),
            (false, false, false, true)
        ] {
            XCTAssertFalse(
                VideoPatternRules.canStart(
                    hasPattern: true,
                    clipCount: 3,
                    importing: flags.0,
                    loading: flags.1,
                    busy: flags.2,
                    unreadable: flags.3
                )
            )
        }
    }

    func testCanStartAfterImport() {
        XCTAssertTrue(
            VideoPatternRules.canStart(
                hasPattern: true,
                clipCount: 1,
                importing: false,
                loading: false,
                busy: false,
                unreadable: false
            )
        )
    }

    func testNoPatternDoesNotChangeProject() {
        let original = snapshot()

        let prepared = VideoPatternRules.prepared(
            original,
            pattern: nil
        )

        let final = VideoPatternRules.finished(
            original,
            pattern: nil,
            settings: AutoEditSettings()
        )

        XCTAssertEqual(original, prepared)
        XCTAssertEqual(original, final)
    }

    func testClipAndFollowUpDoNotApplyNewPattern() {
        let item = VideoPattern(source: snapshot(), name: "test")

        XCTAssertTrue(
            VideoPatternRules.shouldUse(
                pattern: item,
                onlyClipID: nil,
                isFollowUp: false
            )
        )

        XCTAssertFalse(
            VideoPatternRules.shouldUse(
                pattern: item,
                onlyClipID: UUID(),
                isFollowUp: false
            )
        )

        XCTAssertFalse(
            VideoPatternRules.shouldUse(
                pattern: item,
                onlyClipID: nil,
                isFollowUp: true
            )
        )
    }

    func testNewMaterialUsesItsOwnAutomaticLength() {
        let item = VideoPattern(source: snapshot(), name: "test")

        let value = VideoPatternRules.settings(
            pattern: item,
            footage: 120,
            vertical: true
        )

        XCTAssertEqual(
            value.targetDuration,
            AutoEditSettings.automaticTarget(
                footage: 120,
                vertical: true
            )
        )

        XCTAssertNil(value.planHints)
        XCTAssertTrue(value.titleText.isEmpty)
    }

    func testMusicVolumeRestoredAfterBuild() {
        var reference = snapshot()

        reference.audio.bgmURL = URL(
            fileURLWithPath: "/tmp/old.m4a"
        )
        reference.audio.bgmVolume = 0.19

        let item = VideoPattern(source: reference, name: "test")

        var completed = snapshot()
        completed.audio.bgmURL = URL(
            fileURLWithPath: "/tmp/new.m4a"
        )
        completed.audio.bgmVolume = 0.72

        let final = VideoPatternRules.finished(
            completed,
            pattern: item,
            settings: item.settingsForNewMaterial()
        )

        XCTAssertEqual(final.audio.bgmVolume, 0.19, accuracy: 0.001)
        XCTAssertEqual(final.audio.bgmURL, completed.audio.bgmURL)
    }

    func testMusicOffDoesNotAddOldMusic() {
        var reference = snapshot()
        reference.audio.bgmURL = URL(
            fileURLWithPath: "/tmp/old.m4a"
        )

        let pattern = VideoPattern(source: reference, name: "test")
        var settings = pattern.settingsForNewMaterial()
        settings.wantsMusic = false

        let result = VideoPatternRules.finished(
            snapshot(),
            pattern: pattern,
            settings: settings
        )

        XCTAssertNil(result.audio.bgmURL)
    }

    func testObservationRoundTrip() throws {
        let value = VideoPatternObservation(
            snapshot: snapshot(),
            settings: AutoEditSettings()
        )

        let data = try XCTUnwrap(value.encoded)

        XCTAssertEqual(
            VideoPatternObservation.decode(data),
            value
        )
    }

    func testInvalidObservationDoesNotCrash() {
        XCTAssertNil(VideoPatternObservation.decode(nil))

        XCTAssertNil(
            VideoPatternObservation.decode(Data("broken".utf8))
        )
    }

    func testNormalProjectHasNoPatternHistory() {
        let project = snapshot()

        XCTAssertFalse(
            VideoPatternHistoryRules.usedPattern(project)
        )

        XCTAssertNil(
            VideoPatternHistoryRules.change(
                snapshot: project,
                projectID: UUID()
            )
        )
    }

    func testOldRecipeWithoutPatternDecodes() throws {
        let old = AutoEditReport.Recipe(
            settings: AutoEditSettings(),
            order: "previous",
            keeps: []
        )

        let data = try JSONEncoder().encode(old)
        let value = try JSONDecoder().decode(
            AutoEditReport.Recipe.self,
            from: data
        )

        XCTAssertNil(value.patternID)
        XCTAssertNil(value.patternStart)
        XCTAssertEqual(value.order, "previous")
    }

    func testPatternSurvivesRecipeRoundTrip() throws {
        let id = UUID()
        let original = recipe(patternID: id, before: snapshot())

        let data = try JSONEncoder().encode(original)
        let loaded = try JSONDecoder().decode(
            AutoEditReport.Recipe.self,
            from: data
        )

        XCTAssertEqual(loaded.patternID, id)
        XCTAssertEqual(loaded.patternStart, original.patternStart)
    }

    func testChangedSubtitleIsRecorded() throws {
        let before = snapshot()
        let id = UUID()

        var after = before
        after.subtitleStyle.sizeRatio = 0.065
        after.autoEditReport = AutoEditReport(
            original: before,
            recipe: recipe(patternID: id, before: before)
        )

        let result = try XCTUnwrap(
            VideoPatternHistoryRules.change(
                snapshot: after,
                projectID: UUID()
            )
        )

        XCTAssertTrue(result.changedFields.contains("subtitleSize"))
        XCTAssertEqual(result.patternID, id)
    }

    func testUndoneChangeIsNotRecorded() throws {
        let before = snapshot()
        let id = UUID()

        var after = before
        after.subtitleStyle.sizeRatio = 0.07
        after.subtitleStyle = before.subtitleStyle

        after.autoEditReport = AutoEditReport(
            original: before,
            recipe: recipe(patternID: id, before: before)
        )

        let result = try XCTUnwrap(
            VideoPatternHistoryRules.change(
                snapshot: after,
                projectID: UUID()
            )
        )

        XCTAssertFalse(
            result.changedFields.contains("subtitleSize")
        )
    }

    func testRepeatedExportCountsOnlyOnce() {
        let patternID = UUID()
        let projectID = UUID()

        let first = makeChange(
            patternID: patternID,
            projectID: projectID
        )

        let second = makeChange(
            patternID: patternID,
            projectID: projectID
        )

        let result = VideoPatternHistoryRules.replacing(
            [first],
            with: second
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first, second)
    }

    func testOnlyTenProjectsAreRetained() {
        let patternID = UUID()
        var values: [VideoPatternChange] = []

        for _ in 0..<15 {
            let next = makeChange(
                patternID: patternID,
                projectID: UUID()
            )

            values = VideoPatternHistoryRules.replacing(
                values,
                with: next
            )
        }

        XCTAssertEqual(values.count, 10)
        XCTAssertEqual(Set(values.map(\.projectID)).count, 10)
    }

    func testDifferentPatternsAreNotMixed() {
        let first = makeChange(
            patternID: UUID(),
            projectID: UUID()
        )

        let second = makeChange(
            patternID: UUID(),
            projectID: UUID()
        )

        let result = VideoPatternHistoryRules.replacing(
            [first],
            with: second
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.patternID, second.patternID)
    }

    func testRestoredReasonDoesNotDependOnDisplayText() {
        let source = snapshot()
        let original = source.clips[0]

        var saved = recipe(patternID: UUID(), before: source)

        saved.restoredKeeps = [
            AutoEditShotHint(
                clipID: original.id,
                start: 5,
                end: 8
            )
        ]

        let report = AutoEditReport(
            original: source,
            reasons: [
                AutoEditReport.Reason(
                    clip: 0,
                    start: 5,
                    end: 8,
                    text: "Different language",
                    kind: "silence"
                ),
                AutoEditReport.Reason(
                    clip: 0,
                    start: 10,
                    end: 12,
                    text: "古い理由"
                )
            ],
            recipe: saved
        )

        let result = VideoPatternHistoryRules.kinds(
            report: report,
            current: source.clips
        )

        XCTAssertEqual(result.cut, ["silence"])
        XCTAssertEqual(result.restored, ["silence"])
    }

    func testRestoredThenDeletedIsNotCounted() {
        let source = snapshot()
        let original = source.clips[0]

        var saved = recipe(patternID: UUID(), before: source)

        saved.restoredKeeps = [
            AutoEditShotHint(
                clipID: original.id,
                start: 5,
                end: 8
            )
        ]

        let report = AutoEditReport(
            original: source,
            reasons: [
                AutoEditReport.Reason(
                    clip: 0,
                    start: 5,
                    end: 8,
                    text: "test",
                    kind: "retake"
                )
            ],
            recipe: saved
        )

        var shortened = original
        shortened.endTime = 4

        let result = VideoPatternHistoryRules.kinds(
            report: report,
            current: [shortened]
        )

        XCTAssertEqual(result.cut, ["retake"])
        XCTAssertTrue(result.restored.isEmpty)
    }

    @MainActor
    func testRemoveHistory() throws {
        let suite = "VideoPatternTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))

        defer {
            defaults.removePersistentDomain(forName: suite)
        }

        let id = UUID()
        let key = "vm.pattern.history.v1." + id.uuidString

        let item = makeChange(
            patternID: id,
            projectID: UUID()
        )

        defaults.set(
            try JSONEncoder().encode([item]),
            forKey: key
        )

        XCTAssertEqual(
            VideoPatternHistory.records(
                for: id,
                defaults: defaults
            ).count,
            1
        )

        VideoPatternHistory.remove(
            patternID: id,
            defaults: defaults
        )

        XCTAssertTrue(
            VideoPatternHistory.records(
                for: id,
                defaults: defaults
            ).isEmpty
        )
    }
}
