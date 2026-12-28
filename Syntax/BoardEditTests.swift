import AVFoundation
import CoreImage
import UIKit
import XCTest
@testable import VideoEditor

/// おまかせ編集の「スケボー」「スノボ」を、動画を入れてから書き出すまで、本物の画面で通して確かめる。
/// 動画は計算で描いたもの(BoardSample)。曲は通信しないように、作った音を自分の曲として入れておく。
/// 書き出した動画は AUTO_EDIT_OUTPUT_DIR/design/ に置く(人が見て確かめるため)
final class BoardEditTests: XCTestCase {
    private static var files: [String: URL] = [:]

    @MainActor
    private static func file(_ sample: BoardSample) async throws -> URL {
        if let url = files[sample.name] { return url }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BoardEdit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(sample.name).mov")
        try await SyntheticFootage.writeClip(sample.spec, to: url)
        files[sample.name] = url
        return url
    }

    @MainActor
    private func input(_ samples: [BoardSample], hasSong: Bool = true) throws -> ProjectSnapshot {
        try AutoEditChatFlowTests.waitFor {
            var urls: [URL] = []
            for sample in samples { urls.append(try await Self.file(sample)) }
            var song: URL?
            if hasSong { song = try await FootageLibrary.shared.musicFile() }
            return try await AutoEditHarness.loadInput(urls: urls, bgmURL: song).snapshot
        }
    }

    private static var output: URL? {
        guard let path = ProcessInfo.processInfo.environment["AUTO_EDIT_OUTPUT_DIR"], !path.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: path).appendingPathComponent("design", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: - できあがりを調べる

    /// できあがりの 1 場面
    private struct Scene {
        var sample: BoardSample
        /// 元の動画の秒
        var from: Double
        var to: Double
        /// できあがりの秒
        var start: Double
        var end: Double
        var speed: Double

        var isSlow: Bool { speed < 0.95 }

        /// 技が、弾く少し前から着地の少しあとまで入っているか
        func shows(_ run: BoardSample.Run) -> Bool { from <= run.pop - 0.1 && to >= run.landing + 0.2 }
        func touches(_ run: BoardSample.Run) -> Bool { from < run.landing && to > run.pop }

        /// 人が写っている時間の割合
        var share: Double {
            let times = stride(from: from + 0.05, to: to, by: 0.1).map { $0 }
            let seen = times.filter { time in sample.runs.contains { time > $0.start + 0.3 && time < $0.end - ($0.isMade ? 0.3 : 0) } }
            return Double(seen.count) / Double(max(1, times.count))
        }
    }

    private func scenes(_ made: ProjectSnapshot, _ samples: [BoardSample]) -> [Scene] {
        zip(made.clips, CompositionBuilder.timelineLayout(for: made)).compactMap { clip, place in
            samples.first { $0.name == clip.url.deletingPathExtension().lastPathComponent }.map {
                Scene(sample: $0, from: clip.startTime, to: clip.endTime, start: place.start, end: place.end, speed: clip.speed)
            }
        }
    }

    /// どの技も途中で切れていないことを確かめて、見せた技の数を返す
    @discardableResult
    private func check(_ made: ProjectSnapshot, _ samples: [BoardSample], _ label: String, file: StaticString = #filePath, line: UInt = #line) -> [Scene] {
        let all = scenes(made, samples)
        XCTAssertEqual(all.count, made.clips.count, "\(label): 知らない素材がある", file: file, line: line)
        var notes = ["\(label): \(String(format: "%.2f", CompositionBuilder.totalDuration(for: made))) 秒、\(all.count) 場面"]
        for scene in all {
            let tricks = scene.sample.runs.enumerated().filter { scene.touches($0.element) }.map { "\($0.offset + 1)\($0.element.isMade ? "" : "×")" }
            notes.append(String(format: "  %5.2f-%5.2f ", scene.start, scene.end) + scene.sample.name
                + String(format: " %5.2f-%5.2f x%.2f 人 %.0f%% ", scene.from, scene.to, scene.speed, scene.share * 100) + "技 " + tricks.joined(separator: ","))
        }
        for effect in made.videoEffects {
            notes.append(String(format: "  %5.2f-%5.2f ", effect.start, effect.start + effect.duration) + effect.type.rawValue + String(format: " %.2f", effect.intensity))
        }
        for sample in samples {
            for (number, run) in sample.runs.enumerated() {
                for scene in all where scene.sample.name == sample.name && scene.touches(run) {
                    XCTAssertTrue(scene.shows(run), "\(label): \(sample.name) の技 \(number + 1) が途中で切れている (\(scene.from)-\(scene.to))", file: file, line: line)
                }
            }
        }
        print(notes.map { "BOARD " + $0 }.joined(separator: "\n"))
        if let output = Self.output {
            try? (notes.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("board-\(label).txt"), atomically: true, encoding: .utf8)
        }
        return all
    }

    private func shown(_ all: [Scene], _ samples: [BoardSample]) -> Int {
        samples.reduce(0) { count, sample in
            count + sample.runs.filter { run in all.contains { $0.sample.name == sample.name && $0.shows(run) } }.count
        }
    }

    /// 人が写っている時間の割合(全体)
    private func share(_ all: [Scene]) -> Double {
        let total = all.reduce(0) { $0 + $1.end - $1.start }
        return all.reduce(0) { $0 + $1.share * ($1.end - $1.start) } / max(0.1, total)
    }

    /// 書き出して、映像と音の両方が、できあがりと同じ長さで入っているかを確かめる
    @MainActor
    private func export(_ made: ProjectSnapshot, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let folder = Self.output ?? FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("board-\(name).mp4")
        let total = CompositionBuilder.totalDuration(for: made)
        let found = try AutoEditChatFlowTests.waitFor { () -> (error: String?, video: Double, audio: Double, peak: Float, loud: Double) in
            if let error = try await AutoEditHarness.export(made, to: url, frameRate: 30, bitrate: 4_000_000) { return (error, 0, 0, 0, 0) }
            let asset = AVURLAsset(url: url)
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let shown = try await XCTUnwrap(video.first).load(.timeRange).duration.seconds
            let heard = try await XCTUnwrap(audio.first).load(.timeRange).duration.seconds
            let meter = Meter()
            _ = try await AudioAnalysisPCMReader.stream(url: url, sampleRate: 16_000, start: 0, end: heard) { meter.add($0) }
            return (nil, shown, heard, meter.peak, meter.power)
        }
        XCTAssertNil(found.error, file: file, line: line)
        XCTAssertEqual(found.video, total, accuracy: 0.15, "映像の長さ", file: file, line: line)
        XCTAssertEqual(found.audio, total, accuracy: 0.3, "音の長さ", file: file, line: line)
        XCTAssertGreaterThan(found.loud, 0.0001, "音が入っていない", file: file, line: line)
        print("BOARD 書き出し \(name): 映像 \(found.video) 秒、音 \(found.audio) 秒、いちばん大きい音 \(found.peak)")
    }

    private final class Meter {
        private(set) var peak: Float = 0
        private var sum = 0.0
        private var count = 0
        var power: Double { sum / Double(max(1, count)) }

        func add(_ values: [Float]) {
            for value in values {
                peak = max(peak, abs(value))
                sum += Double(value) * Double(value)
            }
            count += values.count
        }
    }

    // MARK: - 通しで

    /// 「スケボーの動画にして」と書いてから、直して、書き出すまで
    @MainActor
    func testSkateVideoFromTheChatToTheFile() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let samples = [BoardSample.park, .street]
        let talk = try AutoEditChatFlowTests.Talk(input(samples))
        defer { talk.close() }
        let original = talk.project.snapshot()

        talk.send("スケボーの動画にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        let first = check(made, samples, "skate")
        XCTAssertGreaterThanOrEqual(talk.seconds, 15)
        XCTAssertLessThanOrEqual(talk.seconds, 61)
        XCTAssertGreaterThanOrEqual(shown(first, samples), 6, "7 回のうち、見つけて見せた数")
        XCTAssertGreaterThan(share(first), 0.8, "待っているだけの時間が多い")
        // 最後の技は、決まった技。同じ技のスローが、そのあとに続く
        let normal = first.filter { !$0.isSlow }
        let last = try XCTUnwrap(normal.last { scene in scene.sample.runs.contains { scene.shows($0) } })
        XCTAssertTrue(last.sample.runs.contains { $0.isMade && last.shows($0) }, "最後が、決まった技でない")
        let replay = try XCTUnwrap(first.first(where: \.isSlow), "スローが無い")
        XCTAssertEqual(replay.sample.name, last.sample.name)
        XCTAssertGreaterThan(replay.start, last.start)
        XCTAssertGreaterThan(replay.from, last.from - 0.05)
        // 質感と効果。文字・字幕は、頼んでいないので付けない
        XCTAssertEqual(made.documentary.filmGrain, BoardFinisher.grain)
        XCTAssertFalse(made.videoEffects.isEmpty)
        XCTAssertTrue(made.subtitles.isEmpty)
        XCTAssertTrue(made.textClips.isEmpty)
        // 技の音を聞かせる所で、曲を下げる
        XCTAssertTrue(made.clips.contains(where: \.audio.leadsMusic))
        XCTAssertTrue(made.documentary.autoDucking)
        XCTAssertNotNil(made.audio.bgmURL)
        try export(made, "skate")

        talk.send("15秒にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 15, accuracy: 0.1)
        let short = check(talk.project.snapshot(), samples, "skate-15")
        XCTAssertGreaterThanOrEqual(shown(short, samples), 2)
        try export(talk.project.snapshot(), "skate-15")

        talk.send("もっとテンポよく")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let faster = talk.project.snapshot()
        check(faster, samples, "skate-faster")
        XCTAssertLessThanOrEqual(talk.seconds, 15.1)

        talk.send("もう少し長く")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertGreaterThan(talk.seconds, 15.5)
        check(talk.project.snapshot(), samples, "skate-longer")

        talk.act(.undo)
        XCTAssertEqual(talk.project.snapshot().clips.map(\.startTime), faster.clips.map(\.startTime))
        XCTAssertEqual(talk.project.snapshot().videoEffects, faster.videoEffects)
        // 元の素材は、そのまま覚えてある
        XCTAssertEqual(talk.project.autoEditReport?.firstOriginal?.clips.map(\.id), original.clips.map(\.id))
    }

    /// 雪の上では、音に頼らず、絵だけで滑りとジャンプを見つける
    @MainActor
    func testSnowboardVideoFromTheChatToTheFile() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let samples = [BoardSample.slope, .kicker]
        let talk = try AutoEditChatFlowTests.Talk(input(samples))
        defer { talk.close() }
        talk.send("スノボの動画を30秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        XCTAssertEqual(talk.seconds, 30, accuracy: 0.1)
        let all = check(made, samples, "snow")
        XCTAssertGreaterThanOrEqual(shown(all, samples), 4, "5 回のうち、見つけて見せた数")
        XCTAssertGreaterThan(share(all), 0.7, "待っているだけの時間が多い")
        XCTAssertTrue(all.contains(where: \.isSlow), "スローが無い")
        XCTAssertTrue(made.videoEffects.isEmpty, "雪の上では、効果を足さない")
        XCTAssertFalse(made.clips.contains(where: \.audio.leadsMusic))
        try export(made, "snow")
    }

    /// 曲を付けないときは、板の音はそのまま、風の音は小さくする
    @MainActor
    func testWithoutASong() throws {
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        for (wish, samples) in [("スケボーの動画を20秒で。BGMなし", [BoardSample.park]), ("スノボの動画を20秒で。BGMなし", [BoardSample.slope])] {
            AutoEditChatFlowTests.forgetDraft()
            let talk = try AutoEditChatFlowTests.Talk(input(samples, hasSong: false))
            talk.send(wish)
            XCTAssertEqual(talk.stage, .result, "\(wish): \(talk.answers)")
            let made = talk.project.snapshot()
            check(made, samples, samples[0].isSnow ? "snow-nosong" : "skate-nosong")
            XCTAssertNil(made.audio.bgmURL)
            XCTAssertEqual(talk.seconds, 20, accuracy: 0.2)
            XCTAssertEqual(made.clips.allSatisfy { $0.audio.effects.cleanup == BoardFinisher.wind }, samples[0].isSnow)
            XCTAssertFalse(made.clips.contains { $0.isMuted || $0.audio.volume < 0.99 }, "撮ったときの音を下げない")
            talk.close()
        }
    }

    /// 会場に大きな音楽が流れている、長い 1 本(音からは技が分からない)
    @MainActor
    func testLoudMusicAtThePlace() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        var event = BoardSample.park
        event.name = "event"
        event.hasLoudMusic = true
        event.seed = 31
        let talk = try AutoEditChatFlowTests.Talk(input([event]))
        defer { talk.close() }
        talk.send("スケボー風に")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        let all = check(made, [event], "event")
        XCTAssertGreaterThanOrEqual(shown(all, [event]), 3, "4 回のうち、見つけて見せた数")
        print("BOARD 会場の音: \(made.clips.map { "\($0.audio.volume)" })")
        try export(made, "event")
    }

    /// 滑っていない動画に「スケボー」を選んでも、ふつうのおまかせ編集として、ちゃんとできる
    @MainActor
    func testFootageWithoutAnyTrick() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        var still = BoardSample.street
        still.name = "nobody"
        still.runs = []
        let talk = try AutoEditChatFlowTests.Talk(input([still]))
        defer { talk.close() }
        talk.send("スケボーの動画を15秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertGreaterThan(talk.seconds, 5)
        XCTAssertLessThan(talk.seconds, 17)
        check(talk.project.snapshot(), [still], "nobody")
    }

    /// できあがったふつうの動画を「スケボー風に」と頼むと、作り方だけが変わる
    @MainActor
    func testChangingAFinishedVideoIntoASkateVideo() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let samples = [BoardSample.park]
        let talk = try AutoEditChatFlowTests.Talk(input(samples))
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.project.snapshot().documentary.filmGrain, 0)
        talk.send("スケボー風にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        XCTAssertEqual(made.documentary.filmGrain, BoardFinisher.grain, "\(talk.answers)")
        XCTAssertGreaterThanOrEqual(shown(check(made, samples, "changed"), samples), 2)
        talk.act(.undo)
        XCTAssertEqual(talk.project.snapshot().documentary.filmGrain, 0)
    }

    // MARK: - 文で選んだ作り方

    /// できあがりに使った作り方
    @MainActor
    private func style(_ talk: AutoEditChatFlowTests.Talk) -> TrendStyle? { talk.project.autoEditReport?.recipe?.trendPick.style }

    /// 文で選んだ作り方は、その頼みをキャンセルしたら残らない(前は、次の「曲を小さくして」で、全部がスケボー風に作り直された)
    @MainActor
    func testAStyleFromASentenceEndsWithThatWish() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]))
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk))
        // スケボーの動画への、ふつうの直し
        for wish in ["スケボーの動画を明るくして", "スケボーの板の音を大きくして"] {
            talk.send(wish)
            XCTAssertNil(style(talk), "\(wish): \(talk.answers)")
            if talk.stage != .result { talk.send("キャンセル") }
        }
        // 自動ではできないことも一緒に頼む → 選んでもらっているところで、キャンセルする
        talk.send("スケボー風にして、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("キャンセル")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let clips = talk.project.clips.map(\.startTime)
        talk.send("曲を小さくして")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), clips)

        // 「無料で作る」なら、スケボー風になる
        talk.send("スケボー風にして、弟の技だけ使って")
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.project.snapshot().documentary.filmGrain, BoardFinisher.grain)
        // 普通に戻す
        talk.send("スケボー風じゃなくて普通にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk))
        XCTAssertEqual(talk.project.snapshot().documentary.filmGrain, 0)
        XCTAssertTrue(talk.project.snapshot().videoEffects.isEmpty)
    }

    /// 選んでもらっている間に「スケボー風にして」と書いても、その作り方の設定で作る
    @MainActor
    func testAStyleWrittenWhileChoosingIsUsed() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]))
        defer { talk.close() }
        talk.send("弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("スケボー風にして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.pace, TrendStyle.skate.pace)
        XCTAssertEqual(talk.project.snapshot().documentary.filmGrain, BoardFinisher.grain)
    }

    /// 書き出せる長さより長い素材でも、頼まれた長さになる(前は「60秒で」が 30 秒ほどになった)
    @MainActor
    func testTheAskedLengthIsMetWithLongFootage() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let limit = try XCTUnwrap(PlanStore.shared.exportLimit)
        var long = try input([BoardSample.park, .street])
        let pair = long.clips
        while CompositionBuilder.totalDuration(for: long) <= limit + 10 { long.clips += pair.map { $0.duplicated() } }
        let talk = try AutoEditChatFlowTests.Talk(long)
        defer { talk.close() }
        talk.send("スケボーの動画を60秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 60, accuracy: 0.1)
        XCTAssertNil(talk.project.autoEditReport?.recipe?.settings.most)
    }

    /// 「15秒以内で」と頼んだ動画は、「もっとゆっくり」でも、その長さを超えない
    @MainActor
    func testSlowerStaysWithinTheLimit() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park, .street]))
        defer { talk.close() }
        talk.send("スケボーの動画を15秒以内で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertLessThanOrEqual(talk.seconds, 15.04)
        let before = talk.project.clips
        talk.act(.quick(.slower))
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertLessThanOrEqual(talk.seconds, 15.04)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.most, 15)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.pace, .slow)
        XCTAssertNotEqual(talk.project.clips.map(\.startTime), before.map(\.startTime))
        check(talk.project.snapshot(), [BoardSample.park, .street], "skate-slower")
    }

    /// 読めなかった素材を、調べ終わったことにしない(次に作るとき、また読む)
    @MainActor
    func testAFileThatCouldNotBeReadIsReadAgain() throws {
        let whole = try input([BoardSample.park], hasSong: false)
        let clip = whole.clips[0]
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("BoardEdit/broken.mov")
        let data = try Data(contentsOf: clip.url)
        try data.prefix(data.count / 2).write(to: copy)
        var broken = whole
        broken.clips = [Clip(url: copy, duration: clip.duration, naturalSize: clip.naturalSize, preferredTransform: clip.preferredTransform,
                             hasAudio: true, thumbnail: nil, name: "broken")]
        let asked = broken
        let before = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) }
        XCTAssertFalse(before.hasTries)
        try data.write(to: copy)
        let after = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) }
        XCTAssertTrue(after.hasTries)
    }

    private final class Seen {
        var values: [Double] = []
    }

    /// 必ず残す場面を選んでも、頼まれた長さのまま。技が無い動画でも、進み具合は戻らない
    @MainActor
    func testKeptScenesStayWithinTheAskedLength() throws {
        var nobody = BoardSample.street
        nobody.name = "nobody"
        nobody.runs = []
        for (sample, hasTricks) in [(BoardSample.park, true), (nobody, false)] {
            let start = try input([sample], hasSong: false)
            let clip = start.clips[0]
            var wanted = TrendStyle.skate.applying(to: AutoEditSettings())
            wanted.targetDuration = 15
            wanted.automaticLength = false
            wanted.useBGMBeats = false
            var hints = AutoEditPlanHints(keeps: [AutoEditShotHint(clipID: clip.id, start: 8, end: 10.5)])
            TrendStyle.skate.apply(to: &hints, pace: wanted.pace)
            wanted.planHints = hints
            let settings = wanted
            let seen = Seen()
            let made = try AutoEditChatFlowTests.waitFor {
                try await AutoEditor.build(snapshot: start, settings: settings, highlights: nil, progress: { seen.values.append($0) })
            }
            if hasTricks { XCTAssertEqual(CompositionBuilder.totalDuration(for: made), 15, accuracy: 0.1) }
            XCTAssertTrue(made.clips.contains { $0.startTime <= 8.1 && $0.endTime >= 10.4 }, "残す場面が無い: \(made.clips.map { [$0.startTime, $0.endTime] })")
            XCTAssertEqual(seen.values, seen.values.sorted(), "\(sample.name): 進み具合が戻っている")
        }
    }

    // MARK: - 部品

    func testEffectsForEachRole() {
        func shot(_ start: Double, _ end: Double, _ role: SkatePlan.Role, close: Bool = false) -> BoardFinisher.Shot {
            BoardFinisher.Shot(start: start, end: end, role: role, isClose: close)
        }
        let effects = BoardFinisher.effects(for: [
            shot(0, 2, .opening, close: true), shot(2, 3, .detail), shot(3, 6, .attempt), shot(6, 7, .detail), shot(7, 10, .attempt, close: true),
            shot(10, 11, .detail), shot(22, 26, .best), shot(26, 28, .replay), shot(28, 30, .closing)
        ])
        func types(at time: Double) -> [VideoEffectType] { effects.filter { $0.start <= time && $0.start + $0.duration > time }.map(\.type) }
        XCTAssertEqual(types(at: 1), [.fisheye, .oldCamcorder])
        XCTAssertEqual(types(at: 2.5), [.photocopy])
        XCTAssertEqual(types(at: 4), [])
        XCTAssertEqual(types(at: 6.5), [.oldCamcorder], "白黒の効果は、すぐには繰り返さない")
        XCTAssertEqual(types(at: 8), [.fisheye, .oldCamcorder])
        XCTAssertEqual(types(at: 24), [])
        XCTAssertEqual(types(at: 27), [], "スローは、そのまま見せる")
        XCTAssertEqual(types(at: 29), [.oldCamcorder])
        XCTAssertTrue(effects.allSatisfy { $0.duration >= 0.3 })
    }

    private func clip(_ name: String, seconds: Double, at url: URL? = nil) -> Clip {
        Clip(url: url ?? URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds, naturalSize: CGSize(width: 1080, height: 1920),
             preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: name)
    }

    /// 足したものは、作り直すときに全部外れる。人が付けたものは残る
    func testWhatTheStyleAddedCanBeTakenAway() {
        var before = ProjectSnapshot(clips: [clip("a", seconds: 3), clip("b", seconds: 1), clip("c", seconds: 4)], subtitles: [],
                                     subtitleStyle: SubtitleStyle.starter, audio: AudioSettings(), canvas: CanvasSettings())
        let own = VideoEffectClip(type: .vhs, start: 5, duration: 1, intensity: 0.5)
        before.videoEffects = [own]
        let cut = BoardCut(sport: .skate, roles: [before.clips[0].id: .opening, before.clips[1].id: .detail, before.clips[2].id: .best])
        let done = TrendFinisher.finish(before, pick: TrendPick(style: .skate, title: "", captions: true), colors: true, pickedMusic: false,
                                        board: cut, close: [before.clips[0].id])
        XCTAssertEqual(done.snapshot.videoEffects.count, 4)
        XCTAssertEqual(done.snapshot.documentary.filmGrain, BoardFinisher.grain)
        XCTAssertEqual(done.snapshot.documentary.vignette, BoardFinisher.vignette)
        let undone = TrendFinisher.removing(done.added, from: done.snapshot)
        XCTAssertEqual(undone.videoEffects, [own])
        XCTAssertEqual(undone.documentary, before.documentary)

        // 人が粒子を足してあれば、そのまま
        before.documentary.filmGrain = 0.5
        let kept = TrendFinisher.finish(before, pick: TrendPick(style: .skate), colors: true, pickedMusic: false, board: cut)
        XCTAssertEqual(kept.snapshot.documentary.filmGrain, 0.5)
        XCTAssertEqual(TrendFinisher.removing(kept.added, from: kept.snapshot).documentary.filmGrain, 0.5)

        // 雪の上: 効果は足さず、曲が無いときだけ、風の音を小さくする
        before.documentary.filmGrain = 0
        let snow = BoardCut(sport: .snow, roles: cut.roles)
        let slope = TrendFinisher.finish(before, pick: TrendPick(style: .snow), colors: true, pickedMusic: false, board: snow)
        XCTAssertEqual(slope.snapshot.videoEffects, [own])
        XCTAssertTrue(slope.snapshot.clips.allSatisfy { $0.audio.effects.cleanup == BoardFinisher.wind })
        XCTAssertTrue(TrendFinisher.removing(slope.added, from: slope.snapshot).clips.allSatisfy { $0.audio.effects.cleanup == nil })
    }

    /// 技の音を前に出す設定と、新しい効果は、保存して開き直しても残る
    func testSettingsAreSavedWithTheProject() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BoardEditSaved", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.mov")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data([0])))
        var saved = ProjectSnapshot(clips: [clip("a", seconds: 3, at: file)], subtitles: [], subtitleStyle: SubtitleStyle.starter,
                                    audio: AudioSettings(), canvas: CanvasSettings())
        saved.clips[0].audio.leadsMusic = true
        saved.videoEffects = [VideoEffectClip(type: .oldCamcorder, start: 0, duration: 1, intensity: 0.6),
                              VideoEffectClip(type: .photocopy, start: 1, duration: 1, intensity: 0.7)]
        let id = UUID()
        XCTAssertTrue(ProjectStore.saveNow(saved, projectID: id))
        guard case .loaded(let opened, _) = ProjectStore.open(projectID: id) else { return XCTFail("開けない") }
        XCTAssertEqual(opened.videoEffects.map(\.type), [.oldCamcorder, .photocopy])
        XCTAssertEqual(opened.clips.first?.audio.leadsMusic, true)
    }

    /// 掛け声ばかりの動画なので、頼まれるまで字幕は作らない
    func testCaptionsOnlyWhenAsked() {
        XCTAssertFalse(TrendPick(style: .skate).makesCaptions)
        XCTAssertFalse(TrendPick(style: .snow).makesCaptions)
        XCTAssertTrue(TrendPick(style: .cafe).makesCaptions)
        XCTAssertEqual(TrendStyle.asked(in: "スケボーの動画にして", isChange: false), .skate)
        XCTAssertEqual(TrendStyle.asked(in: "グラトリの動画", isChange: false), .snow)
        XCTAssertNil(TrendStyle.asked(in: "カフェの動画にして", isChange: false))
        var settings = AutoEditSettings()
        settings.cutNonSpeech = true
        settings.cutRetakes = true
        for style in [TrendStyle.skate, .snow] {
            XCTAssertFalse(style.applying(to: settings).cutNonSpeech, "滑っているだけの所を、話の整理で切らない")
            XCTAssertFalse(style.applying(to: settings).cutRetakes)
        }
    }

    /// 新しい 2 つの効果が、絵を変えていて、強さ 0 では変えない
    func testNewEffectsChangeThePicture() throws {
        let size = CGSize(width: 360, height: 640)
        let sample = BoardSample.park
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let spec = sample.spec
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            // 絵は左下が原点
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: size.width / CGFloat(sample.width), y: -size.height / CGFloat(sample.height))
            spec.painter?(ctx, 5.2)
        }
        let input = CIImage(cgImage: try XCTUnwrap(picture.cgImage))
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])
        func pixels(_ image: CIImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: Int(size.width) * Int(size.height) * 4)
            context.render(image, toBitmap: &data, rowBytes: Int(size.width) * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return data
        }
        func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
        }
        let before = try pixels(input)
        if let output = Self.output { try? picture.pngData()?.write(to: output.appendingPathComponent("board-effect-none.png")) }
        for type in [VideoEffectType.oldCamcorder, .photocopy, .fisheye] {
            for intensity in [0.45, 0.7, 1] {
                let shown = VideoEffectRenderer.apply([VideoEffectClip(type: type, start: 0, duration: 2, intensity: intensity)], to: input, time: 0.5, canvasSize: size)
                XCTAssertEqual(shown.extent, CGRect(origin: .zero, size: size), "\(type.rawValue): 大きさが変わった")
                let after = try pixels(shown)
                XCTAssertGreaterThan(difference(before, after), 1.5, "\(type.rawValue) \(intensity)")
                if let output = Self.output, let made = context.createCGImage(shown, from: shown.extent) {
                    try? UIImage(cgImage: made).pngData()?.write(to: output.appendingPathComponent("board-effect-\(type.rawValue)-\(Int(intensity * 100)).png"))
                }
            }
        }
        // 白黒コピーは、色が残らない
        let copy = try pixels(VideoEffectRenderer.apply([VideoEffectClip(type: .photocopy, start: 0, duration: 2, intensity: 0.7)], to: input, time: 0.5, canvasSize: size))
        let colour = stride(from: 0, to: copy.count, by: 4).map { abs(Int(copy[$0]) - Int(copy[$0 + 2])) }.reduce(0, +)
        XCTAssertLessThan(Double(colour) / Double(copy.count / 4), 3)
    }

    /// 作り方に合う曲を先に選ぶ。全部、曲の一覧にある
    @MainActor
    func testSongsForTheStyle() throws {
        for style in [TrendStyle.skate, .snow] {
            var settings = style.applying(to: AutoEditSettings())
            var hints = AutoEditPlanHints()
            style.apply(to: &hints, pace: settings.pace)
            settings.planHints = hints
            XCTAssertEqual(hints.songs, style.songs)
            let tracks = (style.songs + ["other"]).map {
                BGMTrack(id: $0, name: $0, mood: BGMMood.energetic.rawValue, bpm: 120, duration: 120, file: "\($0).m4a", bytes: nil, credit: nil)
            }
            let ranked = AutoEditMusicPicker.rank(tracks.shuffled(), settings: settings, length: 40, downloaded: ["other"])
            XCTAssertTrue(style.songs.contains(try XCTUnwrap(ranked.first).id), "\(ranked.map(\.id))")
        }
    }
}
