import XCTest
@testable import VideoEditor

// =====================================================================
// 話のクリップの切り方(TalkPlanner)の検査(1.12.138)。
// 「声かもしれない音の途中では切らない。切るのは音のない間だけ」を、数字だけで確かめる。動画は使わない。
// 期待の数字は、同じ計算を別に書いたもので出して、本物の動画の音の測定でも確かめてある。
// 話していない間(食べる・手を動かす所)を少し見せる分と、言い直し・言いよどみを外す分(1.12.139)も、ここで確かめる。
// =====================================================================

final class TalkPlannerTests: XCTestCase {

    private func track(_ lower: Double, _ upper: Double, _ runs: [(Double, Double)],
                       keeps: [(Double, Double)] = []) -> TalkPlanner.Track {
        var track = TalkPlanner.Track(lower: lower, upper: upper, runs: runs.map { $0.0...$0.1 })
        track.keeps = keeps.map { $0.0...$0.1 }
        return track
    }

    /// track に、話していない間の見せ場(quietScenes)を付ける
    private func withScenes(_ lower: Double, _ upper: Double, _ runs: [(Double, Double)],
                            keeps: [(Double, Double)] = []) -> TalkPlanner.Track {
        var item = track(lower, upper, runs, keeps: keeps)
        let tidy = TalkPlanner.normalized(item.runs, lower: lower, upper: upper)
        item.scenes = TalkPlanner.quietScenes(after: tidy, upper: upper)
        return item
    }

    /// 使わない音(前の音の終わり・始まり・終わり・次の音の始まり)
    private func drop(_ before: Double, _ start: Double, _ end: Double, _ after: Double) -> SpokenTidy.Drop {
        SpokenTidy.Drop(before: before, start: start, end: end, after: after, kind: .retake)
    }

    /// 2〜8 秒に 2 つ(間 0.4 秒)、12〜15 秒に 1 つ、30〜36 秒に 2 つ(間 0.3 秒)の音がある 60 秒の素材
    private let sample: [(Double, Double)] = [(2, 5), (5.4, 8), (12, 15), (30, 33), (33.3, 36)]

    /// 切れ端の端が音の途中に無い・素材の範囲の中・順に並んで重ならない
    private func assertClean(_ outcome: TalkPlanner.Outcome, _ tracks: [TalkPlanner.Track], _ note: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(outcome.pieces.count, tracks.count, note, file: file, line: line)
        for (t, rows) in outcome.pieces.enumerated() where t < tracks.count {
            let runs = TalkPlanner.normalized(tracks[t].runs, lower: tracks[t].lower, upper: tracks[t].upper)
            var previousEnd: Double? = nil
            for row in rows {
                XCTAssertGreaterThan(row.upperBound, row.lowerBound, note, file: file, line: line)
                XCTAssertGreaterThanOrEqual(row.lowerBound, tracks[t].lower - 1e-6, note, file: file, line: line)
                XCTAssertLessThanOrEqual(row.upperBound, tracks[t].upper + 1e-6, note, file: file, line: line)
                if let previousEnd {
                    XCTAssertGreaterThanOrEqual(row.lowerBound, previousEnd + 0.009, "切れ端が重なった \(note)", file: file, line: line)
                }
                previousEnd = row.upperBound
                for run in runs {
                    for edge in [row.lowerBound, row.upperBound] {
                        XCTAssertFalse(edge > run.lowerBound + 0.011 && edge < run.upperBound - 0.011,
                                       "音の途中で切った: \(edge) は \(run) の中 \(note)", file: file, line: line)
                    }
                }
            }
        }
    }

    private func assertPieces(_ rows: [ClosedRange<Double>], _ expected: [(Double, Double)],
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(rows.count, expected.count, "切れ端の数: \(rows)", file: file, line: line)
        for (row, want) in zip(rows, expected) {
            XCTAssertEqual(row.lowerBound, want.0, accuracy: 0.01, "\(rows)", file: file, line: line)
            XCTAssertEqual(row.upperBound, want.1, accuracy: 0.01, "\(rows)", file: file, line: line)
        }
    }

    /// 全部の音が入る長さなら、音は 1 つも外さず、間だけを頼まれた長さまで詰める
    func test01_allSoundFits_onlyPausesShrink() throws {
        let tracks = [track(0, 60, sample)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 30))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(0, 18), (27, 39)])
        XCTAssertEqual(outcome.total, 30, accuracy: 0.05)
        XCTAssertEqual(outcome.droppedBlocks, 0)
    }

    /// 素材より長く頼まれたら、どこも切らない
    func test02_longerThanTheFootageKeepsEverything() throws {
        let tracks = [track(0, 60, sample)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 100))
        assertPieces(outcome.pieces[0], [(0, 60)])
    }

    /// 入りきらないときは、話のまとまりごとに外す(音の途中では切らない)
    func test03_tightLengthDropsWholeBlocks() throws {
        let tracks = [track(0, 60, sample)]
        let two = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 16))
        assertClean(two, tracks)
        assertPieces(two.pieces[0], [(1, 9), (29, 37)])
        XCTAssertEqual(two.droppedBlocks, 1)
        let one = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 8))
        assertClean(one, tracks)
        assertPieces(one.pieces[0], [(1, 9)])
        XCTAssertEqual(one.droppedBlocks, 2)
    }

    /// 必ず残す場面にかかる音は、長さが足りなくても残す
    func test04_mustKeepSceneSurvives() throws {
        let tracks = [track(0, 60, sample, keeps: [(30.5, 32)])]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 8))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(1.2, 5.25), (29.2, 33.15)])
        XCTAssertTrue(outcome.pieces[0].contains { $0.lowerBound <= 30 && $0.upperBound >= 33 }, "残す場面の音が欠けた")
    }

    /// いちばん短い話より短く頼まれても、音の途中では切らない(最初の間まで使う。長さは少し超える)
    func test05_shorterThanAnyTalkStillEndsAtAPause() throws {
        let tracks = [track(0, 60, sample)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 3))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(1.7, 5.25)])
    }

    /// 短い間(詰めても少ししか縮まない)は切らない。少しだけ飛ぶ所を作らない
    func test06_shortPauseIsNotCut() throws {
        let tracks = [track(0, 20, [(0, 3), (3.9, 6), (10, 12)])]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 12))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(0, 7.333), (8.667, 13.333)])
    }

    /// ひと声だけの短い音: 余裕があれば前後の間ごと残し、足りないときは先に外す
    func test07_singleShortSound() throws {
        let tracks = [track(0, 30, [(5, 5.4), (20, 24)])]
        let roomy = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 15))
        assertClean(roomy, tracks)
        assertPieces(roomy.pieces[0], [(2.35, 8.05), (17.35, 26.65)])
        let tight = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 4.5))
        assertClean(tight, tracks)
        assertPieces(tight.pieces[0], [(19.7, 24.3)])
    }

    /// 長く続く話が入りきらないときは、頭から間のある所までを使う。長いまとまりは、いちばん長い間で分ける
    func test08_longTalkEndsAtAPause() throws {
        let runs: [(Double, Double)] = [(1, 4), (4.5, 9), (9.3, 13), (13.4, 18), (18.9, 23), (23.3, 27)]
        let tracks = [track(0, 40, runs)]
        var whole = TalkPlanner.Options()
        whole.maxBlock = 30
        let prefix = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 10, options: whole))
        assertClean(prefix, tracks)
        assertPieces(prefix.pieces[0], [(0, 9.15)])
        var split = TalkPlanner.Options()
        split.maxBlock = 12
        let parts = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 10, options: split))
        assertClean(parts, tracks)
        assertPieces(parts.pieces[0], [(0, 4.35), (18.15, 23.15)])
    }

    /// 素材が 2 本あれば、長さを分け合う(どちらからも 1 つは入る)
    func test09_twoClipsShareTheLength() throws {
        let tracks = [track(0, 30, [(2, 6), (12, 16)]), track(100, 130, [(105, 109), (120, 124)])]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 12))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(1, 7)])
        assertPieces(outcome.pieces[1], [(119, 125)])
    }

    /// ほかの素材とつなぐ側(最初の頭と最後の終わり)には、つなぎで音が重なる分の余白を残す
    func test10_edgeRoom() throws {
        let tracks = [track(0, 30, [(5, 9), (15, 19)])]
        var options = TalkPlanner.Options()
        options.edgeRoom = 0.65
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 9.5, options: options))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(4, 10)])
    }

    func test11_noSoundAndTidying() {
        XCTAssertNil(TalkPlanner.plan(tracks: [track(0, 30, [])], budget: 10))
        XCTAssertNil(TalkPlanner.plan(tracks: [track(0, 30, [(1, 2)])], budget: 0))
        let tidy = TalkPlanner.normalized([5.0...6.0, 5.5...7.0, 7.03...8.0, 20.0...20.02, -3.0...1.0, 29.0...40.0],
                                          lower: 0, upper: 30)
        XCTAssertEqual(tidy.count, 3)
        assertPieces(tidy, [(0, 1), (5, 8), (29, 30)])
    }

    /// 言葉のあと 3 秒以上話していない所の頭が、見せ場になる(間の 4 割。1.2〜2 秒)
    func test13_quietMomentsBecomeScenes() {
        let tidy = TalkPlanner.normalized(sample.map { $0.0...$0.1 }, lower: 0, upper: 60)
        assertPieces(TalkPlanner.quietScenes(after: tidy, upper: 60), [(8, 9.6), (15, 17), (36, 38)])
        assertPieces(TalkPlanner.quietScenes(after: tidy, upper: 60, shortest: 1.0, longest: 1.6),
                     [(8, 9.6), (15, 16.6), (36, 37.6)])
        // 間が 2.9 秒なら見せ場にしない、3 秒ならする。素材の終わりまでが短ければしない
        assertPieces(TalkPlanner.quietScenes(after: [0.0...1.0, 3.9...5.0, 8.0...9.0], upper: 10), [(5, 6.2)])
        XCTAssertTrue(TalkPlanner.quietScenes(after: [], upper: 10).isEmpty)
    }

    /// 見せ場は、直前の言葉に続けて見せる。入りきらないときは、入る分だけ
    func test14_quietMomentIsShownAfterTheLine() throws {
        let tracks = [withScenes(0, 60, sample)]
        let roomy = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 24))
        assertClean(roomy, tracks)
        assertPieces(roomy.pieces[0], [(0.867, 9.6), (10.867, 17), (28.867, 38)])
        XCTAssertEqual(roomy.shownScenes, 3)
        XCTAssertEqual(roomy.total, 24, accuracy: 0.05)

        let fitted = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 20))
        assertClean(fitted, tracks)
        assertPieces(fitted.pieces[0], [(1.65, 9.6), (11.65, 15.35), (29.65, 38)])
        XCTAssertEqual(fitted.shownScenes, 2)

        let tight = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 16))
        assertClean(tight, tracks)
        assertPieces(tight.pieces[0], [(1.7, 9.6), (29.7, 38)])
        XCTAssertEqual(tight.droppedBlocks, 1)
        XCTAssertEqual(tight.shownScenes, 2)

        let tiny = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 8))
        assertClean(tiny, tracks)
        assertPieces(tiny.pieces[0], [(1.6, 9.6)])
        XCTAssertEqual(tiny.shownScenes, 1)
        // 見せ場を付けなければ、今までと同じ
        let plain = try XCTUnwrap(TalkPlanner.plan(tracks: [track(0, 60, sample)], budget: 8))
        assertPieces(plain.pieces[0], [(1, 9)])
        XCTAssertEqual(plain.shownScenes, 0)
    }

    /// 見せ場のすぐあとの短い声(リアクション)は、ほかの短い話より先に残す
    func test15_reactionAfterAQuietMomentSurvives() throws {
        let runs: [(Double, Double)] = [(1, 5), (10, 10.4), (12.5, 13.7), (30, 34)]
        let plain = try XCTUnwrap(TalkPlanner.plan(tracks: [track(0, 40, runs)], budget: 11.5))
        assertPieces(plain.pieces[0], [(0, 5.3), (12.2, 14), (29.7, 34.3)])
        let tracks = [withScenes(0, 40, runs)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 11.5))
        assertClean(outcome, tracks)
        assertPieces(outcome.pieces[0], [(0, 5.42), (9.58, 10.82), (29.58, 34.42)])
    }

    /// 見せ場のために、話を大きく外すことはしない(外れる話が、空けたい長さの 2 倍を超えるなら空けない)
    func test16_talkIsNotTradedForQuietMoments() throws {
        let runs: [(Double, Double)] = [(1, 5), (10, 10.4), (13, 21), (22.6, 30), (34, 41)]
        let tracks = [withScenes(0, 45, runs)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 30))
        assertClean(outcome, tracks)
        XCTAssertEqual(outcome.droppedBlocks, 0)
        XCTAssertEqual(outcome.shownScenes, 0)
        assertPieces(outcome.pieces[0], [(0, 5.3), (9.7, 10.7), (12.7, 21.3), (22.3, 30.3), (33.7, 41.3)])
        // 余りがあれば見せる
        let shorter = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 24))
        assertClean(shorter, tracks)
        assertPieces(shorter.pieces[0], [(0, 7), (9.7, 10.7), (12.7, 21.3), (33.7, 41.3)])
        XCTAssertEqual(shorter.shownScenes, 1)
    }

    /// 動きが落ち着く所まで見せると長い見せ場も、入りきらなければ短くして見せる(丸ごと消さない)
    func test16b_longQuietMomentsAreShortenedNotDropped() throws {
        var runs: [(Double, Double)] = []
        for k in 0..<8 { runs.append((Double(k) * 8 + 1, Double(k) * 8 + 5)) }
        let usual = withScenes(0, 64, runs)
        var long = usual
        // どの間も、動きが落ち着くのは 3 秒後(次の話の 1 秒前)
        long.scenes = runs.map { $0.1...($0.1 + 3) }
        var brief = long
        brief.briefScenes = usual.scenes
        for budget in [36.0, 40, 44, 50] {
            let before = try XCTUnwrap(TalkPlanner.plan(tracks: [usual], budget: budget))
            let now = try XCTUnwrap(TalkPlanner.plan(tracks: [brief], budget: budget))
            assertClean(now, [brief])
            XCTAssertEqual(now.shownScenes, before.shownScenes, "\(budget) 秒")
            XCTAssertLessThanOrEqual(now.total, budget * 1.03 + 0.05)
        }
        // 余りがあれば、落ち着く所(4 秒後)まで見せる
        var wide: [(Double, Double)] = []
        for k in 0..<8 { wide.append((Double(k) * 12 + 1, Double(k) * 12 + 5)) }
        var roomy = withScenes(0, 96, wide)
        roomy.briefScenes = roomy.scenes
        roomy.scenes = wide.map { $0.1...($0.1 + 4) }
        let shown = try XCTUnwrap(TalkPlanner.plan(tracks: [roomy], budget: 75))
        assertClean(shown, [roomy])
        roomy.briefScenes = []
        XCTAssertEqual(shown.pieces, try XCTUnwrap(TalkPlanner.plan(tracks: [roomy], budget: 75)).pieces)
        XCTAssertEqual(shown.shownScenes, 8)
    }

    /// 同じ点数の見せ場は、頭から順ではなく全体から選ぶ。見どころにかかっている見せ場は先に選ぶ
    func test17_quietMomentsAreSpreadOverTheClip() throws {
        var runs: [(Double, Double)] = []
        for k in 0..<8 { runs.append((Double(k) * 8 + 1, Double(k) * 8 + 5)) }
        let tracks = [withScenes(0, 64, runs)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: tracks, budget: 40))
        assertClean(outcome, tracks)
        XCTAssertEqual(outcome.shownScenes, 3)
        // 1・5・8 番目の話のあとだけ、見せ場の分だけ長い
        assertPieces(outcome.pieces[0], [(0, 6.6), (8.7, 13.3), (16.7, 21.3), (24.7, 29.3), (32.7, 38.6),
                                         (40.7, 45.3), (48.7, 53.3), (56.7, 62.2)])

        var scored = tracks[0]
        scored.scores = [(start: 45, end: 47, score: 0.9)]
        let picked = try XCTUnwrap(TalkPlanner.plan(tracks: [scored], budget: 36))
        assertClean(picked, [scored])
        // 6 番目の話のあと(45〜46.6 秒)は見どころにかかっているので、先に見せる
        XCTAssertTrue(picked.pieces[0].contains { abs($0.lowerBound - 40.7) < 0.01 && abs($0.upperBound - 46.6) < 0.01 },
                      "\(picked.pieces[0])")
    }

    /// いろいろな音の並び・長さ・余白で 2,400 通り作っても、音の途中で切らない
    func test12_manyPatternsNeverCutInsideASound() {
        var seed: UInt64 = 12345
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % 10000) / 10000
        }
        for trial in 0..<400 {
            var tracks: [TalkPlanner.Track] = []
            let trackCount = 1 + Int(next() * 3)
            for _ in 0..<trackCount {
                let lower = next() * 20
                var t = lower + next() * 3
                var runs: [(Double, Double)] = []
                let runCount = 1 + Int(next() * 40)
                for _ in 0..<runCount {
                    let length = 0.3 + next() * next() * 12
                    runs.append((t, t + length))
                    t += length + 0.1 + next() * next() * 6
                }
                let upper = t + next() * 3
                var keeps: [(Double, Double)] = []
                if next() < 0.3 {
                    let k = lower + next() * (upper - lower)
                    keeps.append((k, min(upper, k + 1 + next() * 4)))
                }
                // 半分は、話していない間の見せ場つきで確かめる
                tracks.append(trial % 4 < 2 ? withScenes(lower, upper, runs, keeps: keeps)
                                            : track(lower, upper, runs, keeps: keeps))
            }
            let footage = tracks.reduce(0.0) { $0 + ($1.upper - $1.lower) }
            for ratio in [0.03, 0.15, 0.4, 0.7, 0.95, 1.2] {
                let budget = footage * ratio
                var options = TalkPlanner.Options()
                options.maxBlock = min(20, max(8, budget / 4))
                options.edgeRoom = trial % 2 == 1 ? 0.4 : 0
                options.roomMinimum = [0.2, 0.3, 0.45][trial % 3]
                guard let outcome = TalkPlanner.plan(tracks: tracks, budget: budget, options: options) else {
                    XCTFail("何も返らない: trial \(trial) ratio \(ratio)")
                    continue
                }
                assertClean(outcome, tracks, "trial \(trial) ratio \(ratio)")
                XCTAssertTrue(outcome.pieces.contains { !$0.isEmpty }, "切れ端が 1 つも無い: trial \(trial) ratio \(ratio)")
            }
        }
    }

    /// 言い直しの前の回は、長さが余っていても使わない。その前の間は残し、話し直した回の頭は 0.15 秒だけあける
    func test18_droppedSoundIsNeverUsed() throws {
        var item = track(0, 20, [(1, 4), (4.8, 6.0), (6.7, 10), (10.5, 13)])
        item.drops = [drop(4, 4.8, 6.0, 6.7)]
        let roomy = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 20))
        assertClean(roomy, [item])
        assertPieces(roomy.pieces[0], [(0, 4.65), (6.55, 20)])
        let fitted = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 12))
        assertClean(fitted, [item])
        assertPieces(fitted.pieces[0], [(0, 4.65), (6.55, 13.9)])
        XCTAssertEqual(fitted.droppedBlocks, 0)

        // 頭の言いよどみ: 話の少し前から始める
        var opening = track(0, 15, [(1, 1.6), (2.2, 6), (6.5, 9)])
        opening.drops = [drop(0, 1, 1.6, 2.2)]
        let started = try XCTUnwrap(TalkPlanner.plan(tracks: [opening], budget: 9))
        assertClean(started, [opening])
        assertPieces(started.pieces[0], [(1.75, 10.75)])

        // 使わない音しか無ければ、話としては何も選ばない
        var nothing = track(0, 20, [(1, 2)])
        nothing.drops = [drop(0, 1, 2, 20)]
        XCTAssertNil(TalkPlanner.plan(tracks: [nothing], budget: 10))
    }

    /// 間が短くて 1 つの音に見えていても、使わない所の前後の音のない所で分ける
    func test19_dropInsideOneSoundSplitsIt() throws {
        let parts = TalkPlanner.separated([1.0...9.0, 12.0...14.0], drops: [drop(4.0, 4.25, 5.0, 5.3)])
        assertPieces(parts.runs, [(1, 4), (4.25, 5), (5.3, 9), (12, 14)])
        XCTAssertEqual(parts.dropped, [false, true, false, false])
        var item = track(0, 12, [(1, 9)])
        item.drops = [drop(4.0, 4.25, 5.0, 5.3)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 20))
        assertPieces(outcome.pieces[0], [(0, 4.125), (5.15, 12)])
    }

    /// 必ず残す場面の中は、言い直しでも外さない
    func test20_mustKeepSceneWinsOverDrops() throws {
        var item = track(0, 20, [(1, 4), (4.8, 6.0), (6.7, 10), (10.5, 13)], keeps: [(4.5, 6.2)])
        item.drops = [drop(4, 4.8, 6.0, 6.7)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 20))
        assertPieces(outcome.pieces[0], [(0, 20)])
    }

    /// 言いよどみにはさまれた短い言葉は、1 秒より短くても残す(続いている話の一部)
    func test21_shortWordBesideDropsStays() throws {
        var item = track(0, 20, [(1, 1.5), (2.0, 2.3), (2.6, 3.0), (3.4, 8.0), (14, 18)])
        item.drops = [drop(0, 1, 1.5, 2.0), drop(2.3, 2.6, 3.0, 3.4)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 14))
        assertClean(outcome, [item])
        assertPieces(outcome.pieces[0], [(1.65, 2.45), (3.25, 9.225), (12.775, 20)])
    }

    /// 前の回を外した分だけ、ほかの話が入る
    func test22_droppedSoundLeavesRoomForTalk() throws {
        var item = track(0, 30, [(1, 6), (6.8, 11), (11.8, 17), (19, 25)])
        let without = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 19))
        XCTAssertEqual(without.droppedBlocks, 1)
        item.drops = [drop(6, 6.8, 11, 11.8)]
        let outcome = try XCTUnwrap(TalkPlanner.plan(tracks: [item], budget: 19))
        assertClean(outcome, [item])
        assertPieces(outcome.pieces[0], [(0, 6.412), (11.65, 17.412), (18.588, 25.412)])
        XCTAssertEqual(outcome.droppedBlocks, 0)
    }

    /// いろいろな並びで 1,500 通り作っても、使わない音は入らず、音の途中でも切らない
    func test23_manyPatternsNeverUseDroppedSounds() {
        var seed: UInt64 = 777
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % 10000) / 10000
        }
        for trial in 0..<300 {
            var tracks: [TalkPlanner.Track] = []
            let trackCount = 1 + Int(next() * 3)
            for _ in 0..<trackCount {
                let lower = next() * 20
                var t = lower + next() * 3
                var runs: [(Double, Double)] = []
                let runCount = 2 + Int(next() * 30)
                for _ in 0..<runCount {
                    let length = 0.2 + next() * next() * 10
                    runs.append((t, t + length))
                    t += length + 0.1 + next() * next() * 4
                }
                let upper = t + next() * 3
                var item = trial % 2 == 0 ? track(lower, upper, runs) : withScenes(lower, upper, runs)
                let tidy = TalkPlanner.normalized(item.runs, lower: lower, upper: upper)
                for i in tidy.indices where next() < 0.25 {
                    item.drops.append(drop(i > 0 ? tidy[i - 1].upperBound : lower, tidy[i].lowerBound, tidy[i].upperBound,
                                           i + 1 < tidy.count ? tidy[i + 1].lowerBound : upper))
                }
                tracks.append(item)
            }
            let footage = tracks.reduce(0.0) { $0 + ($1.upper - $1.lower) }
            for ratio in [0.05, 0.3, 0.6, 0.95, 1.2] {
                var options = TalkPlanner.Options()
                options.maxBlock = min(20, max(8, footage * ratio / 4))
                options.edgeRoom = trial % 2 == 1 ? 0.4 : 0
                options.roomMinimum = [0.2, 0.3, 0.45][trial % 3]
                // 全部が使わない音なら nil
                guard let outcome = TalkPlanner.plan(tracks: tracks, budget: footage * ratio, options: options) else { continue }
                let note = "trial \(trial) ratio \(ratio)"
                assertClean(outcome, tracks, note)
                for (k, rows) in outcome.pieces.enumerated() {
                    for row in rows {
                        for item in tracks[k].drops {
                            XCTAssertLessThanOrEqual(min(row.upperBound, item.end) - max(row.lowerBound, item.start), 0.011,
                                                     "使わない音が入った: \(row) \(note)")
                        }
                    }
                }
            }
        }
    }
}
