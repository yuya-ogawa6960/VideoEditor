import XCTest
import UIKit
@testable import VideoEditor

final class AllColorMatchTests: XCTestCase {
    private typealias Plan = AllColorMatchPlan

    private func clip(
        _ name: String,
        start: Double = 0,
        end: Double = 10
    ) -> Clip {
        var c = Clip(
            url: URL(fileURLWithPath: "/tmp/\(name).mov"),
            duration: 1000,
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: name
        )
        c.startTime = start
        c.endTime = end
        return c
    }

    private func values() -> Plan.Values {
        var a = ColorAdjustments()
        a.brightness = 0.18
        a.contrast = 1.21
        a.saturation = 0.81
        a.temperature = -0.27
        return Plan.Values(a)
    }

    private func stats(_ luma: Float) -> ScopeAnalyzer.ColorStatistics {
        ScopeAnalyzer.ColorStatistics(
            meanLuma: luma,
            lumaStdDev: 0.15,
            meanSaturation: 0.4,
            warmth: 0.1,
            darkFraction: 0,
            brightFraction: 0
        )
    }

    func testTwoHundredCutsMakeOneGroup() throws {
        let reference = clip("A")
        let cuts = (0..<200).map { i -> Clip in
            var c = clip("B", start: Double(i), end: Double(i + 1))
            c.filter.adjustments.brightness = Double(i % 5) * 0.05
            c.filter.adjustments.contrast = i.isMultiple(of: 2) ? 0.8 : 1.2
            c.filter.adjustments.saturation = i.isMultiple(of: 3) ? 0.7 : 1.1
            c.filter.adjustments.temperature = Double(i % 4) * 0.1
            return c
        }

        let plan = try XCTUnwrap(Plan(
                clips: [reference] + cuts,
                referenceID: reference.id
            ))

        XCTAssertEqual(plan.groups.count, 2)
        XCTAssertEqual(plan.groupsToMeasure.count, 1)
        XCTAssertEqual(plan.groupsToMeasure.first?.ids.count, 200)

        let group = try XCTUnwrap(plan.groupsToMeasure.first)
        let result = try XCTUnwrap(plan.applying(
                [group.key: values()],
                to: [reference] + cuts
            ))

        XCTAssertEqual(result.changedCount, 200)
        XCTAssertEqual(result.clips[0], reference)

        for c in result.clips.dropFirst() {
            XCTAssertEqual(Plan.Values(c.filter.adjustments), values())
        }
    }

    func testDifferentSettingsMakeDifferentGroups() throws {
        let reference = clip("A")
        let base = clip("B")
        var exposure = base.duplicated()
        exposure.filter.adjustments.exposure = 0.5

        var highlights = base.duplicated()
        highlights.filter.adjustments.highlights = 0.2

        var shadows = base.duplicated()
        shadows.filter.adjustments.shadows = -0.3

        var sharpness = base.duplicated()
        sharpness.filter.adjustments.sharpness = 0.4

        var preset = base.duplicated()
        preset.filter.preset = .mono

        var intensity = preset.duplicated()
        intensity.filter.intensity = 0.6

        var hsl = base.duplicated()
        hsl.filter.hsl.bands[2].hue = 0.3

        var lut = base.duplicated()
        lut.filter.lutFileName = "sample.cube"

        var lutIntensity = lut.duplicated()
        lutIntensity.filter.lutIntensity = 0.4

        let targets = [
            base, exposure, highlights, shadows, sharpness,
            preset, intensity, hsl, lut, lutIntensity
        ]
        let plan = try XCTUnwrap(Plan(
                clips: [reference] + targets,
                referenceID: reference.id
            ))

        XCTAssertEqual(plan.groupsToMeasure.count, targets.count)
    }

    func testLongestTrimmedClipIsRepresentative() throws {
        let reference = clip("A")
        let short = clip("B", start: 2, end: 4)
        let long = clip("B", start: 30, end: 50)
        let middle = clip("B", start: 70, end: 78)

        let plan = try XCTUnwrap(Plan(
                clips: [reference, short, long, middle],
                referenceID: reference.id
            ))

        XCTAssertEqual(plan.groupsToMeasure.count, 1)
        let representative = try XCTUnwrap(
            plan.groupsToMeasure.first?.representative
        )
        XCTAssertEqual(representative.id, long.id)
        XCTAssertEqual((representative.startTime + representative.endTime) / 2, 40)
    }

    func testEqualLengthUsesFirstClip() throws {
        let reference = clip("A")
        let first = clip("B", start: 10, end: 15)
        let second = clip("B", start: 40, end: 45)

        let plan = try XCTUnwrap(Plan(
                clips: [reference, first, second],
                referenceID: reference.id
            ))

        XCTAssertEqual(plan.groupsToMeasure.first?.representative.id, first.id)
    }

    func testReferenceGroupCopiesExactlyWithoutRounding() throws {
        var reference = clip("A", start: 10, end: 12)
        reference.filter.adjustments.brightness = 0.12345
        reference.filter.adjustments.contrast = 1.115
        reference.filter.adjustments.saturation = 0.879
        reference.filter.adjustments.temperature = -0.333
        reference.filter.adjustments.exposure = 0.6

        var other = reference.duplicated()
        other.startTime = 20
        other.endTime = 60
        other.filter.adjustments.brightness = 0
        other.filter.adjustments.contrast = 1
        other.filter.adjustments.saturation = 1
        other.filter.adjustments.temperature = 0

        let plan = try XCTUnwrap(Plan(
                clips: [reference, other],
                referenceID: reference.id
            ))

        XCTAssertTrue(plan.groupsToMeasure.isEmpty)

        let result = try XCTUnwrap(plan.applying(
                [:], to: [reference, other]
            ))

        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(result.clips[0], reference)
        XCTAssertEqual(result.clips[1].filter, reference.filter)
        XCTAssertEqual(result.clips[1].startTime, 20)
        XCTAssertEqual(result.clips[1].endTime, 60)
    }

    func testPreservesAllOtherAdjustmentsAndSkippedGroups() throws {
        let reference = clip("A")
        var target = clip("B")
        target.filter.preset = .mono
        target.filter.intensity = 0.71
        target.filter.lutFileName = "example.cube"
        target.filter.lutIntensity = 0.72
        target.filter.hsl.bands[3].saturation = 0.25
        target.filter.adjustments.exposure = 0.55
        target.filter.adjustments.highlights = -0.16
        target.filter.adjustments.shadows = 0.22
        target.filter.adjustments.sharpness = 0.27

        var skipped = clip("C")
        skipped.filter.adjustments.brightness = -0.31

        let input = [reference, target, skipped]
        let plan = try XCTUnwrap(Plan(
                clips: input, referenceID: reference.id
            ))

        let result = try XCTUnwrap(plan.applying(
                [Plan.Key(target): values()], to: input
            ))

        var expected = target
        expected.filter = values().writing(to: target.filter)

        XCTAssertEqual(result.clips[0], reference)
        XCTAssertEqual(result.clips[1], expected)
        XCTAssertEqual(result.clips[2], skipped)
        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
    }

    func testPhotoGroupIsIncluded() throws {
        let reference = clip("A")
        var photo = clip("photo")
        photo.stillImageURL = URL(fileURLWithPath: "/tmp/photo.jpg")
        let copy = photo.duplicated()

        let input = [reference, photo, copy]
        let plan = try XCTUnwrap(Plan(
                clips: input, referenceID: reference.id
            ))

        XCTAssertEqual(plan.groupsToMeasure.count, 1)

        let result = try XCTUnwrap(plan.applying(
                [Plan.Key(photo): values()], to: input
            ))

        XCTAssertEqual(result.changedCount, 2)
        XCTAssertEqual(result.clips[1].stillImageURL, photo.stillImageURL)
        XCTAssertEqual(result.clips[2].stillImageURL, photo.stillImageURL)
    }

    func testDeletedReorderedAndInsertedClipsAreSafe() throws {
        let reference = clip("A")
        let deleted = clip("B")
        let remaining = clip("B")
        let inserted = clip("B")

        let plan = try XCTUnwrap(Plan(
                clips: [reference, deleted, remaining],
                referenceID: reference.id
            ))

        let result = try XCTUnwrap(plan.applying(
                [Plan.Key(remaining): values()],
                to: [remaining, inserted, reference]
            ))

        XCTAssertEqual(result.clips.count, 3)
        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(result.clips[0].id, remaining.id)
        XCTAssertEqual(Plan.Values(result.clips[0].filter.adjustments), values())
        XCTAssertEqual(result.clips[1], inserted)
        XCTAssertEqual(result.clips[2], reference)
        XCTAssertFalse(result.clips.contains { $0.id == deleted.id })
    }

    func testEditingDuringMeasurementDoesNotOverwriteNewColor() throws {
        let reference = clip("A")
        let target = clip("B")
        let plan = try XCTUnwrap(Plan(
                clips: [reference, target],
                referenceID: reference.id
            ))

        var edited = target
        edited.filter.adjustments.brightness = -0.42
        let result = try XCTUnwrap(plan.applying(
                [Plan.Key(target): values()],
                to: [reference, edited]
            ))

        XCTAssertEqual(result.changedCount, 0)
        XCTAssertEqual(result.clips[1], edited)
    }

    func testReferenceDeletionOrChangeDiscardsEverything() throws {
        let reference = clip("A")
        let target = clip("B")
        let plan = try XCTUnwrap(Plan(
                clips: [reference, target],
                referenceID: reference.id
            ))

        let measured = [Plan.Key(target): values()]
        XCTAssertNil(plan.applying(measured, to: [target]))

        var edited = reference
        edited.filter.adjustments.temperature = 0.4
        XCTAssertNil(plan.applying(measured, to: [edited, target]))
    }

    @MainActor
    func testTwoHundredCutsOfOneSceneShareOneValue() async throws {
        let reference = clip("A")
        let cuts = (0..<200).map {
            clip("B", start: Double($0), end: Double($0 + 1))
        }

        let plan = try XCTUnwrap(Plan(
                clips: [reference] + cuts,
                referenceID: reference.id
            ))

        var reads: [UUID] = []
        var progress: [Double] = []

        let measured = await plan.measure(
            read: { c, _ in
                reads.append(c.id)
                return self.stats(c.id == reference.id ? 0.65 : 0.3)
            },
            isCurrent: { true },
            progress: { progress.append($0) }
        )

        // 場面が変わっていないかを確かめるために何コマか見るが、200 本全部は開かない。値は 1 つだけ
        XCTAssertEqual(reads.first, reference.id)
        XCTAssertLessThanOrEqual(reads.count, Plan.maxReads + 1)
        XCTAssertEqual(Set(reads).count, reads.count)
        XCTAssertEqual(measured?.count, 1)
        XCTAssertEqual(progress.first, 0)
        XCTAssertEqual(progress.last, 1)
        XCTAssertEqual(progress, progress.sorted())
    }

    /// 1 本で撮った動画の、屋外の所(お手本)と屋内の所。前は測らずに「変更不要」にしていた
    @MainActor
    func testAnotherSceneOfTheSameTakeIsMatched() async throws {
        let outdoors = clip("A", start: 0, end: 8)
        let outdoorsLater = clip("A", start: 20, end: 26)
        let indoors = clip("A", start: 60, end: 70)
        let indoorsLater = clip("A", start: 80, end: 86)
        let input = [outdoors, outdoorsLater, indoors, indoorsLater]
        let plan = try XCTUnwrap(Plan(clips: input, referenceID: outdoors.id))

        let measured = await plan.measure(
            read: { c, _ in self.stats(c.startTime >= 60 ? 0.25 : 0.6) },
            isCurrent: { true },
            progress: { _ in }
        )

        let result = try XCTUnwrap(plan.applying(try XCTUnwrap(measured), to: input))
        XCTAssertEqual(result.changedCount, 2)
        XCTAssertEqual(result.unchangedCount, 1)
        XCTAssertEqual(result.clips[1], outdoorsLater)
        XCTAssertGreaterThan(result.clips[2].filter.adjustments.brightness, 0.2)
        XCTAssertEqual(result.clips[2].filter, result.clips[3].filter)
    }

    /// お手本に手で付けた色は、同じ場面のクリップへそのまま写す(場面を確かめるために測っても、値は丸めない)
    @MainActor
    func testSameSceneStillCopiesTheReferenceExactly() async throws {
        var reference = clip("A", start: 0, end: 8)
        reference.filter.adjustments.brightness = 0.12345
        let other = clip("A", start: 60, end: 70)
        let plan = try XCTUnwrap(Plan(clips: [reference, other], referenceID: reference.id))

        let measured = await plan.measure(
            read: { _, settings in self.stats(settings.adjustments.brightness > 0 ? 0.55 : 0.45) },
            isCurrent: { true },
            progress: { _ in }
        )

        XCTAssertEqual(measured?.count, 0)
        let result = try XCTUnwrap(plan.applying(try XCTUnwrap(measured), to: [reference, other]))
        XCTAssertEqual(result.clips[1].filter, reference.filter)
    }

    /// お手本とは別の素材でも、場面ごとに合わせる
    @MainActor
    func testScenesInsideAnotherTakeGetTheirOwnValues() async throws {
        let reference = clip("A")
        let dark = clip("B", start: 0, end: 30)
        let bright = clip("B", start: 100, end: 110)
        let input = [reference, dark, bright]
        let plan = try XCTUnwrap(Plan(clips: input, referenceID: reference.id))

        let measured = await plan.measure(
            read: { c, _ in self.stats(c.id == reference.id ? 0.5 : (c.id == dark.id ? 0.2 : 0.8)) },
            isCurrent: { true },
            progress: { _ in }
        )

        let result = try XCTUnwrap(plan.applying(try XCTUnwrap(measured), to: input))
        XCTAssertGreaterThan(result.clips[1].filter.adjustments.brightness, 0.2)
        XCTAssertLessThan(result.clips[2].filter.adjustments.brightness, -0.2)
    }

    @MainActor
    func testReferenceOnlyGroupNeedsNoImageRead() async throws {
        let reference = clip("A")
        let other = reference.duplicated()
        let plan = try XCTUnwrap(Plan(
                clips: [reference, other],
                referenceID: reference.id
            ))

        let measured = await plan.measure(
            read: { _, _ in
                XCTFail("同じ組へのコピーで画像を読んでいる")
                return nil
            },
            isCurrent: { true },
            progress: { _ in }
        )

        XCTAssertEqual(measured?.count, 0)
    }

    @MainActor
    func testFailedGroupIsSkippedDuringMeasurement() async throws {
        let reference = clip("A")
        let good = clip("B")
        let bad = clip("C")
        let input = [reference, good, bad]
        let plan = try XCTUnwrap(Plan(
                clips: input, referenceID: reference.id
            ))

        let measured = await plan.measure(
            read: { c, _ in
                if c.id == bad.id { return nil }
                return self.stats(c.id == reference.id ? 0.6 : 0.3)
            },
            isCurrent: { true },
            progress: { _ in }
        )

        let valid = try XCTUnwrap(measured)
        XCTAssertNotNil(valid[Plan.Key(good)])
        XCTAssertNil(valid[Plan.Key(bad)])

        let result = try XCTUnwrap(plan.applying(valid, to: input))
        XCTAssertEqual(result.changedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.clips[2], bad)
    }

    @MainActor
    func testRestoreDuringMeasurementDiscardsResults() async throws {
        let project = EditorProject()
        let reference = clip("A")
        let target = clip("B")
        project.clips = [reference, target]

        let snapshot = project.snapshot()
        let epoch = project.restoreCount
        let plan = try XCTUnwrap(Plan(
                clips: project.clips, referenceID: reference.id
            ))

        let measured = await plan.measure(
            read: { c, _ in
                if c.id == target.id {
                    project.restore(snapshot)
                }
                return self.stats(0.5)
            },
            isCurrent: { project.restoreCount == epoch },
            progress: { _ in }
        )

        XCTAssertNil(measured)
        XCTAssertEqual(project.clips, [reference, target])
    }

    @MainActor
    func testRestoreImmediatelyBeforeCommitDoesNotRecordHistory() throws {
        let project = EditorProject()
        let history = EditorHistory()
        let reference = clip("A")
        let target = clip("B")
        project.clips = [reference, target]

        let epoch = project.restoreCount
        let plan = try XCTUnwrap(Plan(
                clips: project.clips, referenceID: reference.id
            ))

        project.restore(project.snapshot())

        let result = plan.commit(
            [Plan.Key(target): values()],
            project: project,
            history: history,
            restoreCountAtStart: epoch
        )

        XCTAssertNil(result)
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(project.clips, [reference, target])
    }

    @MainActor
    func testAllFailedAndNoChangeDoNotRecordHistory() throws {
        let project = EditorProject()
        let history = EditorHistory()
        let reference = clip("A")
        let target = clip("B")
        project.clips = [reference, target]

        let plan = try XCTUnwrap(Plan(
                clips: project.clips, referenceID: reference.id
            ))

        let failed = try XCTUnwrap(plan.commit(
                [:],
                project: project,
                history: history,
                restoreCountAtStart: project.restoreCount
            ))

        XCTAssertEqual(failed.matchedCount, 0)
        XCTAssertEqual(failed.skippedCount, 1)
        XCTAssertFalse(history.canUndo)

        let unchanged = try XCTUnwrap(plan.commit(
                [Plan.Key(target): Plan.Values(target.filter.adjustments)],
                project: project,
                history: history,
                restoreCountAtStart: project.restoreCount
            ))

        XCTAssertEqual(unchanged.changedCount, 0)
        XCTAssertFalse(history.canUndo)
    }

    @MainActor
    func testOneUndoRestoresEveryClip() throws {
        let project = EditorProject()
        let history = EditorHistory()
        let reference = clip("A")
        let b = clip("B")
        let c = clip("C")
        let original = [reference, b, c]
        project.clips = original

        let plan = try XCTUnwrap(Plan(
                clips: original, referenceID: reference.id
            ))

        let result = try XCTUnwrap(plan.commit(
                [Plan.Key(b): values(), Plan.Key(c): values()],
                project: project,
                history: history,
                restoreCountAtStart: project.restoreCount
            ))

        XCTAssertEqual(result.changedCount, 2)
        XCTAssertTrue(history.canUndo)
        let after = project.clips

        history.undo(project)
        XCTAssertEqual(project.clips, original)
        XCTAssertFalse(history.canUndo)

        history.redo(project)
        XCTAssertEqual(project.clips, after)
    }

    @MainActor
    func testCalculationMatchesExistingColorMatch() throws {
        func image(_ color: UIColor) -> UIImage {
            let size = CGSize(width: 32, height: 32)
            return UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }

        let ref = image(UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1))
        let src = image(UIColor(red: 0.3, green: 0.4, blue: 0.7, alpha: 1))

        let refCG = try XCTUnwrap(ScopeAnalyzer.cgImage(from: ref))
        let srcCG = try XCTUnwrap(ScopeAnalyzer.cgImage(from: src))
        let refStats = try XCTUnwrap(ScopeAnalyzer.colorStatistics(refCG))
        let srcStats = try XCTUnwrap(ScopeAnalyzer.colorStatistics(srcCG))

        let expected = FilterEngine.suggestedAdjustments(toMatch: ref, from: src)
        let actual = Plan.suggestedValues(reference: refStats, source: srcStats)

        XCTAssertEqual(actual, Plan.Values(expected))
    }
}
