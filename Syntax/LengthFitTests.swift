import XCTest
@testable import VideoEditor

/// 「5分に収める」: 静かな所だけを詰めて、ちょうどの長さにする(LengthFit)
final class LengthFitTests: XCTestCase {
    private typealias Place = LengthFit.Place
    private typealias Guarded = LengthFit.Guarded

    private func edge(_ clip: Int, _ start: Double, _ end: Double, atEnd: Bool = false) -> Place {
        Place(kind: .edge, clip: clip, start: start, end: end, atEnd: atEnd, gentle: end - start - 0.25, tight: end - start - 0.16)
    }

    private func pause(_ clip: Int, _ start: Double, _ end: Double) -> Place {
        let quiet = end - start
        return Place(kind: .inside, clip: clip, start: start, end: end, gentle: quiet >= 1.15 ? quiet - 0.5 : 0, tight: quiet - 0.32)
    }

    private func length(_ cuts: [LengthFit.Range]) -> Double { cuts.reduce(0) { $0 + $1.end - $1.start } }

    // MARK: どこから詰めるか

    /// 絵が切り替わる所の静かな端から先に。話の途中の間は、それで足りないときだけ
    func testQuietEdgesComeBeforePausesInsideAShot() {
        let places = [pause(0, 10, 14), edge(1, 20, 21), edge(2, 40, 40.9, atEnd: true)]
        let chosen = LengthFit.choose(places, guards: [], room: [10, 10, 10], need: 1.2)
        XCTAssertEqual(chosen.missing, 0, accuracy: 0.0001)
        XCTAssertEqual(length(chosen.cuts), 1.2, accuracy: 0.0001)
        XCTAssertEqual(chosen.cuts.count, 2)
        // 頭の静かな所は頭から、終わりの静かな所は終わりから
        XCTAssertEqual(chosen.cuts[0].start, 20, accuracy: 0.0001)
        XCTAssertEqual(chosen.cuts[0].end, 20.75, accuracy: 0.0001)
        XCTAssertEqual(chosen.cuts[1].end, 40.9, accuracy: 0.0001)

        let more = LengthFit.choose(places, guards: [], room: [10, 10, 10], need: 3)
        XCTAssertEqual(more.missing, 0, accuracy: 0.0001)
        XCTAssertEqual(more.cuts.count, 3)
        // 途中の間は真ん中を抜いて、前後の話のそばにゆとりを残す
        XCTAssertEqual((more.cuts[0].start + more.cuts[0].end) / 2, 12, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(more.cuts[0].start, 10.25)
    }

    /// 途中を 0.1 秒だけ抜くと、絵が一瞬とんだように見える
    func testAPauseIsNeverCutByOnlyAFewFrames() {
        let chosen = LengthFit.choose([pause(0, 10, 12)], guards: [], room: [10], need: 0.05)
        XCTAssertEqual(length(chosen.cuts), 0.3, accuracy: 0.0001)
        XCTAssertEqual(chosen.missing, 0)
    }

    func testTellsHowMuchIsLeftWhenThereIsNotEnoughQuiet() {
        let chosen = LengthFit.choose([edge(0, 0, 1)], guards: [], room: [10], need: 5)
        XCTAssertEqual(chosen.missing, 5 - 0.84, accuracy: 0.0001)
        // 1 つのクリップを短くしすぎない
        XCTAssertEqual(LengthFit.choose([edge(0, 0, 4)], guards: [], room: [1.5], need: 3).missing, 1.5, accuracy: 0.0001)
    }

    /// 曲の拍に合わせた動画は、詰めた所より後ろが拍からずれるので、後ろから詰める
    func testAMovieCutToTheBeatIsTrimmedFromTheEnd() {
        let places = [edge(0, 0, 2), edge(1, 20, 21), edge(2, 40, 41)]
        XCTAssertEqual(LengthFit.choose(places, guards: [], room: [9, 9, 9], need: 0.5).cuts.map { $0.start }, [0])
        XCTAssertEqual(LengthFit.choose(places, guards: [], room: [9, 9, 9], need: 0.5, onBeat: true).cuts.map { $0.start }, [40])
    }

    /// 間の途中に小さな音があっても、その前と後ろは使える
    func testAPauseIsUsedOnBothSidesOfASmallSound() {
        let click = Guarded(start: 14, end: 14.3, canLose: 0), caption = Guarded(start: 9, end: 30, canLose: 3)
        let parts = LengthFit.split([pause(0, 10, 20), edge(1, 30, 33)], around: [click, caption])
        XCTAssertEqual(parts.map(\.kind), [.inside, .inside, .edge])
        XCTAssertEqual(parts.map(\.start), [10, 14.3, 30])
        XCTAssertEqual(parts.map(\.end), [14, 20, 33])
        // 短すぎる切れ端は使わない
        XCTAssertTrue(LengthFit.split([pause(0, 10, 12)], around: [Guarded(start: 10.4, end: 11.6, canLose: 0)]).isEmpty)
    }

    /// 作ったものは目ざした長さより少し長くなることがあるので、上限の手前を目ざす
    func testTheAimStaysBelowTheCeiling() {
        for ceiling in [15.0, 30, 60, 300, 600] {
            let aim = LengthFit.aim(under: ceiling)
            XCTAssertLessThan(aim * 1.03, ceiling)
            XCTAssertGreaterThan(aim, ceiling * 0.94)
        }
    }

    /// 「20秒で」はちょうど。「30秒以内で」だけなら、短めでもよい(埋めるために、見どころの無い場面を足さない)
    func testALimitAloneIsNotAnExactLength() {
        var settings = AutoEditSettings()
        settings.automaticLength = false
        settings.targetDuration = 20
        XCTAssertTrue(settings.asksExactLength)
        // 20 秒の動画に、あとから「30秒以内で」
        settings.limit(to: 30)
        XCTAssertTrue(settings.asksExactLength)
        for limit in [15.0, 30, 60, 300] {
            var most = AutoEditSettings()
            most.automaticLength = false
            most.targetDuration = limit
            most.limit(to: limit)
            XCTAssertFalse(most.asksExactLength)
            // 作るときは、上限の少し手前を目ざす
            most.targetDuration = min(most.targetDuration, LengthFit.aim(under: limit))
            XCTAssertEqual(most.most, limit)
            XCTAssertFalse(most.asksExactLength)
        }
        settings.targetDuration = 0
        XCTAssertFalse(settings.asksExactLength)
        settings.targetDuration = 20
        settings.automaticLength = true
        XCTAssertFalse(settings.asksExactLength)
    }

    func testVoicesKeptScenesAndCaptionsAreGuarded() {
        let place = edge(0, 10, 13)
        // 触れてはいけない所
        XCTAssertTrue(LengthFit.choose([place], guards: [Guarded(start: 9, end: 20, canLose: 0)], room: [9], need: 1).cuts.isEmpty)
        // 字幕は少しなら短くなってよい(4 秒の字幕なら 1 秒まで)
        let caption = Guarded(start: 9, end: 13, canLose: 1)
        XCTAssertEqual(LengthFit.choose([place], guards: [caption], room: [9], need: 0.9).missing, 0, accuracy: 0.0001)
        let much = LengthFit.choose([place], guards: [caption], room: [9], need: 2.4)
        XCTAssertGreaterThan(length(much.cuts), 0.3)
        XCTAssertLessThanOrEqual(length(much.cuts), 1.0005)
        XCTAssertGreaterThan(much.missing, 1)

        var snapshot = EditorProject().snapshot()
        snapshot.subtitles = [SubtitleCue(start: 1, end: 5, text: "長い字幕"), SubtitleCue(start: 6, end: 6.7, text: "短い")]
        snapshot.textClips = [TextClip(text: "題名", start: 0, duration: 3), TextClip(text: "@name", start: 0, duration: 100)]
        snapshot.narration = [NarrationClip(url: URL(fileURLWithPath: "/tmp/voice.m4a"), name: "声", start: 20, duration: 5),
                              NarrationClip(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "曲", start: 200, duration: 90, isMusic: true),
                              NarrationClip(url: URL(fileURLWithPath: "/tmp/jingle.m4a"), name: "短い曲", start: 300, duration: 3, isMusic: true)]
        let items = LengthFit.guards(in: snapshot, keeps: [(start: 50, end: 60)])
        func canLose(_ start: Double, _ end: Double) -> Double? { items.first { abs($0.start - start) < 0.001 && abs($0.end - end) < 0.001 }?.canLose }
        XCTAssertEqual(try XCTUnwrap(canLose(1, 5)), 1, accuracy: 0.0001)
        XCTAssertEqual(canLose(6, 6.7), 0)
        XCTAssertEqual(canLose(0, 3), 0)
        XCTAssertEqual(canLose(0, 100), 25)
        XCTAssertEqual(canLose(19.88, 25.12), 0)
        XCTAssertEqual(canLose(50, 60), 0)
        // 追加した曲は、短くなってもよいが、消えはしない
        XCTAssertEqual(canLose(200, 290), 89)
        XCTAssertEqual(canLose(300, 303), 0)
        XCTAssertEqual(items.count, 8)
    }

    /// 詰めた所と所の間に、一瞬だけ映る切れ端を残さない(間の途中の物音や、短いひとことの前と後ろ)
    func testNoFlashIsLeftBetweenTwoCuts() {
        let click = Guarded(start: 12, end: 12.3, canLose: 0)
        let aroundAClick = LengthFit.split([pause(0, 10, 14.3)], around: [click])
        XCTAssertEqual(aroundAClick.count, 2)
        // 頭の静かな所と、ひとこと「あ」のあとの間
        let aroundAWord = [edge(0, 0, 1.5), pause(0, 1.6, 5)]
        for places in [aroundAClick, aroundAWord] {
            for need in stride(from: 0.2, through: 4, by: 0.2) {
                let cuts = LengthFit.choose(places, guards: [click], room: [20], need: need).cuts
                XCTAssertFalse(cuts.isEmpty, "\(need)")
                for (cut, next) in zip(cuts, cuts.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(next.start - cut.end, 0.699, "\(need) 秒: \(cuts)")
                }
            }
        }
        // 絵が切り替わる所の両側は、くっつくのでよい
        let seam = LengthFit.choose([edge(0, 9, 10, atEnd: true), edge(1, 10, 11)], guards: [], room: [9, 9], need: 1.4)
        XCTAssertEqual(seam.missing, 0, accuracy: 0.0001)
        XCTAssertEqual(seam.cuts.count, 2)
    }

    /// 0.1 秒ごとに大きくなったり小さくなったりする、話し声のような並び
    private func talk(_ loud: Float, _ low: Float, count: Int) -> [Float] { (0..<count).map { $0 / 5 % 2 == 0 ? loud : low } }

    /// 静かかどうかは、話している所と比べて決める。小さな声を、間と取り違えない
    func testQuietIsJudgedAgainstTheTalkAroundIt() throws {
        func quiet(_ level: Float) -> [Float] { [Float](repeating: level, count: 40) }
        let voice = talk(-16, -28, count: 300)
        // 静かな部屋・少しうるさい店・遠くから撮った小さな声
        XCTAssertEqual(try XCTUnwrap(LengthFit.quietLimit(voice + quiet(-62))), -43, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(LengthFit.quietLimit(voice + quiet(-38))), -32, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(LengthFit.quietLimit(talk(-38, -50, count: 300) + quiet(-62))), -50, accuracy: 0.01)
        // 間の無い話・うるさい所での話・ずっと同じ音
        for levels in [voice, voice + quiet(-26), quiet(-20), []] { XCTAssertNil(LengthFit.quietLimit(levels)) }
        XCTAssertTrue(LengthFit.isSilent(quiet(-60)))
        XCTAssertFalse(LengthFit.isSilent(voice))

        // うるさい所で話が終わったあとの、波や街の音だけの所
        XCTAssertEqual(LengthFit.calmTail(voice), 0)
        XCTAssertEqual(LengthFit.calmTail(voice + [Float](repeating: -26, count: 150)), 3, accuracy: 0.35)
        XCTAssertEqual(LengthFit.calmTail([Float](repeating: -26, count: 500)), 10, accuracy: 0.01)
        // 大きさがゆっくり変わる波の音。話し声が終わりにあれば、そこは 0 秒
        let waves = (0..<500).map { Float(-26 + 6 * sin(Double($0) / 80)) }
        XCTAssertEqual(LengthFit.calmTail(waves), 10, accuracy: 0.01)
        XCTAssertEqual(LengthFit.calmTail(waves + voice), 0)
        XCTAssertEqual(LengthFit.calmTail([-20, -20]), 0)
    }

    // MARK: 1 つのクリップの中

    private func clip(_ name: String, _ start: Double, _ end: Double) -> Clip {
        var clip = Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: 100, naturalSize: CGSize(width: 90, height: 160),
                        preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: name)
        clip.startTime = start
        clip.endTime = end
        return clip
    }

    /// 話し声のような音の、20 ms ごとの大きさ。quiet: 静かな区間(クリップの頭からの秒)
    private func sound(_ seconds: Double, quiet: [(Double, Double)]) -> LengthFit.Sound {
        .levels(talk(-16, -28, count: Int((seconds / 0.02).rounded())).enumerated().map { index, level in
            let t = (Double(index) + 0.5) * 0.02
            return quiet.contains { t > $0.0 && t < $0.1 } ? -60 : level
        })
    }

    private func places(_ clips: [Clip], _ index: Int, _ sound: LengthFit.Sound) -> [Place] {
        var snapshot = EditorProject().snapshot()
        snapshot.clips = clips
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        return LengthFit.places(at: index, in: snapshot, from: layout[index].start, to: layout[index].end, sound: sound)
    }

    func testFindsEdgesAndPauses() throws {
        let clips = [clip("a", 0, 10), clip("b", 0, 10), clip("c", 0, 10)]
        let found = places(clips, 1, sound(10, quiet: [(0, 1), (4, 6), (7, 7.3), (9.2, 10)]))
        XCTAssertEqual(found.map(\.kind), [.edge, .inside, .edge])
        XCTAssertEqual(found.map(\.atEnd), [false, false, true])
        XCTAssertEqual(found[0].start, 10, accuracy: 0.03)
        XCTAssertEqual(found[0].gentle, 0.75, accuracy: 0.03)
        XCTAssertEqual(found[1].start, 14, accuracy: 0.03)
        XCTAssertEqual(found[1].gentle, 1.5, accuracy: 0.05)
        XCTAssertEqual(found[2].end, 20, accuracy: 0.03)
        // 間の無い話には、触れる所が無い
        XCTAssertTrue(places(clips, 1, sound(10, quiet: [])).isEmpty)
        // 動画のいちばん終わりは、余韻を残す
        let last = try XCTUnwrap(places(clips, 2, sound(10, quiet: [(8, 10)])).first)
        XCTAssertEqual(last.gentle, 1, accuracy: 0.05)
    }

    /// 分けただけでつながっている所(色を変えるために分けたなど)は、切り替わりではないので、端として詰めない
    func testAPlainSplitIsNotAnEdge() {
        let clips = [clip("a", 0, 10), clip("a", 10, 20), clip("b", 0, 10)]
        XCTAssertTrue(places(clips, 0, sound(10, quiet: [(9.6, 10)])).isEmpty)
        XCTAssertEqual(places(clips, 0, sound(10, quiet: [(9, 10)])).map(\.kind), [.inside])
        XCTAssertEqual(places(clips, 1, sound(10, quiet: [(9.6, 10)])).map(\.kind), [.edge])
    }

    /// 音の無い場面・波の音だけの場面は、終わりを少しだけ。逆再生・速さが変わる所・切り替えの重なりには触れない
    func testShotsWithoutTalkLoseOnlyALittle() throws {
        var clips = [clip("a", 0, 10), clip("b", 0, 10)]
        for item in [LengthFit.Sound.none, .levels([Float](repeating: -30, count: 500)), .levels([Float](repeating: -70, count: 500))] {
            let found = places(clips, 0, item)
            XCTAssertEqual(found.map(\.kind), [.shot])
            XCTAssertEqual(try XCTUnwrap(found.first).gentle, 0.5, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(found.first).tight, 2, accuracy: 0.001)
        }
        // うるさい所で話したあと: 話が終わってから 3 秒のうち、終わりだけ
        let noisy = places(clips, 0, .levels(talk(-14, -26, count: 350) + [Float](repeating: -26, count: 150)))
        XCTAssertEqual(noisy.map(\.kind), [.shot])
        XCTAssertEqual(try XCTUnwrap(noisy.first).tight, 2, accuracy: 0.001)
        // ほとんど音のしない場面で、ときどき物音がするだけ
        let clicks = (0..<500).map { index -> Float in index % 100 < 6 ? -20 : -60 }
        XCTAssertFalse(places(clips, 0, .levels(clicks)).contains { $0.gentle > 2 })
        clips[0].isReversed = true
        XCTAssertTrue(places(clips, 0, .none).isEmpty)
        clips[0].isReversed = false
        clips[0].speedCurve.enabled = true
        XCTAssertTrue(places(clips, 0, .none).isEmpty)
        clips[0].speedCurve.enabled = false
        clips[0].transition = ClipTransition(type: .dissolve, duration: 1)
        XCTAssertTrue(places(clips, 0, .none).isEmpty)
        XCTAssertTrue(places(clips, 0, sound(10, quiet: [(9, 10)])).isEmpty)
        XCTAssertEqual(places(clips, 0, sound(10, quiet: [(4, 6)])).count, 1)
    }

    /// ほとんど何も聞こえない場面の終わりに、ひとことだけ話している: その言葉は切らない
    func testOneLineAtTheEndOfAQuietShotIsKept() throws {
        let clips = [clip("a", 0, 20), clip("b", 0, 10)]
        func quiet(_ line: Range<Int>) -> LengthFit.Sound { .levels((0..<1000).map { index -> Float in line.contains(index) ? -20 : -60 }) }
        // 18〜18.8 秒に話している: 詰めるのは、そのあとだけ
        let found = places(clips, 0, quiet(900..<940))
        XCTAssertEqual(found.map(\.kind), [.shot])
        let place = try XCTUnwrap(found.first)
        XCTAssertGreaterThanOrEqual(place.end - max(place.gentle, place.tight), 19)
        // 終わりぎりぎりまで話している
        XCTAssertTrue(places(clips, 0, quiet(955..<995)).isEmpty)
        // 小さな物音だけ
        XCTAssertEqual(try XCTUnwrap(places(clips, 0, quiet(990..<992)).first).tight, 2, accuracy: 0.001)
    }

    /// 切り替わりのすぐそばの間は、切れ端が一瞬だけ映らないように切る。長い間は、足りないときには 6 割まで詰める
    func testPausesLeaveNoFlashesAndLongOnesGiveMore() throws {
        let clips = [clip("a", 0, 10), clip("b", 0, 20), clip("c", 0, 10)]
        let head = try XCTUnwrap(places(clips, 1, sound(20, quiet: [(0.3, 2.3)])).first)
        XCTAssertEqual(head.kind, .inside)
        XCTAssertEqual(head.start, 10.7, accuracy: 0.001)
        XCTAssertEqual(head.end, 12.3, accuracy: 0.03)
        let end = try XCTUnwrap(places(clips, 1, sound(20, quiet: [(17.5, 19.6)])).first)
        XCTAssertEqual(end.kind, .inside)
        XCTAssertEqual(end.end, 29.3, accuracy: 0.001)
        let long = try XCTUnwrap(places(clips, 1, sound(20, quiet: [(4, 14)])).first)
        XCTAssertEqual(long.gentle, 4, accuracy: 0.001)
        XCTAssertEqual(long.tight, 6, accuracy: 0.03)
        // 前の場面の音が残る切り替わりでも、絵は切り替わるので同じ
        var overlapping = clips
        overlapping[0].audio.audioTailOut = 0.4
        let later = try XCTUnwrap(places(overlapping, 1, sound(20, quiet: [(0.3, 2.3)])).first)
        XCTAssertEqual(later.kind, .inside)
        XCTAssertGreaterThanOrEqual(later.start, 10.699)
    }

    // MARK: 動画で

    private final class Shown {
        var items: [AudioToolProgress] = []
    }

    /// 3 秒話して 2 秒黙るのをくり返す 40 秒の動画から、切り替わりのある 4 つ(38 秒)
    private static var footage: URL?

    private func talkingMovie() async throws -> ProjectSnapshot {
        let url: URL
        if let made = Self.footage {
            url = made
        } else {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("length-fit.mov")
            try await SyntheticFootage.writeClip(
                SyntheticClipSpec(name: "fit", width: 180, height: 320, duration: 40, visuals: [(.moving, 40)],
                                  sounds: [(.speechLike, 3), (.silence, 2)], seed: 71), to: url)
            Self.footage = url
        }
        let whole = try await MediaStore.makeClip(from: url)
        let project = EditorProject()
        project.clips = [0.0, 10, 20, 30].map { start in
            var piece = whole.duplicated()
            piece.startTime = start
            piece.endTime = start + 9.5
            return piece
        }
        return project.snapshot()
    }

    /// 詰めた所が、話している所(5 秒ごとの、はじめの 2.6 秒)にかかっていないか
    private func checkOnlySilenceIsGone(_ cuts: [LengthFit.Range], from snapshot: ProjectSnapshot, file: StaticString = #filePath, line: UInt = #line) {
        for item in LengthFit.reasons(for: cuts, in: snapshot, originals: snapshot.clips) {
            let from = item.start.truncatingRemainder(dividingBy: 5)
            XCTAssertGreaterThan(from, 2.65, "\(item.start)–\(item.end)", file: file, line: line)
            XCTAssertLessThan(from + item.end - item.start, 5.001, "\(item.start)–\(item.end)", file: file, line: line)
        }
    }

    @MainActor
    func testFitsExactlyWithoutTouchingSpeech() async throws {
        var snapshot = try await talkingMovie()
        XCTAssertEqual(CompositionBuilder.playbackDuration(for: snapshot), 38, accuracy: 0.01)
        snapshot.subtitles = (0..<4).map { index in
            SubtitleCue(start: Double(index) * 9.5 + 0.1, end: Double(index) * 9.5 + 3.2, text: "話\(index)")
        }
        // 2 つ目の場面をずっと隠すモザイク
        snapshot.textClips = [TextClip(text: "", start: 9.5, duration: 9.5, mosaic: MosaicStyle())]

        for (over, most) in [(0.02, 1), (1.23, 1), (4, 4), (8, 12)] {
            guard case .done(let made) = try await LengthFit.fit(snapshot, to: 38 - over, keeps: []) else {
                XCTFail("\(over) 秒を詰められない")
                continue
            }
            let length = CompositionBuilder.playbackDuration(for: made.snapshot)
            XCTAssertLessThanOrEqual(length, 38 - over + 0.0051)
            XCTAssertGreaterThan(length, 38 - over - 0.31)
            XCTAssertEqual(made.removed, 38 - length, accuracy: 0.001)
            XCTAssertLessThanOrEqual(made.cuts.count, most, "\(over) 秒")
            checkOnlySilenceIsGone(made.cuts, from: snapshot)
            XCTAssertEqual(made.snapshot.subtitles.map(\.text), ["話0", "話1", "話2", "話3"])
            XCTAssertFalse(made.snapshot.subtitles.contains { $0.cutReview })
            // 字幕は、話している場面と一緒に動く
            let layout = CompositionBuilder.timelineLayout(for: made.snapshot)
            let firsts = snapshot.clips.compactMap { clip in made.snapshot.clips.firstIndex { $0.id == clip.id } }
            XCTAssertEqual(firsts.count, 4)
            for (cue, index) in zip(made.snapshot.subtitles, firsts) { XCTAssertEqual(cue.start, layout[index].start + 0.1, accuracy: 0.02) }
            // モザイクは、2 つ目の場面を最初から最後まで隠したまま
            let hidden = try XCTUnwrap(made.snapshot.textClips.first)
            XCTAssertEqual(hidden.start, layout[firsts[1]].start, accuracy: 0.02)
            XCTAssertEqual(hidden.end, layout[firsts[2]].start, accuracy: 0.02)
        }
    }

    @MainActor
    func testLeavesTheMovieAloneWhenQuietIsNotEnough() async throws {
        var snapshot = try await talkingMovie()
        // 静かな所を全部詰めても足りない(前の半分は、必ず残す場面)
        guard case .short(let left, true) = try await LengthFit.fit(snapshot, to: 28, keeps: [(start: 0, end: 19)]) else { return XCTFail("詰められるはずがない") }
        XCTAssertEqual(left, 2.7, accuracy: 0.5)
        // 半分も減らすのは、調べるまでもない
        guard case .short(let half, false) = try await LengthFit.fit(snapshot, to: 19, keeps: []) else { return XCTFail("詰められるはずがない") }
        XCTAssertEqual(half, 19, accuracy: 0.01)
        // 必ず残す場面・声がかかっている所
        guard case .short(let kept, true) = try await LengthFit.fit(snapshot, to: 37, keeps: [(start: 0, end: 38)]) else { return XCTFail("残す場面を切った") }
        XCTAssertEqual(kept, 1, accuracy: 0.01)
        snapshot.narration = [NarrationClip(url: URL(fileURLWithPath: "/tmp/voice.m4a"), name: "声", start: 0, duration: 38)]
        guard case .short = try await LengthFit.fit(snapshot, to: 37, keeps: []) else { return XCTFail("声を切った") }
        // もう収まっている
        guard case .done(let same) = try await LengthFit.fit(snapshot, to: 38, keeps: []) else { return XCTFail("収まっている") }
        XCTAssertEqual(same.snapshot, snapshot)
        XCTAssertTrue(same.cuts.isEmpty)
    }

    /// 編集画面・書き出しの画面の「N分に収める」: 一度で「元に戻す」に入る。おまかせ編集の記録には、自分で切った所と区別して残す
    @MainActor
    func testTheButtonCanBeUndoneAndIsRecorded() async throws {
        var snapshot = try await talkingMovie()
        // 1 分に収める(2 つ並べて 76 秒なので、16 秒長い)
        let more = snapshot.clips.map { $0.duplicated() }
        snapshot.clips += more
        var report = AutoEditReport(original: snapshot, recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
        report.moments = [AutoEditReport.Moment(clip: 0, start: 3, end: 5, text: "だまって見つめる所")]
        snapshot.autoEditReport = report
        let project = EditorProject()
        project.restore(snapshot)
        HandEdits.remember(project)
        let before = project.snapshot()
        let history = EditorHistory()

        let shown = Shown()
        let outcome = await PlanLengthFit.run(project, history: history, minutes: 1) { shown.items.append($0) }
        guard case .done = outcome else { return XCTFail("\(outcome)") }
        XCTAssertGreaterThan(shown.items.count, 8)
        XCTAssertEqual(CompositionBuilder.playbackDuration(for: project.snapshot()), 60, accuracy: 0.31)
        XCTAssertLessThanOrEqual(CompositionBuilder.playbackDuration(for: project.snapshot()), 60.0051)
        // 見どころの静かな間は、そのまま
        let first = try XCTUnwrap(project.clips.first)
        XCTAssertLessThanOrEqual(first.startTime, 3)
        XCTAssertGreaterThanOrEqual(first.endTime, 5)
        // 手で直したことにはしない
        XCTAssertFalse(HandEdits.exist(in: project.snapshot()))
        let made = try XCTUnwrap(project.autoEditReport)
        XCTAssertFalse(made.reasons.isEmpty)
        XCTAssertFalse(made.cutScenes(current: project.clips).contains { $0.isManual })
        XCTAssertTrue(history.canUndo)
        history.undo(project)
        XCTAssertEqual(project.snapshot().clips, before.clips)

        // 足りないときは、何も変えない
        let long = EditorProject()
        long.restore(snapshot)
        long.clips += snapshot.clips.map { $0.duplicated() }
        let same = long.snapshot()
        let other = EditorHistory()
        guard case .short(let shortage) = await PlanLengthFit.run(long, history: other, minutes: 1, progress: { _ in }) else { return XCTFail("足りるはずがない") }
        XCTAssertEqual(shortage.minutes, 1)
        XCTAssertGreaterThan(shortage.seconds, 30)
        XCTAssertEqual(long.snapshot(), same)
        XCTAssertFalse(other.canUndo)
    }

    /// 確認が閉じるのを待つ間にキャンセルしたら、何も変えない(前は、そのまま書き出しが始まった)
    @MainActor
    func testCancellingWhileItWaitsChangesNothing() async throws {
        let project = EditorProject()
        project.restore(try await talkingMovie())
        let before = project.snapshot()
        let history = EditorHistory()
        let task = Task { @MainActor in await PlanLengthFit.run(project, history: history, minutes: 1) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        guard case .cancelled = await task.value else { return XCTFail("キャンセルしたのに続いた") }
        XCTAssertEqual(project.snapshot(), before)
        XCTAssertFalse(history.canUndo)
    }

    // MARK: プランの上限

    /// 5 分を 1.23 秒だけ超えた動画(前は、ここで書き出せなくなっていた)
    @MainActor
    func testAMovieJustOverFiveMinutesCanBeExported() async throws {
        let plans = PlanStore.shared
        let limit = try XCTUnwrap(plans.exportLimit)
        var snapshot = try await talkingMovie()
        let piece = try XCTUnwrap(snapshot.clips.first)
        snapshot.clips = (0..<8).map { _ in
            var copy = piece.duplicated()
            copy.startTime = 0
            copy.endTime = (limit + 1.23) / 8
            return copy
        }
        let project = EditorProject()
        project.restore(snapshot)
        func blocked() -> Bool { plans.exportBlock(resolution: .hd720, duration: CompositionBuilder.playbackDuration(for: project.snapshot())) != nil }
        XCTAssertTrue(blocked())
        let started = Date()
        let outcome = await PlanLengthFit.run(project, history: nil, minutes: Int(limit / 60)) { _ in }
        print("LAB fit \(limit) s: \(Date().timeIntervalSince(started)) s")
        guard case .done = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(blocked())
        XCTAssertEqual(CompositionBuilder.playbackDuration(for: project.snapshot()), limit, accuracy: 0.31)
        // 切るのは 1 か所(クリップの中なら、そこで 2 つに分かれる)
        XCTAssertLessThanOrEqual(project.clips.count, 9)
    }

    /// 書き出しの確認は 0.5 秒までは見のがす。「収める」は、ちょうどの長さにするので、必ず通る
    @MainActor
    func testTheFreePlanAllowsFiveMinutes() throws {
        let plans = PlanStore.shared
        let limit = try XCTUnwrap(plans.exportLimit)
        XCTAssertEqual(limit, 300)
        for (seconds, passes) in [(299.9, true), (300.49, true), (300.5, true), (300.51, false), (301.23, false)] {
            XCTAssertEqual(plans.exportBlock(resolution: .hd720, duration: seconds) == nil, passes, "\(seconds) 秒")
        }
    }
}
