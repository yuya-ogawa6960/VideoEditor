import XCTest
@testable import VideoEditor

// =====================================================================
// AI カット(AICutEditor。GPT-6.3 Astra が選んだ「残す所」で組み立てる)の検査。
// サーバーには送らない: AI の答えの形(AICutPlan)を手で作り、planHints(shots + exclusiveShots)にして
// AutoEditor.build が「選んだ所だけ・その順で」組み立てるかを確かめる。静止画を集める所(collect)も合成の素材で試す。
// =====================================================================

final class AICutTests: XCTestCase {

    /// 残した見どころ(前の版のサーバーの答えには無い)
    func testMomentsInTheAnswerAreOptional() throws {
        XCTAssertNil(try JSONDecoder().decode(AICutPlan.self, from: Data(#"{"keep":[]}"#.utf8)).moments)
        let json = #"{"keep":[],"moments":[{"clip":0,"start":1.5,"end":4,"words":"箱を開けた所を残しました"}]}"#
        let plan = try JSONDecoder().decode(AICutPlan.self, from: Data(json.utf8))
        XCTAssertEqual(plan.moments, [.init(clip: 0, start: 1.5, end: 4, words: "箱を開けた所を残しました")])
    }

    func testAnswerDecodesAndBecomesExclusiveHints() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        let clips = input.snapshot.clips
        XCTAssertGreaterThanOrEqual(clips.count, 3)

        let json = """
        {"keep":[{"clip":0,"start":1.0,"end":5.0,"part":"intro","reason":"a"},
                 {"clip":2,"start":2.0,"end":6.5,"part":"climax","reason":"b"},
                 {"clip":1,"start":0.5,"end":3.5,"part":"ending","reason":"c"},
                 {"clip":99,"start":0,"end":3,"part":"ending","reason":"bad"}],
         "parts":[{"part":"intro","title":"はじまり"},{"part":"ending","title":"おわり"}],
         "notes":"テスト","points":500,"spent":120}
        """
        let plan = try JSONDecoder().decode(AICutPlan.self, from: Data(json.utf8))
        XCTAssertEqual(plan.keep.count, 4)
        let applied = try XCTUnwrap(AICutEditor.hints(from: plan, clips: clips, base: nil))
        XCTAssertEqual(applied.hints.shots.count, 3, "番号の無いクリップは捨てる")
        XCTAssertTrue(applied.hints.exclusiveShots)
        XCTAssertEqual(applied.seconds, 11.5, accuracy: 0.6)
        // 「起」は、英語などでは訳した名前で出る
        XCTAssertTrue(AICutEditor.summary(plan).contains("\(AICutEditor.partName("intro")): はじまり"))
        XCTAssertTrue(AICutEditor.summary(plan).contains("120"), "使ったポイント数が出る")

        // 組み立て: 選んだ 3 つだけを、その順(clip 0 → 2 → 1)で使う。ほかの見どころで埋めない
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.addTitleCard = false
        settings.useBGMBeats = false
        settings.targetDuration = applied.seconds
        settings.planHints = applied.hints
        let built = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: [], progress: nil)
        let order = built.clips.map { clip in clips.firstIndex(where: { $0.url == clip.url }) ?? -1 }
        XCTAssertEqual(order, [0, 2, 1], "AI の順のまま、選んだ所だけ")
        for (clip, keep) in zip(built.clips, [(1.0, 5.0), (2.0, 6.5), (0.5, 3.5)]) {
            // 話の途中で切らないように文の始まり・終わりまで広げることはあるが、選んだ所は必ず含み、大きくは動かない
            XCTAssertLessThanOrEqual(clip.startTime, keep.0 + 0.6)
            XCTAssertGreaterThanOrEqual(clip.startTime, keep.0 - 8)
            XCTAssertGreaterThanOrEqual(clip.endTime, keep.1 - 0.6)
            XCTAssertLessThanOrEqual(clip.endTime, keep.1 + 8)
        }
        let total = CompositionBuilder.totalDuration(for: built)
        XCTAssertLessThan(total, applied.seconds + 30, "長さに合わせて延ばさない")
    }

    func testCollectMakesSmallFramesAndClipRanges() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: nil)
        let collected = try await AICutEditor.collect(snapshot: input.snapshot)
        XCTAssertEqual(collected.clips.count, input.snapshot.clips.count)
        XCTAssertGreaterThan(collected.frames.count, input.snapshot.clips.count)
        XCTAssertLessThanOrEqual(collected.frames.count, AICutEditor.maxFrames)
        for frame in collected.frames {
            let image = try XCTUnwrap(frame["image"] as? String)
            XCTAssertLessThanOrEqual(image.count, 58_000)
            XCTAssertNotNil(Data(base64Encoded: image))
        }
        // 写真と言葉で見せるときは、ボタンに出した数のまま(目安と上限が同じ)
        let fixed = AICutEditor.estimate(snapshot: input.snapshot)
        XCTAssertEqual(fixed.maximum, fixed.typical)
        XCTAssertEqual(fixed.maximum, AICutEditor.price(input.snapshot))
        // 動画で見せるほうが高い(3 分の素材は 12 分以内なので動画で見せられる)
        XCTAssertTrue(AICutEditor.canUseVideo(input.snapshot))
        let video = AICutEditor.estimate(snapshot: input.snapshot, source: .video)
        XCTAssertGreaterThan(video.typical, fixed.typical)
        XCTAssertGreaterThan(video.maximum, video.typical)
    }
}
