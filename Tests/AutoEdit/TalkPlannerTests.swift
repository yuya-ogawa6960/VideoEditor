import XCTest
@testable import VideoEditor

// =====================================================================
// 話のクリップの切り方(TalkPlanner)の検査(1.12.138)。
// 「声かもしれない音の途中では切らない。切るのは音のない間だけ」を、数字だけで確かめる。動画は使わない。
// 期待の数字は、同じ計算を別に書いたもので出して、本物の動画の音の測定でも確かめてある。
// =====================================================================

final class TalkPlannerTests: XCTestCase {

    private func track(_ lower: Double, _ upper: Double, _ runs: [(Double, Double)],
                       keeps: [(Double, Double)] = []) -> TalkPlanner.Track {
        var track = TalkPlanner.Track(lower: lower, upper: upper, runs: runs.map { $0.0...$0.1 })
        track.keeps = keeps.map { $0.0...$0.1 }
        return track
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
                tracks.append(track(lower, upper, runs, keeps: keeps))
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
}
