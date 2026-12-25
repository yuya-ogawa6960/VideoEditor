import XCTest
import CoreGraphics
@testable import VideoEditor

// =====================================================================
// 話した言葉から見つけた言い直し・言いよどみを、できあがりから外すところの検査(1.12.139)。
// 見つけ方は SpokenTidyTests、切る間の選び方は TalkPlannerTests で確かめる。ここでは、合成した動画の「ひと息」を
// 言い直しに決めて、おまかせ編集・話の整理・字幕・結果の記録まで通す(音声認識はシミュレータでは使えないため)。
// =====================================================================

final class SpokenCutTests: XCTestCase {

    // MARK: 部品

    private func clip(_ name: String, from: Double, to: Double, duration: Double = 60) -> Clip {
        var clip = Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: duration,
                        naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                        hasAudio: true, thumbnail: nil, name: name)
        clip.startTime = from
        clip.endTime = to
        return clip
    }

    private func drop(_ before: Double, _ start: Double, _ end: Double, _ after: Double,
                      _ kind: SpokenTidy.Drop.Kind = .retake) -> SpokenTidy.Drop {
        SpokenTidy.Drop(before: before, start: start, end: end, after: after, kind: kind)
    }

    private func cue(_ start: Double, _ end: Double, _ text: String, words: [(String, Double, Double)] = []) -> SubtitleCue {
        var cue = SubtitleCue(start: start, end: end, text: text)
        cue.words = words.map { SubtitleWord(text: $0.0, start: $0.1, end: $0.2) }
        cue.cutTimed = !words.isEmpty
        return cue
    }

    /// 合成した動画の 1 本目(24 秒。2.6 秒話して 0.5 秒あける、のくり返しと、短いピッという音)と、その音の区間
    private func talkingInput() async throws -> (snapshot: ProjectSnapshot, clip: Clip, runs: [ClosedRange<Double>]) {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: [urls[0]], bgmURL: nil)
        try await HighlightAnalyzer.ensureVoiceRuns(snapshot: input.snapshot, progress: nil)
        let clip = try XCTUnwrap(input.snapshot.clips.first)
        let runs = TalkPlanner.normalized(HighlightAnalyzer.soundRuns(for: clip.id), lower: clip.startTime, upper: clip.endTime)
        return (input.snapshot, clip, runs)
    }

    /// 長く話しているひと息(1.5 秒以上)のうち n 番目を、使わない所にする
    private func phrase(_ n: Int, of runs: [ClosedRange<Double>], in clip: Clip) throws -> SpokenTidy.Drop {
        let long = runs.indices.filter { runs[$0].upperBound - runs[$0].lowerBound > 1.5 }
        guard long.indices.contains(n) else {
            XCTFail("話の区間が足りない: \(runs)")
            throw CocoaError(.featureUnsupported)
        }
        let k = long[n]
        return drop(k > 0 ? runs[k - 1].upperBound : clip.startTime, runs[k].lowerBound, runs[k].upperBound,
                    k + 1 < runs.count ? runs[k + 1].lowerBound : clip.endTime)
    }

    private func shared(_ clip: Clip, _ item: SpokenTidy.Drop) -> Double {
        min(clip.endTime, item.end) - max(clip.startTime, item.start)
    }

    // MARK: おまかせ編集を通す

    /// 言い直しに決めた所だけが消え、話し直した回は残る。字幕は残った言葉だけになり、記録とマーカーにも載る
    @MainActor
    func test01_autoEditLeavesOutTheRetake() async throws {
        let input = try await talkingInput()
        let first = try phrase(1, of: input.runs, in: input.clip)
        let second = try phrase(3, of: input.runs, in: input.clip)
        let middle = (first.start + first.end) / 2
        var snapshot = input.snapshot
        snapshot.subtitles = [
            cue(0.2, 2.4, "はじめの話"),
            // 言い直しの前の回と、話し直した回が 1 枚に入っている
            cue(first.start, first.after + 0.7, "今日は今日は晴れです", words: [
                ("今日は", first.start, middle), ("今日は", first.after, first.after + 0.3),
                ("晴れです", first.after + 0.3, first.after + 0.7)
            ]),
            // 使わない所の言葉だけ
            cue(second.start, second.end, "言い間違い", words: [("言い間違い", second.start, second.end)])
        ]
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.useBGMBeats = false
        settings.targetDuration = 20
        var asked: [UUID] = []
        let built = try await AutoEditor.build(snapshot: snapshot, settings: settings, highlights: [],
                                               readSpoken: { clips in
                                                   asked = clips.map { $0.id }
                                                   return [input.clip.id: [first, second]]
                                               }, progress: nil)
        XCTAssertEqual(asked, [input.clip.id], "話のクリップだけを、1 回だけ渡す")
        XCTAssertFalse(built.clips.isEmpty)
        for piece in built.clips {
            XCTAssertLessThanOrEqual(shared(piece, first), 0.02, "言い直しが残った: \(piece.startTime)〜\(piece.endTime)")
            XCTAssertLessThanOrEqual(shared(piece, second), 0.02, "言い直しが残った: \(piece.startTime)〜\(piece.endTime)")
        }
        for item in [first, second] {
            XCTAssertTrue(built.clips.contains { $0.startTime <= item.after + 0.02 && $0.endTime >= item.after + 0.5 },
                          "話し直した回が欠けた: \(item)")
        }
        // ほかの話は、どこも途中で切れていない
        for (k, run) in input.runs.enumerated() where abs(run.lowerBound - first.start) > 0.1 && abs(run.lowerBound - second.start) > 0.1 {
            XCTAssertTrue(built.clips.contains { $0.startTime <= run.lowerBound + 0.02 && $0.endTime >= run.upperBound - 0.02 },
                          "\(k) 番目の話が欠けた: \(run)")
        }

        // 字幕
        XCTAssertEqual(built.subtitles.map { $0.text }, ["はじめの話", "今日は晴れです"])
        let caption = try XCTUnwrap(built.subtitles.last)
        XCTAssertTrue(caption.cutTimed)
        XCTAssertFalse(caption.cutReview)
        XCTAssertEqual(caption.words.map { $0.text }, ["今日は", "晴れです"])
        let layout = CompositionBuilder.timelineLayout(for: built)
        let next = try XCTUnwrap(built.clips.firstIndex { $0.startTime <= first.after + 0.02 && $0.endTime >= first.after + 0.5 })
        let spokenAt = layout[next].start + first.after - built.clips[next].startTime
        XCTAssertEqual(caption.words.first?.start ?? -1, spokenAt, accuracy: 0.03, "残った言葉の時刻が、声と合っていない")
        XCTAssertGreaterThanOrEqual(caption.end, spokenAt + 0.6)

        // 記録・お知らせ・マーカー
        let planned = [input.clip.id: [first, second]]
        let dropped = AutoEditReport.droppedTalk(planned, originals: snapshot.clips, built: built.clips)
        XCTAssertEqual(dropped.count, 2)
        XCTAssertEqual(AutoEditReport.reasons(for: dropped).map { $0.kind }, ["retake", "retake"])
        var plan = TalkCleanupPlan()
        plan.count(dropped)
        XCTAssertEqual(plan.retakeCount, 2)
        XCTAssertEqual(plan.thinkingCount, 0)
        XCTAssertNotNil(plan.summaryText)
        XCTAssertTrue(plan.isEmpty, "もう外してあるので、あとの整理で切る所は無い")
        let project = EditorProject()
        project.restore(built)
        TalkCleanup.mark(dropped, built: built, on: project)
        XCTAssertEqual(project.markers.count, 2)
        for (marker, item) in zip(project.markers, dropped.sorted { $0.piece < $1.piece }) {
            XCTAssertEqual(marker.time, layout[item.piece].start, accuracy: 0.001)
        }
    }

    /// 言葉の時刻が分からない字幕は、文を変えずに「要確認」の印を付ける。言い直しを渡さなければ、今までどおり
    func test02_captionWithoutWordTimesIsMarked() async throws {
        let input = try await talkingInput()
        let item = try phrase(1, of: input.runs, in: input.clip)
        var snapshot = input.snapshot
        snapshot.subtitles = [cue(item.start, item.after + 0.7, "今日は今日は晴れです")]
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.useBGMBeats = false
        settings.targetDuration = 20
        let built = try await AutoEditor.build(snapshot: snapshot, settings: settings, highlights: [],
                                               readSpoken: { _ in [input.clip.id: [item]] }, progress: nil)
        XCTAssertEqual(built.subtitles.map { $0.text }, ["今日は今日は晴れです"])
        XCTAssertEqual(built.subtitles.first?.cutReview, true)
        XCTAssertLessThan(built.subtitles.first?.duration ?? 99, 1.2, "消えた声の分だけ短くなる")

        let plain = try await AutoEditor.build(snapshot: snapshot, settings: settings, highlights: [], progress: nil)
        XCTAssertTrue(plain.clips.contains { shared($0, item) > 1.5 }, "渡していないのに外した")
        XCTAssertEqual(plain.subtitles.first?.cutReview, false)
    }

    /// 話のクリップとして切っていないとき(「全部使う」・AI カットなど)は、組み立てたあとの整理で切る
    @MainActor
    func test03_cleanupCutsTheRetakeAfterTheBuild() async throws {
        let input = try await talkingInput()
        let item = try phrase(1, of: input.runs, in: input.clip)
        var options = TalkCleanupOptions(cutNonSpeech: false, cutRetakes: true, cutLookups: false)
        options.minimumSpeechShare = 0.35
        let plan = try await TalkCleanup.plan(snapshot: input.snapshot, subtitles: [], options: options,
                                              spoken: [input.clip.id: [item]])
        XCTAssertEqual(plan.cuts.count, 1)
        let cut = try XCTUnwrap(plan.cuts.first)
        XCTAssertEqual(cut.reason, .retake)
        XCTAssertTrue(cut.spoken)
        XCTAssertGreaterThanOrEqual(cut.start, item.before - 0.001)
        XCTAssertLessThanOrEqual(cut.start, item.start)
        XCTAssertGreaterThanOrEqual(cut.end, item.end)
        XCTAssertLessThanOrEqual(cut.end, item.after)
        let project = EditorProject()
        project.restore(input.snapshot)
        TalkCleanup.apply(plan, to: project)
        XCTAssertEqual(project.clips.count, 2)
        for piece in project.clips { XCTAssertLessThanOrEqual(shared(piece, item), 0.02) }

        // 言い直しを切らない設定では切らない
        options.cutRetakes = false
        options.cutNonSpeech = true
        let none = try await TalkCleanup.plan(snapshot: input.snapshot, subtitles: [], options: options,
                                              spoken: [input.clip.id: [item]])
        XCTAssertFalse(none.cuts.contains { $0.spoken })

        // 話していない所も一緒に詰めるとき、切る所と切る所の間に、一瞬だけのカットが残らない
        options.cutRetakes = true
        let both = try await TalkCleanup.plan(snapshot: input.snapshot, subtitles: [], options: options,
                                              spoken: [input.clip.id: [item]])
        XCTAssertEqual(both.cuts.filter { $0.spoken }.count, 1)
        let tidy = EditorProject()
        tidy.restore(input.snapshot)
        TalkCleanup.apply(both, to: tidy)
        for piece in tidy.clips {
            XCTAssertLessThanOrEqual(shared(piece, item), 0.02)
            XCTAssertGreaterThanOrEqual(piece.trimmedDuration, 0.2, "一瞬だけのカットが残った: \(piece.startTime)〜\(piece.endTime)")
        }
    }

    /// クリップの頭の言いよどみは、頭から切る(その前の、音の無い一瞬だけのカットを残さない)
    func test04_openingFillerIsCutFromTheHead() async throws {
        let input = try await talkingInput()
        let found = try phrase(1, of: input.runs, in: input.clip)
        var snapshot = input.snapshot
        // 前の話のあとの間から始まるクリップ
        let start = (found.before + found.start) / 2
        snapshot.clips[0].startTime = start
        let item = drop(start, found.start, found.end, found.after, .filler)
        var options = TalkCleanupOptions(cutNonSpeech: true, cutRetakes: false, cutLookups: false)
        options.minimumSpeechShare = 0.35
        let plan = try await TalkCleanup.plan(snapshot: snapshot, subtitles: [], options: options,
                                              spoken: [snapshot.clips[0].id: [item]])
        let cut = try XCTUnwrap(plan.cuts.first { $0.spoken })
        XCTAssertEqual(cut.reason, .thinking)
        XCTAssertEqual(cut.start, 0, accuracy: 0.001)
        XCTAssertEqual(cut.end, item.after - 0.15 - start, accuracy: 0.11)
    }

    // MARK: 数だけの検査

    /// できあがりが短くなりすぎないようにする順番: 話していない所 → 字幕の言葉から見つけた所。
    /// 話した言葉から見つけた言い直しは、ほとんど無くなってしまうとき以外は切る
    func test05_limitKeepsWhatWasHeard() {
        var plan = TalkCleanupPlan()
        plan.cuts = [
            TalkCleanupPlan.Cut(start: 0, end: 3, reason: .nonSpeech),
            TalkCleanupPlan.Cut(start: 5, end: 8, reason: .lookup),
            TalkCleanupPlan.Cut(start: 10, end: 12, reason: .retake, spoken: true),
            TalkCleanupPlan.Cut(start: 14, end: 14.5, reason: .thinking)
        ]
        func left(_ built: Double) -> [Double] {
            var copy = plan
            copy.limit(to: built)
            return copy.cuts.map { $0.start }
        }
        XCTAssertEqual(left(40), [0, 5, 10, 14])
        XCTAssertEqual(left(20), [10, 14])
        XCTAssertEqual(left(8), [10])
        XCTAssertEqual(left(2.5), [])
        XCTAssertEqual(left(0), [0, 5, 10, 14])
    }

    /// 残す場面に少しでもかかる言い直しは、まるごと残す(言葉の途中で切らない)
    func test06_keptSceneProtectsTheWholeRetake() {
        var plan = TalkCleanupPlan()
        plan.cuts = [
            TalkCleanupPlan.Cut(start: 1, end: 4, reason: .retake, spoken: true),
            TalkCleanupPlan.Cut(start: 10, end: 13, reason: .retake, spoken: true),
            TalkCleanupPlan.Cut(start: 20, end: 24, reason: .nonSpeech)
        ]
        plan.protect([(start: 3, end: 6), (start: 22, end: 30)])
        XCTAssertEqual(plan.cuts.map { $0.start }, [10, 20])
        XCTAssertEqual(plan.cuts.map { $0.end }, [13, 22])
    }

    /// 結果の記録: そこだけが無くなって、次の話が残っているものだけを数える
    func test07_reportCountsOnlyRealDrops() {
        let original = clip("a", from: 0, to: 40)
        func piece(_ from: Double, _ to: Double) -> Clip { clip("a", from: from, to: to) }
        let found = [original.id: [drop(4, 4.8, 6, 6.7), drop(20, 20.5, 21, 21.6, .filler)]]
        func count(_ built: [Clip]) -> [Int] {
            AutoEditReport.droppedTalk(found, originals: [original], built: built).map { $0.piece }
        }
        XCTAssertEqual(count([piece(0, 4.6), piece(6.55, 20.3), piece(21.45, 40)]), [1, 2])
        // 長さに合わせて、前後ごと外れた
        XCTAssertEqual(count([piece(0, 4.6)]), [])
        // 必ず残す場面として残った
        XCTAssertEqual(count([piece(0, 20.3), piece(21.45, 40)]), [1])
        XCTAssertEqual(count([piece(0, 40)]), [])
        XCTAssertTrue(AutoEditReport.droppedTalk([:], originals: [original], built: [original]).isEmpty)
        let reasons = AutoEditReport.reasons(for: AutoEditReport.droppedTalk(found, originals: [original],
                                                                             built: [piece(0, 4.6), piece(6.55, 20.3), piece(21.45, 40)]))
        XCTAssertEqual(reasons.map { $0.kind }, ["retake", "thinking"])
        XCTAssertEqual(reasons.map { $0.start }, [4, 20])
    }

    /// 話している言語の見当(字幕があれば、字幕の文字で決める)
    @MainActor
    func test08_likelyLanguageFollowsTheCaptions() {
        XCTAssertEqual(SpokenReader.likelyLanguage(captions: [cue(0, 1, "こんにちは"), cue(1, 2, "OK")]), .japanese)
        XCTAssertEqual(SpokenReader.likelyLanguage(captions: [cue(0, 1, "Hello"), cue(1, 2, "See you")]), .english)
    }
}
