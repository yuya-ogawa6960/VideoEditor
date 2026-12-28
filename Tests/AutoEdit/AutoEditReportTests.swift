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

    private func sticker(_ start: Double, _ duration: Double) -> TextClip {
        var item = TextClip(text: "😀", start: start, duration: duration)
        item.isSticker = true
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

    // MARK: 残した見どころ

    private func piece(_ clip: Clip, _ from: Double, _ to: Double) -> Clip {
        var piece = clip.duplicated()
        piece.startTime = from
        piece.endTime = to
        return piece
    }

    func testMomentsNameOnlyWhatIsStillThere() {
        let a = clip("a", seconds: 60)
        let b = clip("b", seconds: 40)
        var report = AutoEditReport(original: snapshot([a, b]), usedAI: true)
        report.moments = [.init(clip: 1, start: 10, end: 16, text: "最後のひと言"), .init(clip: 0, start: 20, end: 26, text: "箱を開けた所"),
                          .init(clip: 0, start: 50, end: 56, text: "切った所"), .init(clip: 7, start: 0, end: 5, text: "無いクリップ")]
        func shown(_ clips: Clip...) -> [AutoEditShownMoment] { report.shownMoments(in: snapshot(clips)) }

        let whole = shown(piece(a, 10, 30), piece(b, 5, 20))
        XCTAssertEqual(whole.map(\.text), ["箱を開けた所", "最後のひと言"])
        XCTAssertEqual(whole.map(\.time), [10, 25])
        // 並べ替えたら、その順と場所で
        XCTAssertEqual(shown(piece(b, 5, 20), piece(a, 10, 30)).map(\.text), ["最後のひと言", "箱を開けた所"])
        // 少し切っただけなら残る。半分より多く切ったら、もう言わない
        XCTAssertEqual(shown(piece(a, 10, 24), piece(b, 5, 20)).count, 2)
        XCTAssertEqual(shown(piece(a, 10, 22), piece(b, 5, 20)).map(\.text), ["最後のひと言"])
        // 間を詰めて 2 つに分かれていても、頭から
        XCTAssertEqual(shown(piece(a, 19, 22), piece(a, 22.8, 30)).map(\.time), [1])
        // 出だしに同じ場面を先に出しているときは、話の流れの中の方
        XCTAssertEqual(shown(piece(a, 20, 26), piece(b, 0, 5), piece(a, 10, 30)).map(\.time), [21])
        // 2 倍の速さ
        var fast = piece(a, 10, 30)
        fast.speed = 2
        XCTAssertEqual(shown(fast).map(\.time), [5])
        report.moments = nil
        XCTAssertTrue(shown(piece(a, 10, 30)).isEmpty)
    }

    func testMomentsFollowAFreeRemake() throws {
        let a = clip("a", seconds: 60)
        let b = clip("b", seconds: 40)
        var first = AutoEditReport(original: snapshot([a, b]), usedAI: true)
        first.moments = [.init(clip: 0, start: 20, end: 26, text: "箱を開けた所"), .init(clip: 1, start: 30, end: 36, text: "切った所")]
        // いまの動画(a の 10〜30 秒と b の 5〜20 秒)から、もう一度作った
        var second = AutoEditReport(original: snapshot([piece(b, 5, 20), piece(a, 10, 30)]))
        second.inheritMoments(from: first)
        XCTAssertEqual(second.moments, [.init(clip: 1, start: 20, end: 26, text: "箱を開けた所")])
        var third = AutoEditReport(original: snapshot([b]))
        third.inheritMoments(from: first)
        XCTAssertEqual(third.moments, [.init(clip: 0, start: 30, end: 36, text: "切った所")])
        third.inheritMoments(from: nil)
        XCTAssertEqual(third.moments?.count, 1)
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

    /// できあがってから付けたモザイクが切れ目にかかっていたら、戻した場面も隠す(前は、戻した場面にだけモザイクが無かった)
    func testRestoredSceneIsHiddenByAMosaicAddedLater() throws {
        let a = clip("a", seconds: 30)
        // できあがりの 5〜15 秒(元の 5〜8 秒と 18〜25 秒)、5〜8 秒、離れた所
        for (item, hidden) in [(mosaic(5, 10), (5.0, 25.0)), (mosaic(5, 3), (5, 18)), (mosaic(12, 2), (22, 24))] {
            let project = EditorProject()
            var head = a, tail = a.duplicated()
            head.endTime = 8
            tail.startTime = 18
            project.restore(snapshot([head, tail]))
            project.textClips = [item]
            let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 8, end: 18)
            XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: snapshot([a]))))
            XCTAssertEqual(project.layoutDuration, 30, accuracy: 0.05)
            XCTAssertTrue(isCovered(project, from: hidden.0, to: hidden.1), "\(hidden) の顔が見えている")
            for (from, to) in [(0.2, hidden.0 - 0.2), (hidden.1 + 0.2, 29.8)] {
                XCTAssertFalse(project.textClips.contains { $0.isMosaic && $0.start < to && $0.end > from }, "関係のない所にモザイクがかかった \(hidden)")
            }
        }
    }

    /// スタンプで顔を隠す人もいる。あとから付けたスタンプも、戻した場面と後ろの場面で外れない
    func testRestoredSceneIsHiddenByAStickerAddedLater() throws {
        let a = clip("a", seconds: 30)
        // できあがりの 5〜15 秒(切れ目をまたぐ)、5〜8 秒(切れ目まで)、8〜12 秒(切れ目から)、離れた所
        for (item, from, to) in [(sticker(5, 10), 5.0, 25.0), (sticker(5, 3), 5, 18), (sticker(8, 4), 8, 22), (sticker(12, 2), 22, 24)] {
            let project = EditorProject()
            var head = a, tail = a.duplicated()
            head.endTime = 8
            tail.startTime = 18
            project.restore(snapshot([head, tail]))
            project.textClips = [item]
            let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 8, end: 18)
            XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: snapshot([a]))))
            XCTAssertEqual(project.textClips.count, 1, "\(from)〜\(to)")
            XCTAssertEqual(project.textClips.first?.start ?? 0, from, accuracy: 0.05)
            XCTAssertEqual(project.textClips.first?.end ?? 0, to, accuracy: 0.05)
        }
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

    /// 戻した場面のすぐ外に、隠してあった顔があれば、そこには効果を付けない
    func testRestoredSceneHasNoEffectNextToAHiddenFace() throws {
        let a = clip("a", seconds: 20), b = clip("b", seconds: 20)
        func effects(_ items: [TextClip]) throws -> [Bool] {
            var before = snapshot([a, b])
            before.textClips = items
            var first = a
            first.endTime = 6
            first.transition = ClipTransition(type: .dissolve, duration: 0.5)
            let project = EditorProject()
            project.restore(snapshot([first, b]))
            let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 6, end: 10)
            XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: before)))
            return project.clips.map { $0.transition.isActive }
        }
        XCTAssertEqual(try effects([]), [false, true, false])
        XCTAssertEqual(try effects([mosaic(10.1, 3)]), [false, false, false])
        XCTAssertEqual(try effects([mosaic(9, 3)]), [false, true, false])
    }

    /// おまかせ編集でも同じ
    func testAutoEditHasNoEffectNextToAHiddenFace() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: Array(urls.prefix(2)), bgmURL: nil)
        var before = input.snapshot
        before.subtitles = []
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.style = .family
        settings.targetDuration = 6
        settings.planHints = AutoEditPlanHints(shots: before.clips.map { AutoEditShotHint(clipID: $0.id, start: 1, end: 4) },
                                               exclusiveShots: true)
        let plain = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        XCTAssertEqual(plain.clips.count, 2)
        XCTAssertTrue(plain.clips[0].transition.isActive)
        let end = plain.clips[0].endTime
        before.textClips = [mosaic(end + 0.1, 0.5)]
        let careful = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        XCTAssertEqual(careful.clips.map(\.endTime), plain.clips.map(\.endTime))
        XCTAssertFalse(careful.clips[0].transition.isActive, "切った所の顔が、効果の間だけ見える")
        before.textClips = [mosaic(end - 0.5, 1)]
        let covered = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        XCTAssertTrue(covered.clips[0].transition.isActive)
    }

    /// できあがりから続けて直しても、1 つの撮影の途中には効果を付けない。前の回に切った所に隠してあった顔も、見せない
    func testLaterRoundsUseEffectsLikeTheFirst() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: Array(urls.prefix(2)), bgmURL: nil)
        var first = input.snapshot
        first.subtitles = []
        let a = first.clips[0], b = first.clips[1]
        var present = snapshot([piece(a, 1, 4), piece(a, 6, 9), piece(b, 1, 4)])
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.style = .family
        settings.targetDuration = 9
        settings.planHints = AutoEditPlanHints(
            shots: present.clips.map { AutoEditShotHint(clipID: $0.id, start: $0.startTime, end: $0.endTime) }, exclusiveShots: true)
        func made(_ report: AutoEditReport?) async throws -> [Clip] {
            present.autoEditReport = report
            return try await AutoEditor.build(snapshot: present, settings: settings, highlights: [], progress: nil).clips
        }
        // 自分で分けて並べた 3 本なら、切り替わりごと
        let split = try await made(nil)
        XCTAssertEqual(split.map(\.transition.isActive), [true, true, false])
        let later = try await made(AutoEditReport(original: first))
        XCTAssertEqual(later.map(\.transition.isActive), [false, true, false])
        first.textClips = [mosaic(later[1].endTime + 0.1, 0.5)]
        let careful = try await made(AutoEditReport(original: first))
        XCTAssertEqual(careful.map(\.endTime), later.map(\.endTime))
        XCTAssertEqual(careful.map(\.transition.isActive), [false, false, false], "前の回に切った所の顔が、効果の間だけ見える")
    }

    /// 字幕の途中までの場面を戻したら、そこで聞こえる言葉だけを出す。残りも戻せば、元の字幕のとおり
    func testPartOfACaptionShowsOnlyWhatIsHeard() throws {
        let a = clip("a", seconds: 30)
        let plain = cue(10, 14, "今日は海で泳いで帰った")
        var timed = plain
        timed.translatedText = "We went swimming"
        timed.words = ["今日は", "海で", "泳いで", "帰った"].enumerated().map {
            SubtitleWord(text: $0.element, start: 10 + Double($0.offset), end: 10.6 + Double($0.offset))
        }
        timed.cutTimed = true
        var head = a, tail = a.duplicated()
        head.endTime = 8
        tail.startTime = 18
        func captions(_ caption: SubtitleCue, _ parts: [(Double, Double)], fix: String? = nil) throws -> [SubtitleCue] {
            let project = EditorProject()
            project.restore(snapshot([head, tail]))
            let report = AutoEditReport(original: snapshot([a], subtitles: [caption]))
            for (index, part) in parts.enumerated() {
                let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: part.0, end: part.1)
                XCTAssertNotNil(project.restoreCutScene(scene, from: report))
                if index == 0, let fix { project.subtitles[0].text = fix }
            }
            return project.subtitles
        }

        let start = try XCTUnwrap(try captions(timed, [(8, 12)]).first)
        XCTAssertEqual(start.text, "今日は海で")
        XCTAssertEqual([start.start, start.end], [10, 12])
        XCTAssertEqual(start.words.map(\.text), ["今日は", "海で"])
        XCTAssertNil(start.translatedText)
        XCTAssertTrue(start.cutTimed)
        XCTAssertFalse(start.cutReview)
        XCTAssertEqual(try captions(timed, [(12, 18)]).map(\.text), ["泳いで帰った"])
        XCTAssertEqual(try captions(timed, [(8, 11)]).map(\.text), ["今日は"])
        // 端が少し欠けただけなら、最初の言葉も聞こえる
        XCTAssertEqual(try captions(timed, [(10.1, 18)]).map(\.text), [timed.text])
        // どちらから戻しても、そろえば元のとおり
        XCTAssertEqual(try captions(timed, [(8, 12), (12, 18)]), [timed])
        XCTAssertEqual(try captions(timed, [(12, 18), (8, 12)]), [timed])
        XCTAssertEqual(try captions(timed, [(8, 11), (11, 13)]).map(\.text), ["今日は海で泳いで"])
        // 手で直した文は変えない
        let fixed = try captions(timed, [(8, 12), (12, 18)], fix: "今日は海でね")
        XCTAssertEqual(fixed.map(\.text), ["今日は海でね"])
        XCTAssertEqual(fixed.map(\.end), [14])

        // 言葉の時刻が分からなければ、半分以上のときだけ、確かめてもらう印を付けて出す
        XCTAssertEqual(try captions(plain, [(8, 11)]), [])
        let unsure = try captions(plain, [(8, 12)])
        XCTAssertEqual(unsure.map(\.text), [plain.text])
        XCTAssertEqual(unsure.map(\.cutReview), [true])
        XCTAssertEqual(try captions(plain, [(8, 12), (12, 18)]), [plain])
        XCTAssertEqual(try captions(plain, [(10.1, 18)]).map(\.cutReview), [false])
        // 分けて戻しても、そろえば元のとおり(前は、2 つめの場面から遅れて出た)
        XCTAssertEqual(try captions(plain, [(8, 11.5), (11.5, 18)]), [plain])
        XCTAssertEqual(try captions(plain, [(11.5, 18), (8, 11.5)]), [plain])
        // 真ん中があとから戻るとき
        XCTAssertEqual(try captions(timed, [(8, 11), (13, 18)]).map(\.text), ["今日は帰った"])
        XCTAssertEqual(try captions(timed, [(8, 11), (13, 18), (11, 13)]), [timed])
        XCTAssertEqual(try captions(plain, [(8, 11), (13, 18), (11, 13)]), [plain])
    }

    /// 手で書いた長い字幕は、どの切れ端も半分に足りなくても、全部戻れば元のとおり(前は、字幕が消えたままだった)
    func testALongCaptionComesBackFromSmallPieces() throws {
        let a = clip("a", seconds: 40)
        let long = cue(10, 30, "手で書いた、長い説明")
        var head = a, tail = a.duplicated()
        head.endTime = 8
        tail.startTime = 34
        let orders: [[(Double, Double)]] = [[(8, 16), (16, 24), (24, 34)], [(24, 34), (16, 24), (8, 16)], [(8, 16), (24, 34), (16, 24)]]
        for order in orders {
            let project = EditorProject()
            project.restore(snapshot([head, tail]))
            let report = AutoEditReport(original: snapshot([a], subtitles: [long]))
            for (index, part) in order.enumerated() {
                let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: part.0, end: part.1)
                XCTAssertNotNil(project.restoreCutScene(scene, from: report))
                XCTAssertEqual(project.subtitles.map(\.cutReview), [[], [true], [false]][index], "\(order)")
            }
            XCTAssertEqual(project.subtitles, [long], "\(order)")
        }
    }

    /// 手でまとめた・分けた字幕に、戻した場面の字幕を重ねない
    func testReturnedCaptionsStayBesideTheOthers() throws {
        let a = clip("a", seconds: 30)
        var timed = cue(10, 14, "今日は海で泳いで帰った")
        timed.words = ["今日は", "海で", "泳いで", "帰った"].enumerated().map {
            SubtitleWord(text: $0.element, start: 10 + Double($0.offset), end: 10.6 + Double($0.offset))
        }
        timed.cutTimed = true
        var head = a, tail = a.duplicated()
        head.endTime = 12
        tail.startTime = 18
        var first = timed
        first.text = "今日は"
        first.end = 11
        for present in [[cue(9, 12, "まとめた字幕")], [first, cue(11, 12, "海で")]] {
            let project = EditorProject()
            project.restore(snapshot([head, tail], subtitles: present))
            let report = AutoEditReport(original: snapshot([a], subtitles: [timed]))
            XCTAssertNotNil(project.restoreCutScene(AutoEditScene(clipIndex: 0, clipID: a.id, start: 12, end: 18), from: report))
            XCTAssertEqual(Array(project.subtitles.prefix(present.count)), present)
            let added = try XCTUnwrap(project.subtitles.last)
            XCTAssertEqual(project.subtitles.count, present.count + 1)
            XCTAssertEqual(added.text, "泳いで帰った")
            XCTAssertEqual([added.start, added.end], [12, 14])
            XCTAssertEqual(Set(project.subtitles.map(\.id)).count, project.subtitles.count)
        }
    }

    /// 映像と一緒にずれただけの字幕は、言葉の時刻が合ったまま(そのあと切っても、切った言葉だけが外れる)
    func testMovedCaptionsKeepTheirWordTimes() async throws {
        let a = clip("a", seconds: 30), b = clip("b", seconds: 6)
        var timed = cue(16, 20, "今日は海で泳いで帰った")
        timed.words = ["今日は", "海で", "泳いで", "帰った"].enumerated().map {
            SubtitleWord(text: $0.element, start: 16 + Double($0.offset), end: 16.6 + Double($0.offset))
        }
        timed.cutTimed = true
        func check(_ project: EditorProject, by shift: Double, line: UInt = #line) {
            XCTAssertEqual(project.subtitles.map(\.cutTimed), [true], line: line)
            XCTAssertEqual(project.subtitles[0].start, 16 + shift, accuracy: 0.001, line: line)
            for (word, old) in zip(project.subtitles[0].words, timed.words) {
                XCTAssertEqual(word.start, old.start + shift, accuracy: 0.001, line: line)
                XCTAssertEqual(word.end, old.end + shift, accuracy: 0.001, line: line)
            }
        }
        let project = EditorProject()
        project.restore(snapshot([b, a], subtitles: [timed]))
        project.shiftTimelineItems(from: 0, by: 2)
        check(project, by: 2)
        project.restore(snapshot([b, a], subtitles: [timed]))
        let layout = project.captureClipLayout()
        project.clips[0].endTime = 3
        project.rippleTimelineItems(from: layout)
        check(project, by: -3)
        // 長さが変わったら、もう合わない
        let whole = project.captureClipLayout()
        project.clips[1].speed = 2
        project.rippleTimelineItems(from: whole)
        XCTAssertEqual(project.subtitles.map(\.cutTimed), [false])
        // おまかせ編集で選んだ場面の中の字幕も同じ
        let urls = try await FootageLibrary.shared.shortSet()
        var source = try await AutoEditHarness.loadInput(urls: Array(urls.prefix(2)), bgmURL: nil).snapshot
        var line = cue(6, 8, "今日は海へ")
        line.words = [SubtitleWord(text: "今日は", start: 6, end: 6.8), SubtitleWord(text: "海へ", start: 7.1, end: 7.6)]
        line.cutTimed = true
        source.subtitles = [line]
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.style = .family
        settings.targetDuration = 6
        settings.planHints = AutoEditPlanHints(shots: [AutoEditShotHint(clipID: source.clips[0].id, start: 5, end: 9),
                                                       AutoEditShotHint(clipID: source.clips[1].id, start: 1, end: 3)], exclusiveShots: true)
        let made = try await AutoEditor.build(snapshot: source, settings: settings, highlights: [], progress: nil)
        XCTAssertEqual(made.subtitles.map(\.text), [line.text])
        XCTAssertEqual(made.subtitles.map(\.cutTimed), [true])
    }

    /// 言われた上限は、計算の端数では忘れない
    func testALimitIsNotForgottenThroughRounding() {
        var settings = AutoEditSettings()
        settings.limit(to: 15)
        settings.targetDuration = 15.000000000000002
        XCTAssertEqual(settings.most, 15)
        settings.targetDuration = 16
        XCTAssertNil(settings.most)
    }

    // MARK: 切った場面に隠してあった顔

    /// from〜to に、モザイクかスタンプがずっと出ているか
    private func isHidden(_ items: [TextClip], from: Double, to: Double) -> Bool {
        let ranges = items.filter { $0.isMosaic || $0.isSticker }.map { (start: $0.start, end: $0.end) }
        return EditorProject.subtracting(ranges, from: [(start: from, end: to)], minimumLength: 0.05).isEmpty
    }

    /// できあがりに手で付けたモザイクやスタンプは、その場面を切ってから戻しても付いている(前は、隠した顔が映っていた)
    func testFacesHiddenByHandStayHiddenAfterCuttingAndRestoring() throws {
        let a = clip("a", seconds: 40)
        var head = a, tail = a.duplicated()
        head.endTime = 10
        tail.startTime = 20
        let ways: [(String, (EditorProject) -> Void)] = [
            ("会話で切る", { _ = $0.removeOutputRanges([(start: 10, end: 20)]) }),
            ("クリップを消す", { _ = $0.removeClip(id: tail.id) }),
            ("端を縮める", { project in
                let layout = project.captureClipLayout()
                project.clips[1].startTime = 30
                project.rippleTimelineItems(from: layout)
            }),
        ]
        for (name, cut) in ways {
            // できあがりの 12〜16 秒(元の 22〜26 秒)を隠した
            for item in [mosaic(12, 4), sticker(12, 4)] {
                let project = EditorProject()
                var present = snapshot([head, tail])
                present.textClips = [item]
                present.autoEditReport = AutoEditReport(original: snapshot([a]))
                project.restore(present)
                cut(project)
                XCTAssertFalse(isHidden(project.textClips, from: 12, to: 16), name)
                let report = try XCTUnwrap(project.autoEditReport)
                XCTAssertTrue(isHidden(report.original[0].textClips, from: 22, to: 26), name)
                XCTAssertFalse(isHidden(report.original[0].textClips, from: 18, to: 20), name)
                let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 20, end: 30)
                let time = try XCTUnwrap(project.restoreCutScene(scene, from: report))
                XCTAssertTrue(isHidden(project.textClips, from: time + 2, to: time + 6), name)
                XCTAssertFalse(isHidden(project.textClips, from: time + 7, to: time + 10), name)
            }
        }
    }

    /// 少しずつ切っていっても、切った分がそれぞれ残る。同じ所を 2 回は足さない
    func testHiddenFacesAreRememberedPieceByPiece() throws {
        let a = clip("a", seconds: 40)
        for item in [mosaic(20, 16), sticker(20, 16)] {
            let project = EditorProject()
            var present = snapshot([a])
            present.textClips = [item]
            present.autoEditReport = AutoEditReport(original: snapshot([a]))
            project.restore(present)
            for start in [32.0, 28, 24] {
                XCTAssertEqual(project.removeOutputRanges([(start: start, end: start + 4)]), 4, accuracy: 0.05)
                let kept = try XCTUnwrap(project.autoEditReport?.original.first?.textClips)
                XCTAssertTrue(isHidden(kept, from: start, to: 36), "\(start)")
                let total = kept.reduce(0) { $0 + $1.duration }
                XCTAssertLessThan(total, 36 - start + 2.5, "\(start): 重ねて足している")
            }
            // 隠していない所を切っても、何も足さない
            let before = try XCTUnwrap(project.autoEditReport?.original.first)
            _ = project.removeOutputRanges([(start: 2, end: 6)])
            XCTAssertEqual(project.autoEditReport?.original.first, before)
        }
    }

    /// 前の回に切った場面を隠していたモザイクは、そのあとの回に、元の動画から作り直しても残る
    func testMasksOfEarlierRoundsReachTheVeryFirstWork() throws {
        let a = clip("a", seconds: 40)
        let recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        let first = AutoEditReport(original: snapshot([a]), recipe: recipe)
        // 1 回目のできあがり(0〜30 秒)で、手で 22〜26 秒を隠した。2 回目は 0〜15 秒だけになった
        var one = a, two = a
        one.endTime = 30
        two.endTime = 15
        var start = snapshot([one])
        start.textClips = [mosaic(22, 4), sticker(22, 4)]
        var second = AutoEditReport(original: start, recipe: recipe)
        second.inheritFirst(from: first)
        XCTAssertEqual(second.firstOriginal?.textClips.count, 0, "いま映っている分は、作り直すときに、いまの動画から写す")
        var third = AutoEditReport(original: snapshot([two]), recipe: recipe)
        third.inheritFirst(from: second)
        let kept = try XCTUnwrap(third.firstOriginal)
        XCTAssertEqual(kept.clips, [a])
        XCTAssertEqual(kept.textClips.filter(\.isMosaic).count, 1)
        XCTAssertEqual(kept.textClips.filter(\.isSticker).count, 1)
        for item in kept.textClips {
            XCTAssertEqual(item.start, 22, accuracy: 0.05)
            XCTAssertEqual(item.end, 26, accuracy: 0.05)
        }
        // 重ねても増えない
        XCTAssertEqual(MosaicCarry.remembering(start, in: kept, present: snapshot([two])), kept)
        var fourth = AutoEditReport(original: snapshot([two]), recipe: recipe)
        fourth.inheritFirst(from: third)
        XCTAssertEqual(fourth.firstOriginal, kept)
        // 元の動画から作り直すときの作品でも隠れている
        var present = snapshot([two])
        present.autoEditReport = fourth
        let base = MosaicCarry.keepHidden(in: kept, original: kept, present: present)
        XCTAssertTrue(isHidden(base.textClips.filter(\.isMosaic), from: 22, to: 26))
        XCTAssertTrue(isHidden(base.textClips.filter(\.isSticker), from: 22, to: 26))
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

    /// 直しやクリップ 1 つの編集を重ねても、切る前の動画から作り直せる
    func testTheVeryFirstWorkIsCarriedOver() throws {
        let whole = clip("a", seconds: 60)
        let recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        let first = AutoEditReport(original: snapshot([whole]), recipe: recipe)
        XCTAssertEqual(first.firstOriginal?.clips, [whole])

        var piece = whole.duplicated()
        piece.startTime = 10
        piece.endTime = 30
        // できあがりから続けて作った 2 回目
        var second = AutoEditReport(original: snapshot([piece]), recipe: recipe)
        second.inheritFirst(from: first)
        XCTAssertEqual(second.original.map(\.clips), [[piece], [whole]])
        XCTAssertEqual(second.firstOriginal?.clips, [whole])
        // そのあとの、クリップ 1 つの編集
        var smaller = piece
        smaller.endTime = 20
        var third = AutoEditReport(original: snapshot([smaller]))
        third.inheritFirst(from: second)
        XCTAssertEqual(third.firstOriginal?.clips, [whole])
        XCTAssertEqual(third.original.count, 2, "回を重ねても増えない")

        // 切る前の動画から作り直した回は、それがそのまま最初の作品
        var restarted = AutoEditReport(original: snapshot([whole]), recipe: recipe)
        restarted.inheritFirst(from: third)
        XCTAssertEqual(restarted.original.count, 1)
        // あとから動画を足したら、その回を始めたときの作品が最初
        var extended = AutoEditReport(original: snapshot([piece, clip("added", seconds: 5)]), recipe: recipe)
        extended.inheritFirst(from: second)
        XCTAssertEqual(extended.original.count, 1)
        // クリップ 1 つの編集しかしていない作品には、「切る前」は無い(自分で作ったものを捨てない)
        let single = AutoEditReport(original: snapshot([whole]))
        XCTAssertNil(single.firstOriginal)
        var after = AutoEditReport(original: snapshot([piece]))
        after.inheritFirst(from: single)
        XCTAssertEqual(after.original.count, 1)
    }

    func testReloadingVideosAlsoRefreshesTheVeryFirstWork() throws {
        let whole = clip("a", seconds: 60)
        var piece = whole.duplicated()
        piece.endTime = 20
        let recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        var report = AutoEditReport(original: snapshot([piece]), recipe: recipe)
        report.inheritFirst(from: AutoEditReport(original: snapshot([whole]), recipe: recipe))
        var loaded = report
        loaded.original[0].clips[0].name = "読めた"
        loaded.original[1].clips[0].name = "読めた"
        // 読み込んでいる間に覚えたモザイクは、無くさない
        report.original[0].textClips = [mosaic(2, 3)]
        let merged = try XCTUnwrap(report.replacingLoadedOriginal(from: loaded))
        XCTAssertEqual(merged.original.map { $0.clips[0].name }, ["読めた", "読めた"])
        XCTAssertEqual(merged.original.map(\.textClips.count), [1, 0])
        // 最初の作品がそろって読めなかったら、持っているものを使い続ける
        loaded.original.removeLast()
        XCTAssertEqual(try XCTUnwrap(report.replacingLoadedOriginal(from: loaded)).original.map { $0.clips[0].name }, ["読めた", "a"])
    }

    func testReloadKeepsNewlyRestoredScene() throws {
        let source = clip("reload", seconds: 20)
        let original = snapshot([source])

        var old = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "オチは残して",
                keeps: []
            )
        )

        old.fillReasons(current: [source])
        let loaded = old
        var current = old

        let restored = AutoEditScene(
            clipIndex: 0,
            clipID: source.id,
            start: 4,
            end: 7,
            text: ""
        )

        current.rememberRestoredScene(restored)

        XCTAssertNotEqual(current, old)

        let merged = try XCTUnwrap(
            current.replacingLoadedOriginal(from: loaded)
        )

        XCTAssertEqual(merged.recipe?.keeps.count, 1)
        XCTAssertEqual(merged.recipe?.keeps.first?.start, 4)
        XCTAssertEqual(merged.recipe?.keeps.first?.end, 7)
        XCTAssertEqual(merged.recipe?.restoredKeeps?.count, 1)
        XCTAssertEqual(merged.recipe?.order, "オチは残して")
    }

    func testQuickShorteningKeepsProtectedScenes() throws {
        var source = clip("quick-protected", seconds: 20)
        source.isMuted = true
        source.audio.volume = 0.35

        let original = snapshot([source])
        let keep = AutoEditShotHint(
            clipID: source.id,
            start: 4,
            end: 8
        )

        var current = original

        var report = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "4秒から8秒は残して",
                keeps: [keep]
            )
        )

        report.fillReasons(current: current.clips)
        current.autoEditReport = report
        current.subtitles = [cue(10, 12, "手で直した字幕")]
        current.textClips = [mosaic(14, 2)]

        let candidates = [
            AutoEditQuickEditor.Candidate(
                clipIndex: 0,
                originalIndex: 0,
                start: 4.5,
                end: 7.5
            ),
            AutoEditQuickEditor.Candidate(
                clipIndex: 0,
                originalIndex: 0,
                start: 10,
                end: 12
            ),
            AutoEditQuickEditor.Candidate(
                clipIndex: 0,
                originalIndex: 0,
                start: 14,
                end: 16
            ),
            AutoEditQuickEditor.Candidate(
                clipIndex: 0,
                originalIndex: 0,
                start: 17,
                end: 19
            )
        ]

        let result = try XCTUnwrap(
            AutoEditQuickEditor.shorten(
                snapshot: current,
                candidates: candidates,
                change: .shorter
            )
        )

        let output = result.snapshot
        XCTAssertLessThan(
            CompositionBuilder.totalDuration(for: output),
            CompositionBuilder.totalDuration(for: current)
        )
        XCTAssertEqual(output.subtitles.first?.text, "手で直した字幕")
        XCTAssertTrue(output.textClips.contains(where: { $0.isMosaic }))
        XCTAssertTrue(output.clips.allSatisfy { $0.isMuted })
        XCTAssertTrue(output.clips.allSatisfy {
                abs($0.audio.volume - 0.35) < 0.001
            })
        XCTAssertTrue(AutoEditQuickEditor.keepsArePreserved(
                hints: [keep],
                original: original,
                before: current,
                after: output
            ))
    }

    func testQuickShorteningDoesNothingWhenEverythingIsProtected() {
        let source = clip("protected-all", seconds: 20)
        let original = snapshot([source])
        var current = original

        let keep = AutoEditShotHint(
            clipID: source.id,
            start: 0,
            end: 20
        )

        current.autoEditReport = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "",
                keeps: [keep]
            )
        )

        let candidate = AutoEditQuickEditor.Candidate(
            clipIndex: 0,
            originalIndex: 0,
            start: 5,
            end: 10
        )

        let result = AutoEditQuickEditor.shorten(
            snapshot: current,
            candidates: [candidate],
            change: .shorter
        )

        XCTAssertNil(result)
        XCTAssertEqual(current.clips, original.clips)
    }

    func testQuickLongerRestoresOnlyAutomaticCuts() async throws {
        let source = clip("quick-longer", seconds: 30)
        let original = snapshot([source])

        var first = source
        first.endTime = 10

        var last = source.duplicated()
        last.startTime = 15
        last.endTime = 30

        var report = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "短くまとめて",
                keeps: []
            )
        )

        report.fillReasons(current: [first, last])

        // 自動編集後に利用者が、さらに先頭の2秒を切った。
        first.startTime = 2
        first.isMuted = true
        last.isMuted = true
        first.audio.volume = 0.25
        last.audio.volume = 0.25

        var current = snapshot([first, last])
        current.autoEditReport = report

        let result = try await AutoEditQuickEditor.expand(
            snapshot: current,
            change: .longer
        )

        let output = try XCTUnwrap(result).snapshot

        XCTAssertGreaterThan(
            CompositionBuilder.totalDuration(for: output),
            CompositionBuilder.totalDuration(for: current)
        )

        XCTAssertFalse(output.clips.contains {
                $0.startTime < 1.99
            })

        XCTAssertTrue(output.clips.contains {
                $0.startTime <= 10.05 && $0.endTime >= 14.95
            })

        XCTAssertTrue(output.clips.allSatisfy { $0.isMuted })
        XCTAssertTrue(output.clips.allSatisfy {
                abs($0.audio.volume - 0.25) < 0.001
            })

        XCTAssertEqual(output.autoEditReport?.recipe?.order, "短くまとめて")
    }

    func testQuickLongerDoesNothingWithoutAutomaticCuts() async throws {
        let source = clip("quick-full", seconds: 12)
        let original = snapshot([source])
        var current = original

        var report = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "",
                keeps: []
            )
        )

        report.fillReasons(current: current.clips)
        current.autoEditReport = report

        let result = try await AutoEditQuickEditor.expand(
            snapshot: current,
            change: .longer
        )

        XCTAssertNil(result)
    }

    func testQuickTempoProtectsManuallyRestoredScene() throws {
        let source = clip("tempo", seconds: 20)
        let original = snapshot([source])
        var current = original

        var report = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "",
                keeps: []
            )
        )

        report.fillReasons(current: current.clips)
        report.rememberRestoredScene(AutoEditScene(
                clipIndex: 0,
                clipID: source.id,
                start: 6,
                end: 10
            ))

        current.autoEditReport = report

        let result = AutoEditQuickEditor.shorten(
            snapshot: current,
            candidates: [
                AutoEditQuickEditor.Candidate(
                    clipIndex: 0,
                    originalIndex: 0,
                    start: 6,
                    end: 10
                )
            ],
            change: .faster
        )

        XCTAssertNil(result)
    }

    @MainActor
    func testQuickEditUndoesInOneStep() throws {
        let source = clip("quick-undo", seconds: 20)
        let original = snapshot([source])
        var current = original

        var report = AutoEditReport(
            original: original,
            recipe: AutoEditReport.Recipe(
                settings: AutoEditSettings(),
                order: "テスト",
                keeps: []
            )
        )

        report.fillReasons(current: current.clips)
        current.autoEditReport = report
        current.subtitles = [cue(1, 3, "字幕を残す")]

        let result = try XCTUnwrap(
            AutoEditQuickEditor.shorten(
                snapshot: current,
                candidates: [
                    AutoEditQuickEditor.Candidate(
                        clipIndex: 0,
                        originalIndex: 0,
                        start: 10,
                        end: 14
                    )
                ],
                change: .shorter
            )
        )

        let project = EditorProject()
        project.restore(current)

        let history = EditorHistory()

        XCTAssertTrue(AutoEditQuickEditor.commit(
                result,
                replacing: current,
                project: project,
                history: history
            ))

        XCTAssertTrue(history.canUndo)
        XCTAssertNotEqual(project.snapshot(), current)

        history.undo(project)

        XCTAssertEqual(project.snapshot(), current)
        XCTAssertFalse(history.canUndo)
    }

    @MainActor
    func testQuickEditCannotOverwriteNewerWork() {
        let source = clip("quick-race", seconds: 10)
        let expected = snapshot([source])

        let project = EditorProject()
        project.restore(expected)
        project.subtitles = [cue(1, 2, "あとから書いた字幕")]

        let history = EditorHistory()
        let result = AutoEditQuickEditor.Result(
            snapshot: expected,
            seekTime: 0,
            message: ""
        )

        XCTAssertFalse(AutoEditQuickEditor.commit(
                result,
                replacing: expected,
                project: project,
                history: history
            ))

        XCTAssertEqual(project.subtitles.first?.text, "あとから書いた字幕")
        XCTAssertFalse(history.canUndo)
    }

    func testScenePlacement() {
        func item(_ clip: Int, _ start: Double) -> ScenePlacement.Item { .init(clip: clip, start: start) }
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 0), item(0, 20), item(1, 0)], clip: 0, start: 10), 1)
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 10), item(1, 0)], clip: 0, start: 2), 0)
        XCTAssertEqual(ScenePlacement.insertionIndex([item(0, 0), item(2, 0)], clip: 1, start: 5), 1)
        XCTAssertEqual(ScenePlacement.insertionIndex([], clip: 1, start: 5), 0)
        // 頭に出した見どころ(clip 1 の 40 秒)は目印にしない
        XCTAssertEqual(ScenePlacement.insertionIndex([item(1, 40), item(0, 0), item(1, 10), item(2, 0)], clip: 1, start: 45), 3)
        // 終わりの「いちばんの技」とそのスロー(clip 0 の 20〜24 秒)より後ろには入れない
        func part(_ clip: Int, _ start: Double, _ end: Double) -> ScenePlacement.Item { .init(clip: clip, start: start, end: end) }
        let skate = [part(0, 30, 31), part(0, 2, 6), part(0, 10, 13), part(1, 0, 4), part(0, 20, 24), part(0, 21, 23)]
        XCTAssertEqual(ScenePlacement.finale(skate), 4)
        XCTAssertEqual(ScenePlacement.insertionIndex(skate, clip: 0, start: 26), 3)
        XCTAssertEqual(ScenePlacement.insertionIndex(skate, clip: 1, start: 8), 4)
        XCTAssertEqual(ScenePlacement.insertionIndex(skate, clip: 0, start: 24), 5, "いちばんの技の続きは、そのすぐ後ろ")
        XCTAssertEqual(ScenePlacement.insertionIndex(skate + [part(1, 9, 11)], clip: 0, start: 26), 3)
        XCTAssertNil(ScenePlacement.finale([part(0, 0, 4), part(0, 4, 8), part(0, 9, 12)]))
    }

    /// 並べ替えても、字幕と文字は、付けた場面に付いていく。間に入ったほかの場面の上には出ない・始まりを切られても消えない
    func testCaptionsAndTextsStayWithTheirScenes() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        var before = input.snapshot
        before.clips = [before.clips[0]]
        let clip = before.clips[0]
        let origin = clip.startTime
        XCTAssertGreaterThan(clip.trimmedDuration, 9)
        // 1〜4 秒 → 7〜8 秒 → 5〜6 秒の順に並べる
        func shot(_ from: Double, _ to: Double) -> AutoEditShotHint { AutoEditShotHint(clipID: clip.id, start: origin + from, end: origin + to) }
        before.subtitles = [cue(1.5, 3, "一つの場面"), cue(3.4, 5.8, "二つにまたがる"), cue(7.2, 7.8, "別の場面")]
        before.textClips = [TextClip(text: "始まりが切れる", start: 0.2, duration: 2), TextClip(text: "またがる", start: 2, duration: 3.9),
                            TextClip(text: "全部", start: 0, duration: CompositionBuilder.totalDuration(for: before))]
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.addTransitions = false
        settings.targetDuration = 5
        settings.planHints = AutoEditPlanHints(shots: [shot(1, 4), shot(7, 8), shot(5, 6)], exclusiveShots: true)
        let made = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        let places = CompositionBuilder.timelineLayout(for: made)
        let middle = try XCTUnwrap(made.clips.firstIndex { $0.startTime > origin + 6.5 })
        let first = try XCTUnwrap(made.clips.firstIndex { $0.startTime < origin + 1.6 })
        func text(_ name: String) throws -> TextClip { try XCTUnwrap(made.textClips.first { $0.text == name }, name) }
        let across = try XCTUnwrap(made.subtitles.first { $0.text == "二つにまたがる" })
        XCTAssertLessThanOrEqual(across.end, places[middle].start + 0.05, "字幕が、間のほかの場面の上まで出ている")
        XCTAssertEqual(try text("始まりが切れる").start, places[first].start, accuracy: 0.05)
        XCTAssertGreaterThan(try text("始まりが切れる").duration, 0.9)
        XCTAssertLessThanOrEqual(try text("またがる").end, places[middle].start + 0.05)
        XCTAssertEqual(try text("全部").start, 0, accuracy: 0.05)
        XCTAssertEqual(try text("全部").end, CompositionBuilder.totalDuration(for: made), accuracy: 0.1)
    }

    func testReversedClipKeepsShownPictureAndMosaic() throws {
        var a = clip("a", seconds: 30)
        a.isReversed = true
        a.reversedURL = URL(fileURLWithPath: "/tmp/a-reversed.mov")
        // 逆再生なので、出力の 20〜30 秒に映るのは元素材の 0〜10 秒
        var before = snapshot([a], subtitles: [cue(21, 24, "さいごの話")])
        before.textClips = [mosaic(20, 10)]
        let lines = AutoEditScenes.lines(in: before)[0]
        XCTAssertEqual(lines[0].start, 6, accuracy: 0.01)
        XCTAssertEqual(lines[0].end, 9, accuracy: 0.01)
        let keep = AutoEditShotHint(clipID: a.id, start: 0, end: 10)
        let shown = AutoEditScenes.outputRanges(of: [keep], originals: [a], in: before)
        XCTAssertEqual(shown[0].start, 20, accuracy: 0.01)
        XCTAssertEqual(shown[0].end, 30, accuracy: 0.01)

        let project = EditorProject()
        var rest = a
        rest.startTime = 10
        project.restore(snapshot([rest]))
        let report = AutoEditReport(original: before)
        let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 0, end: 10)
        let time = try XCTUnwrap(project.restoreCutScene(scene, from: report))
        XCTAssertEqual(time, 20, accuracy: 0.05, "逆再生では元素材の頭が最後に映る")
        XCTAssertTrue(isCovered(project, from: time, to: time + 10), "逆再生の場面のモザイクが無い")
        XCTAssertTrue(project.subtitles.contains { $0.text == "さいごの話" })
    }

    func testAutoEditKeepsMosaicOnReversedFootage() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        var before = input.snapshot
        before.clips = [before.clips[0]]
        before.subtitles = []
        // 中身は見ないので、逆再生のファイルの代わりに元のファイルを入れておく
        before.clips[0].isReversed = true
        before.clips[0].reversedURL = before.clips[0].url
        let clip = before.clips[0]
        // 元素材の終わりの 2 秒(逆再生では出力の頭)だけを隠す
        before.textClips = [mosaic(0, 2)]
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.targetDuration = 3
        settings.planHints = AutoEditPlanHints(shots: [AutoEditShotHint(clipID: clip.id, start: clip.endTime - 3, end: clip.endTime)],
                                               exclusiveShots: true)
        let built = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        let project = EditorProject()
        project.restore(built)
        XCTAssertTrue(isCovered(project, from: 0, to: 1.9), "逆再生の映像のモザイクが別の所に付いた")
    }

    /// 始まりを切られたスタンプも、残った所には出す(前は丸ごと消えて、隠した顔が見えていた)
    func testAutoEditKeepsAStickerWhoseStartIsCut() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        var before = input.snapshot
        before.clips = [before.clips[0]]
        before.subtitles = []
        let clip = before.clips[0]
        let length = CompositionBuilder.totalDuration(for: before)
        before.textClips = [sticker(0.5, length - 0.5)]
        var settings = AutoEditSettings()
        settings.useBGMBeats = false
        settings.targetDuration = 3
        settings.planHints = AutoEditPlanHints(shots: [AutoEditShotHint(clipID: clip.id, start: clip.endTime - 3, end: clip.endTime)],
                                               exclusiveShots: true)
        let built = try await AutoEditor.build(snapshot: before, settings: settings, highlights: [], progress: nil)
        let left = built.textClips.filter(\.isSticker)
        XCTAssertEqual(left.count, 1)
        XCTAssertLessThan(left.first?.start ?? 9, 0.1, "始まりを切られたスタンプが消えた")
        XCTAssertGreaterThan(left.first?.end ?? 0, CompositionBuilder.totalDuration(for: built) - 0.1)
    }

    /// 会話で切ってもらった所は、「もう少し長く」で戻す所に入れない。自分で戻したら、もう覚えておかない
    func testScenesCutInTheChatAreRememberedUntilPutBack() throws {
        let a = clip("a", seconds: 30)
        var left = a
        left.endTime = 20
        var report = AutoEditReport(original: snapshot([a]),
                                    recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
        report.fillReasons(current: [left])
        XCTAssertEqual(report.recipe?.automaticCuts?.map { [$0.start, $0.end] }, [[20, 30]])
        // できあがりの 4〜8 秒を切ってもらった
        var head = left, tail = left.duplicated()
        head.endTime = 4
        tail.startTime = 8
        report.rememberAskedCuts([AutoEditShotHint(clipID: left.id, start: 4, end: 8)], in: snapshot([left]), shown: [head, tail])
        XCTAssertEqual(report.recipe?.askedCuts?.map { [$0.clipID.uuidString, "\($0.start)", "\($0.end)"] }, [[a.id.uuidString, "4.0", "8.0"]])
        // まだ映っている所は、切ったことにしない(同じ場面を 2 回使っているとき)
        var again = report
        again.recipe?.askedCuts = nil
        again.rememberAskedCuts([AutoEditShotHint(clipID: left.id, start: 4, end: 8)], in: snapshot([left]), shown: [head, tail, left])
        XCTAssertNil(again.recipe?.askedCuts)
        // 次の回でも、「もう少し長く」で戻す所には入れない
        var next = AutoEditReport(original: snapshot([a]), recipe: report.recipe)
        next.recipe?.automaticCuts = nil
        next.fillReasons(current: [head, tail])
        XCTAssertEqual(next.recipe?.automaticCuts?.map { [$0.start, $0.end] }, [[20, 30]])
        // 自分で一部を戻した
        report.rememberRestoredScene(AutoEditScene(clipIndex: 0, clipID: a.id, start: 4, end: 6))
        XCTAssertEqual(report.recipe?.askedCuts?.map { [$0.start, $0.end] }, [[6, 8]])
    }

    func testTextAcrossWholeCutGrowsWithRestoredScene() throws {
        let a = clip("a", seconds: 30)
        var before = snapshot([a])
        before.textClips = [TextClip(text: "見出し", start: 5, duration: 20)]
        var head = a; head.endTime = 10
        var tail = a.duplicated(); tail.startTime = 20
        var after = snapshot([head, tail])
        after.textClips = [before.textClips[0]]
        after.textClips[0].duration = 10
        let project = EditorProject()
        project.restore(after)
        let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 10, end: 20)
        XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: before)))
        XCTAssertEqual(project.textClips.count, 1)
        XCTAssertEqual(project.textClips[0].start, 5, accuracy: 0.05)
        XCTAssertEqual(project.textClips[0].end, 25, accuracy: 0.05)
    }

    func testOverlayGrowsOnlyByWhatTheEditRemoved() throws {
        let a = clip("a", seconds: 30)
        var photo = OverlayClip(url: URL(fileURLWithPath: "/tmp/photo.png"), isImage: true, name: "写真",
                                naturalSize: CGSize(width: 100, height: 100), sourceDuration: 3600, start: 5, duration: 20)
        photo.fadeIn = 0
        var before = snapshot([a])
        before.overlays = [photo]
        let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 10, end: 20)
        for (shortened, expected) in [(10.0, 25.0), (20.0, 25.0)] {
            var head = a; head.endTime = 10
            var tail = a.duplicated(); tail.startTime = 20
            var after = snapshot([head, tail])
            after.overlays = [photo]
            after.overlays[0].duration = shortened
            let project = EditorProject()
            project.restore(after)
            XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: before)))
            XCTAssertEqual(project.overlays.count, 1)
            XCTAssertEqual(project.overlays[0].start, 5, accuracy: 0.05)
            XCTAssertEqual(project.overlays[0].end, expected, accuracy: 0.05, "編集後の長さ \(shortened)")
        }
    }

    /// 場面を戻してワイプが元の長さに戻ったら、ワイプの顔も終わりまで隠れている
    func testRestoreKeepsTheFaceOnAWipeHidden() throws {
        let a = clip("a", seconds: 30)
        var wipe = OverlayClip(url: URL(fileURLWithPath: "/tmp/w.mov"), isImage: false, name: "w",
                               naturalSize: CGSize(width: 1080, height: 1920), sourceDuration: 60, start: 8, duration: 8)
        wipe.sourceStart = 5
        wipe.frame = NormalizedRect(x: 0.6, y: 0.05, width: 0.35, height: 0.35)
        var hidden = mosaic(9, 7)
        hidden.widthRatio = 0.1
        hidden.mosaic?.heightRatio = 0.06
        hidden.keyframes = [Keyframe(time: 0, center: NormalizedPoint(x: 0.775, y: 0.12), scale: 1, easing: .linear),
                            Keyframe(time: 7, center: NormalizedPoint(x: 0.775, y: 0.33), scale: 1, easing: .linear)]
        var before = snapshot([a])
        before.overlays = [wipe]
        before.textClips = [hidden]
        let scene = AutoEditScene(clipIndex: 0, clipID: a.id, start: 10, end: 12)
        let unit = CGSize(width: 1, height: 1)
        for wasMoved in [false, true] {
            let project = EditorProject()
            project.restore(before)
            var head = a; head.endTime = 10
            var tail = a.duplicated(); tail.startTime = 12
            project.clips = [head, tail]
            project.removeTimelineRange(from: 10, to: 12)
            XCTAssertEqual(project.overlays[0].end, 14, accuracy: 0.01)
            XCTAssertEqual(project.textClips.count, 1)
            // 位置が元の作品と違っていても(前の版で切った作品・あとから動かしたモザイク)、続きは元の作品のとおりに隠す
            if wasMoved { project.textClips[0].keyframes = [] }
            XCTAssertNotNil(project.restoreCutScene(scene, from: AutoEditReport(original: before)))
            XCTAssertEqual(project.overlays.count, 1)
            XCTAssertEqual(project.overlays[0].start, 8, accuracy: 0.01)
            XCTAssertEqual(project.overlays[0].end, 16, accuracy: 0.05)
            for t in stride(from: wasMoved ? 10.1 : 9.1, to: 15.9, by: 0.1) {
                let there = try XCTUnwrap(hidden.mosaicRect(at: t, in: unit))
                let isHidden = project.textClips.contains { item in
                    guard item.isMosaic, item.start <= t, item.end >= t,
                          let here = item.mosaicRect(at: t, in: unit) else { return false }
                    return abs(here.midX - there.midX) < 0.01 && abs(here.midY - there.midY) < 0.01
                }
                XCTAssertTrue(isHidden, "ワイプの顔が見えている \(String(format: "%.1f", t)) 秒 \(wasMoved)")
            }
        }
    }

    func testRejoinedClipIsNotListedAsCut() {
        var first = clip("a", seconds: 20)
        first.endTime = 10
        var second = first.duplicated()
        second.startTime = 10
        second.endTime = 20
        let report = AutoEditReport(original: snapshot([first, second]))
        var joined = first
        joined.endTime = 20
        XCTAssertTrue(report.cutScenes(current: [joined]).isEmpty)
    }

    func testSameFileTwiceListsTheMissingCopy() throws {
        let first = clip("a", seconds: 10)
        let second = first.duplicated()
        let report = AutoEditReport(original: snapshot([first, second]))
        let cuts = report.cutScenes(current: [first])
        XCTAssertEqual(cuts.reduce(0) { $0 + $1.scene.duration }, 10, accuracy: 0.01)
        XCTAssertTrue(cuts.allSatisfy { $0.scene.clipIndex == 1 })
        XCTAssertTrue(report.cutScenes(current: [first, first.duplicated()]).isEmpty)
    }

    func testTextAndDetachedAudioSpanningTwoRowsComeBackWhole() throws {
        var a = clip("a", seconds: 30)
        a.isMuted = true
        var before = snapshot([a])
        before.textClips = [TextClip(text: "見出し", start: 8, duration: 10)]
        var sound = NarrationClip(url: a.url, name: "音", start: 0, duration: 30)
        sound.track = 1
        before.narration = [sound]

        let project = EditorProject()
        var head = a; head.endTime = 10
        var tail = a.duplicated(); tail.startTime = 20
        var after = snapshot([head, tail])
        // 見出しは切れ目で短くなり、音は 2 つに分かれて残っている
        after.textClips = [before.textClips[0]]
        after.textClips[0].duration = 2
        var sound1 = sound; sound1.duration = 10
        var sound2 = sound; sound2.id = UUID(); sound2.start = 10; sound2.sourceStart = 20; sound2.duration = 10
        after.narration = [sound1, sound2]
        project.restore(after)
        let report = AutoEditReport(original: before)
        for (start, end) in [(10.0, 15.0), (15.0, 20.0)] {
            XCTAssertNotNil(project.restoreCutScene(AutoEditScene(clipIndex: 0, clipID: a.id, start: start, end: end), from: report))
        }
        var t = 8.1
        while t < 17.9 {
            XCTAssertTrue(project.textClips.contains { $0.text == "見出し" && $0.start <= t && $0.end >= t }, "見出しが \(t) 秒で切れた")
            t += 0.2
        }
        t = 0.1
        while t < 29.9 {
            let heard = project.narration.compactMap { $0.sourceTime(at: t) }
            XCTAssertEqual(heard.count, 1, "\(t) 秒の音の数")
            XCTAssertEqual(heard.first ?? -1, t, accuracy: 0.1)
            t += 0.5
        }
    }

    func testMosaicInsideTransitionFollowsNextClip() throws {
        var a = clip("a", seconds: 30)
        a.endTime = 10
        a.transition.type = .dissolve
        a.transition.duration = 1
        a.transition.keepsContent = false
        let b = clip("b", seconds: 10)
        let project = EditorProject()
        var after = snapshot([a, b])
        let next = CompositionBuilder.timelineLayout(for: after)[1].start
        XCTAssertLessThan(next, 9.9, "前後が重なるつなぎ")
        after.textClips = [mosaic(next, 0.5)]
        project.restore(after)
        var whole = a
        whole.endTime = 30
        let report = AutoEditReport(original: snapshot([whole, b]))
        XCTAssertNotNil(project.restoreCutScene(AutoEditScene(clipIndex: 0, clipID: a.id, start: 10, end: 15), from: report))
        let moved = CompositionBuilder.timelineLayout(for: project.snapshot())[2].start
        XCTAssertTrue(isCovered(project, from: moved, to: moved + 0.5), "次のクリップの頭のモザイクが置いていかれた")
    }

    func testProtectLeavesShortCutsElsewhere() {
        var plan = TalkCleanupPlan()
        plan.cuts = [TalkCleanupPlan.Cut(start: 1, end: 1.2, reason: .thinking), TalkCleanupPlan.Cut(start: 5, end: 8, reason: .nonSpeech)]
        plan.protect([(start: 6, end: 10)])
        XCTAssertEqual(plan.cuts.map { $0.end }, [1.2, 6])
    }

    func testReportSurvivesSaveAndReopen() throws {
        let url = MediaStore.mediaDirectory.appendingPathComponent("report-test-\(UUID().uuidString).mov")
        try FileManager.default.createDirectory(at: MediaStore.mediaDirectory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let a = Clip(url: url, duration: 30, naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                     hasAudio: true, thumbnail: nil, name: "a")
        var before = snapshot([a], subtitles: [cue(12, 15, "切った話")])
        before.textClips = [mosaic(10, 10)]
        var kept = a
        kept.endTime = 10
        var saved = snapshot([kept])
        var brief = SponsorBrief()
        brief.mustSay = ["新商品"]
        brief.maxSeconds = 60
        saved.sponsorBrief = brief
        saved.autoEditReport = AutoEditReport(original: before, reasons: [.init(clip: 0, start: 10, end: 30, text: "理由")],
                                              requests: [.init(request: "短く", result: .notDone, note: "")], notes: ["お知らせ"], usedAI: true)
        let id = UUID()
        XCTAssertTrue(ProjectStore.saveNow(saved, projectID: id))
        guard case .loaded(let opened, _) = ProjectStore.open(projectID: id) else { return XCTFail("開けない") }
        XCTAssertEqual(opened.sponsorBrief, brief)
        let report = try XCTUnwrap(opened.autoEditReport)
        XCTAssertEqual(report.requests, saved.autoEditReport?.requests)
        XCTAssertEqual(report.notes, ["お知らせ"])
        let cuts = report.cutScenes(current: opened.clips)
        XCTAssertEqual(cuts.reduce(0) { $0 + $1.scene.duration }, 20, accuracy: 0.05)
        XCTAssertTrue(cuts.allSatisfy { $0.reason == "理由" })
        let project = EditorProject()
        project.restore(opened)
        let time = try XCTUnwrap(project.restoreCutScene(cuts[0].scene, from: report))
        XCTAssertTrue(isCovered(project, from: time, to: time + min(10, cuts[0].scene.duration)))
    }

    func testAdditionsAndTheVeryFirstWorkSurviveSaveAndReopen() throws {
        let url = MediaStore.mediaDirectory.appendingPathComponent("first-work-\(UUID().uuidString).mov")
        try FileManager.default.createDirectory(at: MediaStore.mediaDirectory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let whole = Clip(url: url, duration: 30, naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                         hasAudio: true, thumbnail: nil, name: "a")
        var piece = whole.duplicated()
        piece.endTime = 12
        let recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        var report = AutoEditReport(original: snapshot([piece]), recipe: recipe)
        report.inheritFirst(from: AutoEditReport(original: snapshot([whole]), recipe: recipe))
        report.additions = .init(song: "picked.m4a", style: "poko", opening: UUID(), bed: true)
        report.moments = [.init(clip: 0, start: 2, end: 6, text: "箱を開けた所を残しました")]
        var saved = snapshot([piece])
        saved.autoEditReport = report
        let id = UUID()
        XCTAssertTrue(ProjectStore.saveNow(saved, projectID: id))
        guard case .loaded(let opened, _) = ProjectStore.open(projectID: id) else { return XCTFail("開けない") }
        let read = try XCTUnwrap(opened.autoEditReport)
        XCTAssertEqual(read.additions, report.additions)
        XCTAssertEqual(read.moments, report.moments)
        XCTAssertEqual(read.original.count, 2)
        XCTAssertEqual(try XCTUnwrap(read.firstOriginal?.clips.first).endTime, 30, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(read.original.first?.clips.first).endTime, 12, accuracy: 0.001)
    }

    /// できあがったあとに手で直したかを、開き直したあとも見分ける(元の動画から作り直すと消えるので、その前に伝える)
    @MainActor
    func testHandEditsAreNoticedAlsoAfterReopening() throws {
        let url = MediaStore.mediaDirectory.appendingPathComponent("hand-\(UUID().uuidString).mov")
        try FileManager.default.createDirectory(at: MediaStore.mediaDirectory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        func piece(_ from: Double, _ to: Double) -> Clip {
            var clip = Clip(url: url, duration: 30, naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                            hasAudio: true, thumbnail: nil, name: "a")
            clip.startTime = from
            clip.endTime = to
            clip.filter.adjustments.exposure = 0.3
            clip.speed = 1.1
            clip.geometry.zoom = 1.0 / 3 + 1
            return clip
        }
        var made = snapshot([piece(0, 1.0 / 3 + 7), piece(12.1, 20.7)], subtitles: [cue(1.0 / 3, 4.1, "はじめ"), cue(5, 7.7, "つぎ")])
        made.titleCards = [AutoEditor.titleCard("夏", settings: AutoEditSettings())]
        made.textClips = [TextClip(text: "文字", start: 0.1, duration: 2.3), mosaic(3, 2)]
        made.autoEditReport = AutoEditReport(original: snapshot([piece(0, 30)]),
                                             recipe: .init(settings: AutoEditSettings(), order: "", keeps: []))
        let project = EditorProject()
        project.restore(made)
        HandEdits.remember(project)
        XCTAssertFalse(HandEdits.exist(in: project.snapshot()))

        let id = UUID()
        XCTAssertTrue(ProjectStore.saveNow(project.snapshot(), projectID: id))
        defer { ProjectStore.delete(projectID: id) }
        guard case .loaded(let opened, _) = ProjectStore.open(projectID: id) else { return XCTFail("開けない") }
        XCTAssertNotNil(opened.autoEditReport?.recipe?.finished)
        XCTAssertFalse(HandEdits.exist(in: opened), "開き直しただけで、手で直したことになった")

        let edits: [(String, (inout ProjectSnapshot) -> Void)] = [
            ("色", { $0.clips[0].filter.adjustments.contrast += 0.1 }), ("速さ", { $0.clips[1].speed = 2 }),
            ("切れ目", { $0.clips[0].endTime -= 1 }), ("並べ替え", { $0.clips.swapAt(0, 1) }),
            ("つなぎ", { $0.clips[0].transition.type = .dissolve }), ("ズーム", { $0.clips[0].geometry.zoom = 2 }),
            ("音を消す", { $0.clips[1].isMuted = true }), ("字幕を直す", { $0.subtitles[0].text = "直した" }),
            ("題名", { $0.titleCards[0].title = "冬" }), ("文字", { $0.textClips[0].text = "直した" }),
            ("ナレーション", { $0.narration.append(NarrationClip(url: url, name: "声", start: 0, duration: 2)) }),
        ]
        for (name, edit) in edits {
            var changed = opened
            edit(&changed)
            XCTAssertTrue(HandEdits.exist(in: changed), name)
        }
        // 作り直しても残すもの・アプリがあとから入れるものは、数えない
        let kept: [(String, (inout ProjectSnapshot) -> Void)] = [
            ("曲の大きさ", { $0.audio.bgmVolume = 0.1 }), ("画面の形", { $0.canvas.aspect = .square }),
            ("字幕の見た目", { $0.subtitleStyle.sizeRatio *= 1.2 }), ("モザイク", { $0.textClips.append(self.mosaic(1, 2)) }),
            ("追いかけた点", { $0.clips[0].reframe.samples = [ReframeSample(time: 0, center: NormalizedPoint(x: 0.4, y: 0.5), confidence: 1)] }),
        ]
        for (name, edit) in kept {
            var changed = opened
            edit(&changed)
            XCTAssertNotEqual(changed, opened, name)
            XCTAssertFalse(HandEdits.exist(in: changed), name)
        }
        // 保存形式が変わる前の印とは比べない(アプリを新しくしただけで、手で直したことにしない)
        var older = opened
        older.autoEditReport?.recipe?.manualBaseline = VM4Baseline.capture(opened)
        older.autoEditReport?.recipe?.finished = Data([ProjectStore.markFormat &- 1]) + Data(repeating: 0, count: 32)
        XCTAssertFalse(HandEdits.exist(in: older))
        // そのときは、字幕・文字・切れ目だけを見る
        older.subtitles[0].text = "直した"
        XCTAssertTrue(HandEdits.exist(in: older))
    }

    /// 会話で頼んだ直しは、手で直したことにしない。先に手で直してあったら、そのあとも覚えている
    @MainActor
    func testFixesAskedInTheChatAreNotHandEdits() {
        let project = EditorProject()
        var made = snapshot([clip("a", seconds: 10)])
        made.autoEditReport = AutoEditReport(original: snapshot([clip("a", seconds: 30)]),
                                             recipe: .init(settings: AutoEditSettings(), order: "", keeps: []))
        project.restore(made)
        HandEdits.remember(project)

        var before = project.snapshot()
        project.clips[0].endTime = 8
        HandEdits.settle(project, from: before)
        XCTAssertFalse(HandEdits.exist(in: project.snapshot()))

        project.clips[0].speed = 1.5
        XCTAssertTrue(HandEdits.exist(in: project.snapshot()))
        before = project.snapshot()
        project.clips[0].endTime = 6
        HandEdits.settle(project, from: before)
        XCTAssertTrue(HandEdits.exist(in: project.snapshot()), "手で直したことを忘れた")
        // おまかせ編集をかけていない動画には、関係ない
        XCTAssertFalse(HandEdits.exist(in: snapshot([clip("a", seconds: 10)])))
    }

    func testFreeReportConfirmsActualLength() {
        let source = clip("duration", seconds: 30)
        let original = snapshot([source])

        var kept = source
        kept.endTime = 15

        let output = snapshot([kept])

        var settings = AutoEditSettings()
        settings.automaticLength = false
        settings.targetDuration = 15

        let report = AutoEditFreeVerification.evaluate(
            original: original,
            output: output,
            settings: settings,
            keeps: [],
            wish: "15秒にして",
            reading: AutoEditOrder.reading("15秒にして")
        )

        XCTAssertEqual(report.first?.result, .done)

        settings.targetDuration = 5

        let failed = AutoEditFreeVerification.evaluate(
            original: original,
            output: output,
            settings: settings,
            keeps: [],
            wish: "5秒にして",
            reading: AutoEditOrder.reading("5秒にして")
        )

        XCTAssertEqual(failed.first?.result, .notDone)
    }

    /// 「15秒以内に」は、短くてもよい。少しでも超えたら、できたことにしない(出す長さも切り上げる。「15 秒」と書くと、なぜだめか分からない)
    func testFreeReportChecksUpperLimit() throws {
        let source = clip("upper-limit", seconds: 30)
        var settings = AutoEditSettings()
        settings.targetDuration = 15
        settings.automaticLength = false
        settings.limit(to: 15)
        let expected: [(Double, AutoEditFreeVerification.Result)] = [(16, .notDone), (15.3, .notDone), (15, .done), (9, .done)]
        for (end, result) in expected {
            var kept = source
            kept.endTime = end
            let report = AutoEditFreeVerification.evaluate(original: snapshot([source]), output: snapshot([kept]), settings: settings, keeps: [],
                                                           wish: "15秒以内にして", reading: AutoEditOrder.reading("15秒以内にして"))
            let length = try XCTUnwrap(report.first)
            XCTAssertEqual(length.result, result, "\(end) 秒")
            XCTAssertTrue(length.note.contains(AutoEditOrder.durationText(end.rounded(.up))), length.note)
        }
    }

    /// 頼まれた長さに近くても、いまのプランで書き出せないなら「できた」にしない
    func testFreeReportKnowsTheLimitOfThePlan() {
        let source = clip("plan-limit", seconds: 400)
        var kept = source
        kept.endTime = 304
        var settings = AutoEditSettings()
        settings.targetDuration = 300
        settings.automaticLength = false
        for (limit, isDone) in [(nil, true), (600, true), (300, false)] as [(Double?, Bool)] {
            let request = AutoEditFreeVerification.lengthResult(
                original: snapshot([source]), output: snapshot([kept]), settings: settings, actual: 304, originalSeconds: 400, limit: limit
            )
            XCTAssertEqual(request.result == .done, isDone, "\(String(describing: limit))")
        }
        // 5 分 0.6 秒を「5 分」とは書かない
        let over = AutoEditFreeVerification.lengthResult(
            original: snapshot([source]), output: snapshot([kept]), settings: settings, actual: 300.6, originalSeconds: 400, limit: 300
        )
        XCTAssertEqual(over.result, .notDone)
        XCTAssertTrue(over.note.contains(AutoEditOrder.durationText(301)), over.note)
    }

    /// 声が映像より後まで続くときは、声の終わりまでを長さとして見る(書き出した動画と同じ)
    func testFreeReportCountsAVoiceAfterThePicture() {
        let source = clip("voice-after", seconds: 30)
        var kept = source
        kept.endTime = 14
        var output = snapshot([kept])
        output.narration = [NarrationClip(url: URL(fileURLWithPath: "/tmp/voice.m4a"), name: "声", start: 10, duration: 10)]
        var settings = AutoEditSettings()
        settings.targetDuration = 15
        settings.automaticLength = false
        settings.limit(to: 15)
        let report = AutoEditFreeVerification.evaluate(original: snapshot([source]), output: output, settings: settings, keeps: [],
                                                       wish: "15秒以内にして", reading: AutoEditOrder.reading("15秒以内にして"))
        XCTAssertEqual(report.first?.result, .notDone)
    }

    func testFreeReportChecksKeptFootage() {
        let source = clip("kept", seconds: 20)
        let original = snapshot([source])

        let hint = AutoEditShotHint(
            clipID: source.id,
            start: 5,
            end: 10
        )

        var full = source
        full.startTime = 4
        full.endTime = 12

        var partial = source
        partial.startTime = 4
        partial.endTime = 7

        var absent = source
        absent.startTime = 12
        absent.endTime = 15

        XCTAssertEqual(
            AutoEditFreeVerification.keepResult(
                hint: hint,
                original: original,
                output: snapshot([full])
            ).result,
                .done
        )

        XCTAssertEqual(
            AutoEditFreeVerification.keepResult(
                hint: hint,
                original: original,
                output: snapshot([partial])
            ).result,
                .partly
        )

        XCTAssertEqual(
            AutoEditFreeVerification.keepResult(
                hint: hint,
                original: original,
                output: snapshot([absent])
            ).result,
                .notDone
        )
    }

    func testFreeReportDoesNotClaimUnderstanding() {
        let source = clip("trip", seconds: 20)
        let original = snapshot([source])
        var settings = AutoEditSettings()
        settings.pace = .fast

        let report = AutoEditFreeVerification.evaluate(
            original: original,
            output: original,
            settings: settings,
            keeps: [],
            wish: "友達が笑っている場面を残して",
            reading: AutoEditOrder.reading("友達が笑っている場面を残して")
        )

        XCTAssertTrue(report.contains {
                $0.result == .notMine
            })
        XCTAssertFalse(report.contains {
                $0.request.contains("友達") && $0.result == .done
            })
    }

    func testFreeReportDoesNotOverclaimPace() {
        let source = clip("single", seconds: 20)
        let report = AutoEditFreeVerification.paceResult(
            output: snapshot([source]),
            pace: .fast
        )

        XCTAssertEqual(report.result, .read)
    }

    func testQuickEditDoesNotRestoreManuallyDeletedFootageAgain() {
        let source = clip("restore-again", seconds: 30)
        let original = snapshot([source])

        let allowed = AutoEditShotHint(
            clipID: source.id,
            start: 10,
            end: 15
        )

        let remaining = AutoEditQuickEditor.remainingAutomaticCuts(
            [allowed],
            current: [source],
            original: original
        )

        XCTAssertTrue(remaining.isEmpty)
    }

    func testUnknownRequestResultDoesNotBreakDecoding() throws {
        let data = Data(#"{"request":"a","result":"someday","note":""}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AutoEditReport.Request.self, from: data).result, .read)
    }

    // MARK: 案件チェック

    func testSponsorCheckDoesNotOverclaim() {
        var brief = SponsorBrief()
        brief.avoid = ["世界一", "★"]
        func item(_ s: ProjectSnapshot, _ id: String) -> SponsorCheckItem.Status? {
            SponsorCheck.run(brief, snapshot: s).first { $0.id == id }?.status
        }
        // 2 本目には字幕が無い
        var s = snapshot([clip("a", seconds: 10), clip("b", seconds: 10)], subtitles: [cue(1, 3, "こんにちは")])
        XCTAssertEqual(item(s, "avoid-世界一"), .unknown)
        s.clips[1].isMuted = true
        XCTAssertEqual(item(s, "avoid-世界一"), .pass)
        // 長いクリップに短い字幕が 1 つだけ
        let long = snapshot([clip("a", seconds: 120)], subtitles: [cue(1, 3, "こんにちは")])
        XCTAssertEqual(item(long, "avoid-世界一"), .unknown)
        // 記号だけの言葉・画面に出している訳文・透かし
        s.subtitles[0].text = "最高★です"
        XCTAssertEqual(item(s, "avoid-★"), .fail)
        s.subtitles[0].translatedText = "世界一"
        XCTAssertEqual(item(s, "avoid-世界一"), .pass)
        s.subtitleStyle.displayMode = .both
        XCTAssertEqual(item(s, "avoid-世界一"), .fail)
        s.subtitleStyle.displayMode = .original
        s.watermark.enabled = true
        s.watermark.text = "世界一の店"
        XCTAssertEqual(item(s, "avoid-世界一"), .fail)
        // PR の表示とは限らない文
        s.textClips = [TextClip(text: "広告なしで見る", start: 0, duration: 10)]
        XCTAssertEqual(item(s, "label"), .unknown)
        s.textClips.append(TextClip(text: "#PR", start: 0, duration: 10))
        XCTAssertEqual(item(s, "label"), .pass)
    }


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

    func testPickedLengthWinsOverTheOrderText() async {
        var settings = AutoEditSettings()
        settings.targetDuration = 60
        let picked = await AutoEditOrder.interpret("30秒のショートに", current: settings, keepsLength: true)
        XCTAssertEqual(picked.settings.targetDuration, 60)
        XCTAssertFalse(picked.usesOrderLength)
        XCTAssertEqual(picked.settings.style, .short)
        let open = await AutoEditOrder.interpret("30秒のショートに", current: settings)
        XCTAssertEqual(open.settings.targetDuration, 30)
        XCTAssertTrue(open.usesOrderLength)
    }

    func testAutomaticLengthIsNotLongerThanTheFootage() {
        XCTAssertEqual(AutoEditSettings.automaticTarget(footage: 12, vertical: false), 12)
        XCTAssertEqual(AutoEditSettings.automaticTarget(footage: 600, vertical: false), 210)
        XCTAssertEqual(AutoEditSettings.automaticTarget(footage: 600, vertical: true), 60)
        // クリップ 1 つのときは、短くても必ずどこかを詰める
        XCTAssertEqual(AutoEditSettings.clipTarget(footage: 14, vertical: true), 10)
        XCTAssertEqual(AutoEditSettings.clipTarget(footage: 40, vertical: false), 28)
        XCTAssertEqual(AutoEditSettings.clipTarget(footage: 600, vertical: true), 60)
        for footage in stride(from: 3.0, through: 900, by: 1) {
            XCTAssertLessThan(AutoEditSettings.clipTarget(footage: footage, vertical: footage.truncatingRemainder(dividingBy: 2) == 0), footage)
        }
    }
}
