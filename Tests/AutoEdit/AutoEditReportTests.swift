import XCTest
import CoreGraphics
@testable import VideoEditor

// =====================================================================
// 必ず残す場面・カットした場面の一覧と「戻す」・案件チェックの検査。
// =====================================================================

final class AutoEditReportTests: XCTestCase {

    private func clip(_ name: String, seconds: Double, from: Double = 0, to: Double? = nil) -> Clip {
        var clip = Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds,
                        naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                        hasAudio: true, thumbnail: nil, name: name)
        clip.startTime = from
        clip.endTime = to ?? seconds
        return clip
    }

    private func cue(_ start: Double, _ end: Double, _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    private func snapshot(_ clips: [Clip], subtitles: [SubtitleCue] = []) -> ProjectSnapshot {
        ProjectSnapshot(clips: clips, subtitles: subtitles, subtitleStyle: SubtitleStyle.starter,
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    private func mosaic(_ start: Double, _ duration: Double) -> TextClip {
        var item = TextClip(text: "", start: start, duration: duration)
        item.mosaic = MosaicStyle()
        return item
    }

    /// 隠れている時間(start〜end がモザイクで切れ目なく隠れているか)
    private func isCovered(_ project: EditorProject, from: Double, to: Double) -> Bool {
        var t = from + 0.02
        while t < to - 0.02 {
            if !project.textClips.contains(where: { $0.isMosaic && $0.start <= t && $0.end >= t }) { return false }
            t += 0.05
        }
        return true
    }

    // MARK: 必ず残す場面

    func testKeepsSurviveEveryEngine() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        let clips = input.snapshot.clips
        let first = clips[0]
        let last = clips[clips.count - 1]
        let keeps = [
            AutoEditShotHint(clipID: first.id, start: first.endTime - 5, end: first.endTime - 1),
            AutoEditShotHint(clipID: last.id, start: last.startTime + 1, end: last.startTime + 4),
        ]
        for exclusive in [false, true] {
            for target in [8.0, 30.0] {
                var settings = AutoEditSettings()
                settings.style = .short
                settings.useBGMBeats = false
                settings.targetDuration = target
                var hints = AutoEditPlanHints(keeps: keeps)
                if exclusive {
                    hints.exclusiveShots = true
                    hints.shots = [AutoEditShotHint(clipID: clips[1].id, start: clips[1].startTime + 1, end: clips[1].startTime + 5)]
                }
                settings.planHints = hints
                let built = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: nil, progress: nil)
                for keep in keeps {
                    let source = clips.first { $0.id == keep.clipID }!
                    let used = built.clips.filter { $0.url == source.url }.map { (start: $0.startTime, end: $0.endTime) }
                    let missing = EditorProject.subtracting(used, from: [(keep.start, keep.end)], minimumLength: 0.05)
                    XCTAssertTrue(missing.isEmpty, "必ず残す場面が欠けた: exclusive=\(exclusive) target=\(target) \(missing)")
                }
                // 整理(間を詰める)からも守る
                var plan = TalkCleanupPlan()
                plan.cuts = [TalkCleanupPlan.Cut(start: 0, end: CompositionBuilder.totalDuration(for: built), reason: .nonSpeech)]
                let ranges = AutoEditScenes.outputRanges(of: keeps, originals: clips, in: built)
                plan.protect(ranges)
                for range in ranges {
                    XCTAssertFalse(plan.cuts.contains { $0.start < range.end - 0.01 && $0.end > range.start + 0.01 })
                }
            }
        }
    }

    func testAlmostEverythingKeptStillUsesAIOrder() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        let clips = input.snapshot.clips
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.targetDuration = input.footageSeconds
        settings.planHints = AutoEditPlanHints(
            shots: clips.reversed().map { AutoEditShotHint(clipID: $0.id, start: $0.startTime, end: $0.endTime) },
            exclusiveShots: true)
        let built = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: [], progress: nil)
        XCTAssertEqual(built.clips.first?.url, clips.last?.url, "全部残すときも AI の順番を守る")
    }

    // MARK: カットした場面と「戻す」

    func testCutListFollowsEditsAndRestoreReturnsToPlace() throws {
        let a = clip("a", seconds: 30)
        let b = clip("b", seconds: 20)
        var before = snapshot([a, b], subtitles: [cue(1, 4, "はじめ"), cue(11, 14, "なかの話"), cue(32, 35, "うしろ")])
        before.textClips = [mosaic(8, 10)]

        // 残したのは a の 0〜8 と 18〜30、b の 0〜10
        let project = EditorProject()
        var a1 = a; a1.endTime = 8
        var a2 = a.duplicated(); a2.startTime = 18
        var b1 = b; b1.endTime = 10
        var after = snapshot([a1, a2, b1])
        after.subtitles = [before.subtitles[0]]
        // あとから足した、切れ目をまたぐモザイク(できあがりの 5〜15 秒)
        after.textClips = [mosaic(5, 10)]
        project.restore(after)
        var report = AutoEditReport(original: before, reasons: [.init(clip: 0, start: 8, end: 18, text: "同じ話")], usedAI: true)
        report.fillReasons(current: project.clips)
        project.autoEditReport = report

        let cuts = report.cutScenes(current: project.clips)
        XCTAssertEqual(cuts.map { $0.scene.clipIndex }, [0, 1])
        XCTAssertEqual(cuts[0].reason, "同じ話")
        XCTAssertTrue(cuts[0].scene.text.contains("なかの話"))

        let lengthBefore = project.layoutDuration
        let time = try XCTUnwrap(project.restoreCutScene(cuts[0].scene, from: report))
        XCTAssertEqual(time, 8, accuracy: 0.05)
        XCTAssertEqual(project.clips.map { $0.startTime }, [0, 8, 18, 0])
        XCTAssertEqual(project.layoutDuration, lengthBefore + 10, accuracy: 0.05)
        let restored = try XCTUnwrap(project.subtitles.first { $0.text == "なかの話" })
        XCTAssertEqual(restored.start, 11, accuracy: 0.05)
        // 戻した場面は元のモザイクで、後ろの映像はずれたモザイクで隠れたまま
        XCTAssertTrue(isCovered(project, from: 5, to: 8))
        XCTAssertTrue(isCovered(project, from: 8, to: 18), "戻した場面のモザイクが無い")
        XCTAssertTrue(isCovered(project, from: 18, to: 25), "後ろの映像のモザイクがずれ落ちた")

        XCTAssertEqual(report.cutScenes(current: project.clips).map { $0.scene.clipIndex }, [1], "戻した場面は一覧から消える")
        // 末尾も戻せる
        let tail = report.cutScenes(current: project.clips)[0]
        XCTAssertNotNil(project.restoreCutScene(tail.scene, from: report))
        XCTAssertEqual(project.layoutDuration, 50, accuracy: 0.1)
        XCTAssertTrue(report.cutScenes(current: project.clips).isEmpty)
        // あとから自分で切った所は、そう出す
        project.clips.removeFirst()
        XCTAssertEqual(report.cutScenes(current: project.clips).first?.reason, String(localized: "あとから自分で切った場面"))
    }

    func testRestoreAtHeadAndWithTransitions() throws {
        let a = clip("a", seconds: 30)
        let b = clip("b", seconds: 30)
        let before = snapshot([a, b])
        let project = EditorProject()
        var a1 = a; a1.startTime = 10; a1.endTime = 20
        a1.transition.type = .dissolve
        a1.transition.duration = 1
        var b1 = b; b1.startTime = 5
        project.restore(snapshot([a1, b1]))
        project.textClips = [SponsorCheck.prLabel(duration: project.layoutDuration)]
        let report = AutoEditReport(original: before)
        let old = project.layoutDuration
        let head = AutoEditScene(clipIndex: 0, clipID: a.id, start: 0, end: 10)
        XCTAssertEqual(try XCTUnwrap(project.restoreCutScene(head, from: report)), 0, accuracy: 0.01)
        XCTAssertEqual(project.clips[0].startTime, 0)
        XCTAssertEqual(project.layoutDuration, old + 10, accuracy: 0.05)
        // PR の表示は、頭から終わりまで出たまま
        XCTAssertEqual(project.textClips[0].start, 0, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(project.textClips[0].end, project.layoutDuration - 0.1)
        // a の続き(20〜30)を戻すと、つなぎの効果は b の前へ移る
        let middle = AutoEditScene(clipIndex: 0, clipID: a.id, start: 20, end: 30)
        XCTAssertNotNil(project.restoreCutScene(middle, from: report))
        XCTAssertEqual(project.clips.map { $0.startTime }, [0, 10, 20, 5])
        XCTAssertEqual(project.clips[1].transition, ClipTransition())
        XCTAssertEqual(project.clips[2].transition.type, .dissolve)
        XCTAssertEqual(project.layoutDuration, old + 20, accuracy: 0.05)
    }

    func testReportDoesNotNestAndUndoKeepsIt() {
        let project = EditorProject()
        project.restore(snapshot([clip("a", seconds: 10)]))
        var first = project.snapshot()
        first.autoEditReport = AutoEditReport(original: project.snapshot())
        let second = AutoEditReport(original: first)
        XCTAssertNil(second.original[0].autoEditReport)
        let history = EditorHistory()
        history.record(project)
        project.autoEditReport = second
        history.undo(project)
        XCTAssertNil(project.autoEditReport)
        history.redo(project)
        XCTAssertEqual(project.autoEditReport, second)
    }

    func testScenePlacement() {
        func item(_ clip: Int, _ start: Double) -> ScenePlacement.Item { .init(clip: clip, start: start) }
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 0), item(0, 20), item(1, 0)], clip: 0, start: 10), 1)
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 10), item(1, 0)], clip: 0, start: 2), 0)
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 0), item(2, 0)], clip: 1, start: 5), 1)
        XCTAssertEqual(ScenePlacement.insertionIndex([], clip: 1, start: 5), 0)
        // 頭に出した見どころ(clip 1 の 40 秒)は目印にしない
        XCTAssertEqual(ScenePlacement.insertionIndex([item(1, 40), item(0, 0), item(1, 10), item(2, 0)], clip: 1, start: 45), 3)
    }

    // MARK: 案件チェック

    func testSponsorWords() {
        let speech = SponsorCheck.SearchText([(0, "今日は、しんはつばいの"), (2, "ＡＢＣクリームです"), (5, "I read the ad")])
        XCTAssertEqual(speech.firstMatch(of: "シンハツバイ")?.time, 0)
        XCTAssertEqual(speech.firstMatch(of: "新発売")?.time, nil)
        XCTAssertEqual(speech.firstMatch(of: "の ABCクリーム")?.firstPart, 0, "2 つの字幕にまたがる言葉")
        XCTAssertEqual(speech.firstMatch(of: "ad")?.time, 5)
        XCTAssertNil(speech.firstMatch(of: "rea"))
        XCTAssertNil(SponsorCheck.SearchText([(0, "big price")]).firstMatch(of: "PR"))
        XCTAssertNotNil(SponsorCheck.SearchText([(0, "#PR")]).firstMatch(of: "PR"))
        XCTAssertNotNil(SponsorCheck.SearchText([(0, "PR動画")]).firstMatch(of: "PR"))
    }

    func testSponsorCheckResults() {
        var brief = SponsorBrief()
        brief.minSeconds = 15
        brief.maxSeconds = 20
        brief.mustSay = ["新商品"]
        brief.avoid = ["世界一"]
        func status(_ s: ProjectSnapshot) -> [String: SponsorCheckItem.Status] {
            Dictionary(uniqueKeysWithValues: SponsorCheck.run(brief, snapshot: s).map { ($0.id, $0.status) })
        }
        var s = snapshot([clip("a", seconds: 30)])
        // 字幕が無いときは「ある」とも「無い」とも言わない
        XCTAssertEqual(status(s), ["length": .fail, "must-新商品": .unknown, "avoid-世界一": .unknown, "label": .fail])
        s.clips[0].endTime = 18
        s.subtitles = [cue(1, 3, "この新商品は"), cue(4, 6, "世界一です")]
        s.textClips = [SponsorCheck.prLabel(duration: 18)]
        XCTAssertEqual(status(s), ["length": .pass, "must-新商品": .pass, "avoid-世界一": .fail, "label": .pass])
        let keeps = SponsorCheck.mustSayKeeps(brief, snapshot: s)
        XCTAssertEqual(keeps.count, 1)
        XCTAssertLessThanOrEqual(keeps[0].start, 1)
        XCTAssertGreaterThanOrEqual(keeps[0].end, 3)
        XCTAssertEqual(SponsorBrief.words(from: "新発売、公式サイト\n\n新発売"), ["新発売", "公式サイト"])
    }

    // MARK: 長さの読み取り

    func testPartLengthsAreNotTheVideoLength() {
        XCTAssertNil(AutoEditOrder.parseDuration("最初の5秒に商品を見せて"))
        XCTAssertEqual(AutoEditOrder.parseDuration("最初の5秒に商品を見せて、全体は45秒で"), 45)
        XCTAssertNil(AutoEditOrder.parseDuration("10秒目の笑顔を残して"))
        XCTAssertEqual(AutoEditOrder.parseDuration("1分30秒のVlog"), 90)
    }
}
