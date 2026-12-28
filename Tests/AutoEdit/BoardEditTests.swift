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

    /// 同じ動画を、iPhone の標準の設定で撮ったときと同じ形(HDR・横向きに記録して回す印)にしたもの
    @MainActor
    private static func phoneFile(_ sample: BoardSample) async throws -> URL {
        let key = "phone/" + sample.name
        if let url = files[key] { return url }
        let source = try await file(sample)
        let folder = source.deletingLastPathComponent().appendingPathComponent("phone", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(source.lastPathComponent)
        try await PhoneFootage.write(source, to: url)
        files[key] = url
        return url
    }

    @MainActor
    private func input(_ samples: [BoardSample], hasSong: Bool = true, isFromPhone: Bool = false) throws -> ProjectSnapshot {
        try AutoEditChatFlowTests.waitFor {
            var urls: [URL] = []
            for sample in samples {
                if isFromPhone {
                    urls.append(try await Self.phoneFile(sample))
                } else {
                    urls.append(try await Self.file(sample))
                }
            }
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

        /// 技が、弾く少し前から着地の少しあとまで入っているか(スローでもう一度見せる所は、技の所だけでよい)
        func shows(_ run: BoardSample.Run) -> Bool { from <= run.pop - (isSlow ? 0 : 0.1) && to >= run.landing + (isSlow ? 0.1 : 0.2) }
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input(samples), id: place.id)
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
        // 滑り終わったあとの話し声を、技と間違えない
        XCTAssertTrue(first.allSatisfy { $0.share > 0.4 }, "だれもいない場面がある: \(first.map(\.share))")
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
        let effects = Set(made.videoEffects.map(\.type))
        XCTAssertTrue(effects.contains(.oldCamcorder) && effects.contains(.photocopy), "\(made.videoEffects)")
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

    /// 1 回滑るごとに撮った短い動画を、まとめて入れたとき(いちばん多い使い方)
    @MainActor
    func testManyShortClipsFromTheChatToTheFile() throws { try makeFromManyShortClips() }

    /// 同じことを、iPhone の標準の設定で撮った形の動画(HDR・横向きに記録して回す印)で
    @MainActor
    func testClipsFilmedLikeAnIPhone() throws {
        let clip = try AutoEditChatFlowTests.waitFor { () -> (size: CGSize, turn: CGAffineTransform, transfer: String) in
            let asset = AVURLAsset(url: try await Self.phoneFile(BoardSample.tries[0]))
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let (size, turn, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
            let format = try XCTUnwrap(formats.first)
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            return (size, turn, transfer ?? "")
        }
        XCTAssertEqual(clip.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(clip.turn.b, 1)
        XCTAssertEqual(clip.transfer, kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        try makeFromManyShortClips(isFromPhone: true)
    }

    @MainActor
    private func makeFromManyShortClips(isFromPhone: Bool = false) throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let days: [(samples: [BoardSample], wish: String, name: String, least: Int)] = [
            (BoardSample.tries, "スケボーの練習をしている風景などをテンポよくカットしたい", "tries", 5),
            (BoardSample.laps, "スノボの動画にして", "laps", 3)
        ]
        for (samples, wish, kind, least) in days {
            let name = kind + (isFromPhone ? "-iphone" : "")
            let place = AutoEditChatFlowTests.AIPlace()
            defer { place.leave() }
            let talk = try AutoEditChatFlowTests.Talk(input(samples, isFromPhone: isFromPhone), id: place.id)
            defer { talk.close() }
            talk.send(wish)
            XCTAssertEqual(talk.stage, .result, "\(name): \(talk.answers)")
            let made = talk.project.snapshot()
            let all = check(made, samples, name)
            XCTAssertGreaterThanOrEqual(shown(all, samples), least, "\(name): 見つけて見せた技の数")
            XCTAssertGreaterThan(share(all), 0.85, "\(name): 待っているだけの時間が多い")
            XCTAssertTrue(all.allSatisfy { $0.share > 0.4 }, "\(name): だれもいない場面がある: \(all.map(\.share))")
            XCTAssertNotNil(all.first(where: \.isSlow), "\(name): スローが無い")
            let last = try XCTUnwrap(all.last { !$0.isSlow }, name)
            // 雪の上では、転んだかどうかまでは分からない
            XCTAssertTrue(last.sample.runs.contains { ($0.isMade || last.sample.isSnow) && last.shows($0) }, "\(name): 最後が、決まった技でない")
            try export(made, name)
            talk.send("15秒にして")
            XCTAssertEqual(talk.stage, .result, "\(name): \(talk.answers)")
            XCTAssertEqual(talk.seconds, 15, accuracy: 0.1, name)
            check(talk.project.snapshot(), samples, "\(name)-15")
        }
    }

    /// 雪の上では、音に頼らず、絵だけで滑りとジャンプを見つける
    @MainActor
    func testSnowboardVideoFromTheChatToTheFile() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let samples = [BoardSample.slope, .kicker]
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input(samples), id: place.id)
        defer { talk.close() }
        talk.send("スノボの動画を30秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        XCTAssertEqual(talk.seconds, 30, accuracy: 0.1)
        let all = check(made, samples, "snow")
        XCTAssertGreaterThanOrEqual(shown(all, samples), 4, "5 回のうち、見つけて見せた数")
        XCTAssertGreaterThan(share(all), 0.8, "待っているだけの時間が多い")
        XCTAssertTrue(all.allSatisfy { $0.share > 0.4 }, "だれもいない場面がある: \(all.map(\.share))")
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([event]), id: place.id)
        defer { talk.close() }
        talk.send("スケボー風に")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let made = talk.project.snapshot()
        let all = check(made, [event], "event")
        XCTAssertGreaterThanOrEqual(shown(all, [event]), 3, "4 回のうち、見つけて見せた数")
        XCTAssertTrue(all.allSatisfy { $0.share > 0.4 }, "だれもいない場面がある: \(all.map(\.share))")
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([still]), id: place.id)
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input(samples), id: place.id)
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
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

    /// 作り方の頼みをキャンセルしても、先に頼んであったことは、そのまま残る
    /// (前は「25秒以内で」を忘れ、作っている途中で止めたときは、次の「曲を小さくして」で全部がスケボー風になった)
    @MainActor
    func testCancellingAStyleKeepsWhatWasAskedBefore() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("25秒以内で、タイトルは「夏」")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let asked = talk.probe.settings
        XCTAssertEqual(asked.most, 25)
        XCTAssertEqual(asked.titleText, "夏")
        let made = talk.project.clips.map(\.startTime)

        // 選んでもらっているところで
        talk.send("スケボー風にして、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("キャンセル")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.probe.settings, asked)
        XCTAssertEqual(talk.probe.trend, TrendPick())

        // 作っている途中で
        talk.probe.stopsNext = true
        talk.send("スケボー風にして")
        XCTAssertFalse(talk.probe.stopsNext, "止める前に終わった")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), made)
        talk.send("曲を小さくして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), made)
        XCTAssertEqual(talk.probe.settings.most, 25)

        // 止めたあとの「もう一度」は、その続き
        talk.probe.stopsNext = true
        talk.send("スケボー風にして")
        XCTAssertNil(style(talk), "\(talk.answers)")
        talk.send("もう一度")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        // もうその作り方なら、作り直さない
        let skate = talk.project.clips.map(\.startTime)
        talk.send("スケボー風にして")
        XCTAssertEqual(talk.answers, [String(localized: "もう、そうしてあります。")])
        XCTAssertEqual(talk.project.clips.map(\.startTime), skate)
    }

    /// 選んでもらっている間に続けて書いたら、あとに書いた長さになり、前に書いたことも落とさない
    @MainActor
    func testWishesWrittenWhileChoosingAreAllRead() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        talk.send("弟の技だけ使って、30秒で")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("スケボー風にして、15秒で")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains("弟の技だけ使って"), "\(talk.answers)")
        XCTAssertFalse(talk.answers.joined().contains("スケボー風"), "\(talk.answers)")
        // 文で頼まれた作り方は、書きかけに残さない
        XCTAssertNil(AutoEditDraft.trend.style)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.seconds, 15, accuracy: 0.1)

        // できあがりへの直しを選んでもらっている間に、作り方を選び直したとき(AI に頼めるときだけ、選んでもらう)
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        talk.send("弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("スケボー風じゃなくて普通にして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains("弟の技だけ使って"), "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk))
        talk.close()
    }

    /// カードで選んだ作り方も、途中でキャンセルしたら残らない(前は、次の「もう少し短く」で、全部がその作り方になった)
    @MainActor
    func testAPickedStyleEndsWithTheCancelledMaking() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let skate = TrendPick(style: .skate)

        talk.probe.stopsNext = true
        talk.pick(skate, makes: true)
        XCTAssertFalse(talk.probe.stopsNext, "止める前に終わった")
        XCTAssertNil(style(talk), "\(talk.answers)")
        let before = talk.seconds
        talk.send("もう少し短く")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.probe.trend, TrendPick())
        XCTAssertLessThan(talk.seconds, before - 0.4)

        // 止めたあとに、同じ作り方をもう一度選んだら、その作り方で作る
        talk.probe.stopsNext = true
        talk.pick(skate, makes: true)
        XCTAssertNil(style(talk), "\(talk.answers)")
        talk.pick(skate, makes: true)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")

        // 選んだだけなら、あいさつでは消えず、「キャンセル」で、選ぶ前に戻る
        let made = talk.project.clips.map(\.startTime)
        talk.pick(TrendPick(style: .snow), makes: false)
        talk.send("こんにちは")
        XCTAssertEqual(talk.probe.trend.style, .snow, "\(talk.answers)")
        talk.send("キャンセル")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers, [String(localized: "キャンセルしました。")])
        XCTAssertEqual(talk.probe.trend.style, .skate)
        XCTAssertEqual(talk.project.clips.map(\.startTime), made)
    }

    /// できあがりへの直しを選んでもらっている間に、作り方を選び直しても、頼んだ長さは、いまの動画から数えたまま
    /// (前は、20 秒の動画への「5秒短くして」が、38 秒の元の動画から 5 秒短い、33 秒になった)
    @MainActor
    func testAnOpenChangeKeepsItsLengthWhenTheStyleChanges() throws {
        AutoEditChatFlowTests.forgetDraft()
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let before = talk.seconds
        talk.send("5秒短くして、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("スケボー風にして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains("弟の技だけ使って"), "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.seconds, before - 5, accuracy: 0.15)
    }

    /// できあがりの作り方を替えるときの長さは、いまの動画から数える。長さを言わなければ、前に頼まれた長さのまま
    /// (前は、20 秒のできあがりへの「スケボー風にして、5秒短くして」が、38 秒の元の動画から 5 秒短い、33 秒になった)
    @MainActor
    func testAStyleKeepsTheLengthOfTheFinishedVideo() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        talk.send("スケボー風にして")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 20, accuracy: 0.15)
        talk.send("スケボー風じゃなくて普通にして、5秒短くして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk))
        XCTAssertLessThan(talk.seconds, 16.3)
        XCTAssertGreaterThan(talk.seconds, 11.5)
        let before = talk.seconds
        talk.send("スケボー風にして、2秒長くして")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, before + 2, accuracy: 0.15)
    }

    /// 作り方と一緒に上限だけを頼まれたときは、もう収まっていれば、長くしない(前は、20 秒の動画が 30 秒近くになった)
    @MainActor
    func testAStyleWithALimitDoesNotGetLonger() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        talk.send("スケボー風にして、30秒以内で")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        XCTAssertLessThanOrEqual(talk.seconds, 20.1)
        XCTAssertGreaterThan(talk.seconds, 16)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.most, 30)
    }

    /// もう頼まれた長さの動画: 長さは覚えておき、あとで作り方を替えても、その長さにする。
    /// 「15秒で、もっとテンポよく」は、もう 15 秒でも、テンポの頼みを落とさずに、15 秒のまま選び直す
    @MainActor
    func testALengthAlreadyThereIsKeptWithOtherWishes() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.slope]), id: place.id)
        defer { talk.close() }
        let already = String(localized: "もう、その長さになっています。")
        talk.send("スノボ風に")
        XCTAssertEqual(style(talk), .snow, "\(talk.answers)")
        XCTAssertTrue(talk.probe.settings.automaticLength)
        let there = (talk.seconds * 10).rounded(.up) / 10
        talk.send("\(there)秒にして")
        XCTAssertEqual(talk.answers, [already])
        XCTAssertFalse(talk.probe.settings.automaticLength)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.targetDuration, there)
        talk.send("15秒にして")
        XCTAssertEqual(talk.seconds, 15, accuracy: 0.3, "\(talk.answers)")
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.pace, .normal)
        talk.send("15秒で、もっとテンポよく")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertFalse(talk.answers.contains(already), "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 15, accuracy: 0.3, "\(talk.answers)")
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.pace, .fast)
        XCTAssertEqual(style(talk), .snow)
    }

    /// 長さを頼んでいない直しのあとでも、作り方を替えたら、その作り方の長さになる
    /// (前は、だれも頼んでいない、いまの長さちょうどになった)
    @MainActor
    func testAChangeWithoutALengthDoesNotFixTheLength() throws {
        AutoEditChatFlowTests.forgetDraft()
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in
            AICutPlan(keep: [.init(clip: 0, start: 2, end: 12, part: "intro", reason: ""), .init(clip: 0, start: 20, end: 29, part: "ending", reason: "")])
        }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park, .street]), id: place.id)
        defer { talk.close() }
        talk.act(.suggest(.automatic))
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertTrue(talk.probe.settings.automaticLength)
        talk.send("弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertTrue(talk.probe.settings.automaticLength)
        talk.send("スケボー風にして")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        XCTAssertTrue(talk.probe.settings.automaticLength)
        XCTAssertGreaterThanOrEqual(talk.seconds, 18)
        XCTAssertLessThanOrEqual(talk.seconds, 28)
    }

    /// 作り方を選び直したら、前に書いた頼みも、1 つずつ順に読み直す(前は「30秒で」のあとの「5秒短くして」を忘れて、30 秒に戻った)
    @MainActor
    func testEarlierLinesAreReadOneByOne() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("弟の技だけ使って、30秒で")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("5秒短くして")
        XCTAssertEqual(talk.probe.settings.targetDuration, 25, "\(talk.answers)")
        talk.send("スケボー風にして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertEqual(talk.probe.settings.targetDuration, 25)
        XCTAssertTrue(talk.answers.joined().contains("弟の技だけ使って"), "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 25, accuracy: 0.15)
    }

    /// カードで選んだだけの作り方は、「もう少し短く」や「元に戻す」では使わず、次に送るまで、選んだまま残す
    /// (前は、「もう少し短く」で、全部がその作り方に変わった)
    @MainActor
    func testAPickedStyleWaitsForTheNextSend() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("スケボーの動画を25秒で")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        let (before, snow) = (talk.seconds, TrendPick(style: .snow))
        talk.pick(snow, makes: false)
        XCTAssertEqual(talk.probe.trend, snow)
        talk.act(.quick(.shorter))
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertLessThan(talk.seconds, before - 0.4)
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.pace, TrendStyle.skate.pace)
        XCTAssertEqual(talk.probe.trend, snow)
        talk.act(.undo)
        XCTAssertEqual(talk.seconds, before, accuracy: 0.05)
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.probe.trend, snow)
        // 途中で止めても
        talk.probe.stopsNext = true
        talk.act(.quick(.longer))
        XCTAssertFalse(talk.probe.stopsNext)
        XCTAssertEqual(talk.seconds, before, accuracy: 0.05)
        XCTAssertEqual(talk.probe.trend, snow)
        talk.send("キャンセル")
        XCTAssertEqual(talk.probe.trend.style, .skate, "\(talk.answers)")

        // できあがりへの直しを選んでもらっているときも、その直しだけをする
        AICutEditor.isClosedForTest = false
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        talk.send("5秒短くして、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.pick(snow, makes: false)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .skate)
        XCTAssertEqual(talk.seconds, before - 5, accuracy: 0.15)
        XCTAssertEqual(talk.probe.trend, snow)
        // 次に送ったら、選んだ作り方で作る
        talk.send("")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(style(talk), .snow)
    }

    /// 文と一緒に、カードで同じ作り方を 2 回選んでから「キャンセル」しても、できあがりの作り方に戻る
    @MainActor
    func testAStylePickedTwiceEndsWithTheCancelledWish() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        talk.probe.typed = "弟の技だけ使って"
        for _ in 0..<2 {
            talk.pick(TrendPick(style: .skate), makes: true)
            XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        }
        talk.send("キャンセル")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.probe.trend, TrendPick())
        let clips = talk.project.clips.map(\.startTime)
        talk.send("曲を小さくして")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), clips)
    }

    /// AI に頼むかを選んでもらっている間に、その場の直しをしても、先の頼みを黙って捨てない・勝手に全部を作り直さない
    @MainActor
    func testAQuickFixKeepsTheOpenWish() throws {
        AutoEditChatFlowTests.forgetDraft()
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        let open = "弟の技だけ使って"
        talk.send(open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        let volume = talk.project.audio.bgmVolume
        talk.send("曲を小さくして")
        XCTAssertLessThan(talk.project.audio.bgmVolume, volume, "\(talk.answers)")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains(open), "\(talk.answers)")
        talk.send("ありがとう")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        // 「もう少し短く」は、すぐ短くする。その場でできずに作り直したときは、先の頼みの文が入力欄に戻る
        let before = talk.seconds
        talk.act(.quick(.shorter))
        XCTAssertLessThan(talk.seconds, before - 0.4, "\(talk.answers)")
        XCTAssertEqual(try XCTUnwrap(talk.probe.result).after, talk.seconds, accuracy: 0.1)
        if talk.stage == .result { XCTAssertEqual(talk.probe.text, open) } else { XCTAssertEqual(talk.stage, .offer, "\(talk.answers)") }
        talk.act(.undo)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, before, accuracy: 0.05)
        XCTAssertEqual(talk.probe.text, open)

        // 「5秒短くして」は、頼まれたときに数えた長さのまま。その場の直しのあとの動画から、もう一度数えない
        talk.send("5秒短くして、" + open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("曲を小さくして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.act(.quick(.shorter))
        if talk.stage == .offer {
            // もう 5 秒より短くなっていれば、長くはしない。曲に合わせて切るので、少し短いことはある
            let goal = min(talk.seconds, before - 5)
            talk.act(.makeFree)
            XCTAssertLessThanOrEqual(talk.seconds, goal + 0.15, "\(talk.answers)")
            XCTAssertGreaterThan(talk.seconds, goal - 1.2, "\(talk.answers)")
        }
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        while abs(talk.seconds - before) > 0.05, talk.probe.result?.canUndo == true { talk.act(.undo) }
        XCTAssertEqual(talk.seconds, before, accuracy: 0.05)
        AutoEditChatFlowTests.forgetDraft()

        // 新しく作る頼みを選んでもらっているとき: いまの動画を直して、頼みの文は入力欄に戻す
        let wish = "スケボー風にして、弟の技だけ使って"
        talk.send(wish)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertEqual(talk.probe.trend.style, .skate)
        talk.act(.quick(.shorter))
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertLessThan(talk.seconds, before - 0.4)
        XCTAssertEqual(talk.probe.trend, TrendPick())
        XCTAssertEqual(talk.probe.text, wish)
        let clips = talk.project.clips.map(\.startTime)
        talk.send("曲を小さくして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertNil(style(talk), "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), clips)
        // 「元に戻して」は、いつもいまの動画のこと
        talk.send(wish)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("元に戻して")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.answers, [String(localized: "元に戻しました。")])
        XCTAssertNil(style(talk))
        XCTAssertEqual(talk.probe.trend, TrendPick())
    }

    /// 選んでもらっている頼みは、その場の直しを途中で止めても、書きかけの文があっても、なくならない
    @MainActor
    func testAnOpenWishIsNeverLost() throws {
        AutoEditChatFlowTests.forgetDraft()
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("スケボーの動画を20秒で")
        XCTAssertEqual(style(talk), .skate, "\(talk.answers)")
        let (before, volume, open) = (talk.seconds, talk.project.audio.bgmVolume, "弟の技だけ使って")
        talk.send(open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        // その場の直しを、途中で止める
        talk.probe.stopsNext = true
        talk.send("曲を小さくして")
        XCTAssertFalse(talk.probe.stopsNext)
        XCTAssertEqual(talk.project.audio.bgmVolume, volume)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains(open), "\(talk.answers)")
        // 書きかけの文があるときに「もう少し短く」: 選んでもらっていた文も、書きかけの文も、入力欄に残る
        talk.probe.typed = "もっと明るく"
        talk.act(.quick(.shorter))
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertLessThan(talk.seconds, before - 0.4)
        XCTAssertEqual(talk.probe.text, open + "\nもっと明るく")
        XCTAssertEqual(AutoEditDraft.order, talk.probe.text)
        // そのまま送ると、どちらも読む
        talk.send("")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains(open), "\(talk.answers)")
        XCTAssertTrue(talk.project.clips.allSatisfy { $0.filter.adjustments.exposure > 0.05 }, "\(talk.answers)")
        talk.act(.forget)
        XCTAssertEqual(talk.stage, .result)
    }

    /// 「30秒以内で」を選んでもらっている間に「もう少し短く」しても、そのあとで長くならない(前は、30 秒まで長くなった)
    @MainActor
    func testALimitDoesNotMakeAShorterVideoLonger() throws {
        AutoEditChatFlowTests.forgetDraft()
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("20秒で")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        talk.send("30秒以内で、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        let before = talk.seconds
        talk.act(.quick(.shorter))
        let shorter = talk.seconds
        XCTAssertLessThan(shorter, before - 0.4, "\(talk.answers)")
        if talk.stage == .offer, talk.probe.offer.canMakeFree { talk.act(.makeFree) }
        XCTAssertLessThanOrEqual(talk.seconds, shorter + 0.6, "\(talk.answers)")
    }

    /// はじめの頼みを選んでもらっている間の「10秒短くして」「もっと短くして」は、先に頼んだ長さから数える(前は、何も変わらなかった)
    @MainActor
    func testALengthIsCountedFromTheOneAskedBefore() throws {
        AutoEditChatFlowTests.forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park]), id: place.id)
        defer { talk.close() }
        talk.send("スケボーの動画を30秒で、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertEqual(talk.probe.settings.targetDuration, 30)
        talk.send("10秒短くして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertEqual(talk.probe.settings.targetDuration, 20)
        talk.send("もっと短くして")
        XCTAssertEqual(talk.probe.settings.targetDuration, 14)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 14, accuracy: 0.1)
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(long, id: place.id)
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
        let place = AutoEditChatFlowTests.AIPlace()
        defer { place.leave() }
        let talk = try AutoEditChatFlowTests.Talk(input([BoardSample.park, .street]), id: place.id)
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

    /// 技に付けた文字は、スローの方ではなく、はじめに見せる方に出す
    @MainActor
    func testATextStaysWithTheTrick() throws {
        var material = try input([BoardSample.park], hasSong: false)
        let whole = CompositionBuilder.totalDuration(for: material)
        material.textClips = [TextClip(text: "着地", start: 30.4, duration: 0.8), TextClip(text: "4回目", start: 29.4, duration: 2.6),
                              TextClip(text: "全部", start: 0, duration: whole)]
        material.subtitles = stride(from: 0, to: 36, by: 3).map { SubtitleCue(start: $0 + 0.4, end: $0 + 2.9, text: "\(Int($0))") }
        let start = material
        var wanted = TrendStyle.skate.applying(to: AutoEditSettings())
        wanted.targetDuration = 25
        wanted.automaticLength = false
        wanted.useBGMBeats = false
        var hints = AutoEditPlanHints()
        TrendStyle.skate.apply(to: &hints, pace: wanted.pace)
        wanted.planHints = hints
        let settings = wanted
        let made = try AutoEditChatFlowTests.waitFor {
            try await AutoEditor.build(snapshot: start, settings: settings, highlights: nil, progress: nil)
        }
        XCTAssertTrue(made.clips.contains { $0.speed < 0.95 }, "スローが無い")
        let places = CompositionBuilder.timelineLayout(for: made)
        for (name, longest) in [("着地", 0.85), ("4回目", 2.65)] {
            let text = try XCTUnwrap(made.textClips.first { $0.text == name })
            let index = try XCTUnwrap(made.clips.indices.first { places[$0].start <= text.start + 0.01 && places[$0].end > text.start + 0.1 })
            XCTAssertGreaterThan(made.clips[index].speed, 0.95, "\(name): スローの方に付いている")
            XCTAssertLessThanOrEqual(text.duration, longest, "\(name): スローの所まで続いている")
        }
        let all = try XCTUnwrap(made.textClips.first { $0.text == "全部" })
        XCTAssertEqual(all.start, 0, accuracy: 0.05)
        XCTAssertEqual(all.duration, CompositionBuilder.totalDuration(for: made), accuracy: 0.1)
        // 字幕は、付けた場面の上にだけ出る
        XCTAssertGreaterThan(made.subtitles.count, 3)
        for cue in made.subtitles {
            let from = try XCTUnwrap(Double(cue.text)) + 0.4
            XCTAssertLessThanOrEqual(cue.duration, 2.55, "字幕 \(cue.text)")
            for (clip, place) in zip(made.clips, places) {
                let (a, b) = (max(place.start, cue.start), min(place.end, cue.end))
                guard b - a > 0.1 else { continue }
                let shown = clip.startTime + (a - place.start) * clip.speed
                XCTAssertGreaterThan(shown, from - 0.15, "字幕 \(cue.text): 前の場面に出ている")
                XCTAssertLessThan(shown + (b - a) * clip.speed, from + 2.65, "字幕 \(cue.text): 後ろの場面に出ている")
            }
        }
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
        // 何度読んでも同じファイルなら、読めた所までで決める
        for _ in 0..<2 {
            let again = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) }
            XCTAssertFalse(again.hasTries)
        }
        try data.write(to: copy)
        let after = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) }
        XCTAssertTrue(after.hasTries)
    }

    /// 1 つのファイルから分けたクリップがいくつあっても、読めなかった回数は、作るたびに 1 回と数える
    /// (前は、1 回目で「もう 2 回」と数えて、読めないままの結果を覚えてしまった)
    @MainActor
    func testAFileUsedTwiceIsReadAgain() throws {
        let whole = try input([BoardSample.park], hasSong: false)
        let clip = whole.clips[0]
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("BoardEdit/broken-\(UUID().uuidString).mov")
        let data = try Data(contentsOf: clip.url)
        try data.prefix(data.count / 2).write(to: copy)
        func part(_ from: Double, _ to: Double) -> Clip {
            var part = Clip(url: copy, duration: clip.duration, naturalSize: clip.naturalSize, preferredTransform: clip.preferredTransform,
                            hasAudio: true, thumbnail: nil, name: "broken")
            part.startTime = from
            part.endTime = to
            return part
        }
        var broken = whole
        broken.clips = [part(0, 12), part(12, 20), part(24, 36)]
        let asked = broken
        for count in 1...2 {
            _ = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) }
            for item in asked.clips { XCTAssertEqual(BoardFootage.remembers(item), count == 2, "\(count) 回目") }
        }
    }

    /// 音だけ読めない素材でも、絵は覚えておく(前は、作り直すたびに全部を読み直して、長く待たせた)
    @MainActor
    func testAFileWithoutReadableSoundIsNotReadEachTime() throws {
        let whole = try input([BoardSample.park], hasSong: false)
        let clip = whole.clips[0]
        let silent = FileManager.default.temporaryDirectory.appendingPathComponent("BoardEdit/silent-\(UUID().uuidString).mov")
        try AutoEditChatFlowTests.waitFor {
            let asset = AVURLAsset(url: clip.url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let length = try await asset.load(.duration)
            let movie = AVMutableComposition()
            let track = try XCTUnwrap(movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: XCTUnwrap(tracks.first), at: .zero)
            let export = try XCTUnwrap(AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough))
            try await export.export(to: silent, as: .mov)
        }
        var quiet = whole
        quiet.clips = [Clip(url: silent, duration: clip.duration, naturalSize: clip.naturalSize, preferredTransform: clip.preferredTransform,
                            hasAudio: true, thumbnail: nil, name: "silent")]
        let asked = quiet
        let seen = Seen()
        var times: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            let found = try AutoEditChatFlowTests.waitFor { try await BoardFootage.find(in: asked, sport: .skate) { seen.values.append($0) } }
            times.append(Date().timeIntervalSince(start))
            XCTAssertTrue(found.hasTries, "音が読めなくても、絵で見つける")
            XCTAssertEqual(seen.values, seen.values.sorted())
            seen.values = []
        }
        print("BOARD 音の読めない素材: \(times)")
        XCTAssertLessThan(times[1], max(0.5, times[0] / 3))
        XCTAssertLessThan(times[2], max(0.5, times[0] / 3))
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
        let few: [ClosedRange<Double>] = [8...10.5]
        // 残す場面だけで、もう頼まれた長さの 8 割・ちょうどになるとき(前は 15 秒の頼みが 26 秒になった)
        let many: [ClosedRange<Double>] = [1...4, 8...12, 17...21.5]
        let full: [ClosedRange<Double>] = [0.5...8, 9...12.5, 16...20]
        // 並べ方が替わる所で、行ったり来たりしていたとき(前は 16.75 秒になった)
        let between: [ClosedRange<Double>] = [2.12...6.53]
        let cases: [(samples: [BoardSample], hasTricks: Bool, kept: [ClosedRange<Double>], slack: Double)] = [
            ([.park], true, few, 0.1), ([.park], true, many, 1.2), ([.park], true, full, 1.2), ([.park, .street], true, between, 0.35), ([nobody], false, few, 0),
        ]
        for (samples, hasTricks, kept, slack) in cases {
            let start = try input(samples, hasSong: false)
            let clip = start.clips[0]
            var wanted = TrendStyle.skate.applying(to: AutoEditSettings())
            wanted.targetDuration = 15
            wanted.automaticLength = false
            wanted.useBGMBeats = false
            var hints = AutoEditPlanHints(keeps: kept.map { AutoEditShotHint(clipID: clip.id, start: $0.lowerBound, end: $0.upperBound) })
            TrendStyle.skate.apply(to: &hints, pace: wanted.pace)
            wanted.planHints = hints
            let settings = wanted
            let seen = Seen()
            let made = try AutoEditChatFlowTests.waitFor {
                try await AutoEditor.build(snapshot: start, settings: settings, highlights: nil, progress: { seen.values.append($0) })
            }
            let ranges = made.clips.filter { $0.speed > 0.95 }.map { [$0.startTime, $0.endTime] }
            if hasTricks {
                XCTAssertEqual(CompositionBuilder.totalDuration(for: made), 15, accuracy: slack, "\(kept): \(ranges)")
            }
            for scene in kept {
                XCTAssertTrue(ranges.contains { $0[0] <= scene.lowerBound + 0.1 && $0[1] >= scene.upperBound - 0.1 }, "残す場面 \(scene) が無い: \(ranges)")
            }
            XCTAssertEqual(seen.values, seen.values.sorted(), "\(samples[0].name): 進み具合が戻っている")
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

    /// 短い場面も近くの場面も無い動画でも、効果が見える。技そのものと、いちばんの技にはかけない
    func testEffectsAreShownWithoutShortScenes() throws {
        func shot(_ start: Double, _ end: Double, _ role: SkatePlan.Role, pop: Double? = nil, close: Bool = false) -> BoardFinisher.Shot {
            BoardFinisher.Shot(start: start, end: end, role: role, pop: pop, isClose: close)
        }
        let plain = [shot(0, 2.5, .opening, pop: 1), shot(2.5, 5.5, .attempt, pop: 3.6), shot(5.5, 8.5, .attempt, pop: 6.9),
                     shot(8.5, 11.5, .attempt, pop: 8.7), shot(11.5, 15, .best, pop: 13), shot(15, 18, .replay, pop: 15.5)]
        let effects = BoardFinisher.effects(for: plain)
        XCTAssertEqual(effects.map(\.type), [.oldCamcorder, .photocopy])
        XCTAssertEqual(effects[0].start, 0)
        XCTAssertEqual(effects[0].duration, 2.5, accuracy: 0.001)
        XCTAssertEqual(effects[1].start, 5.5, "滑り出しが短い挑戦ではなく、まん中あたりの挑戦")
        XCTAssertEqual(effects[1].duration, 1.3, accuracy: 0.001)
        // テンポが速くて、滑り出しがどれも短い動画は、いちばん長い所に
        let quick = BoardFinisher.effects(for: [shot(0, 2, .opening, pop: 0.5), shot(2, 4, .attempt, pop: 2.42), shot(4, 6, .attempt, pop: 4.35),
                                                shot(6, 8, .attempt, pop: 6.5), shot(8, 11, .best, pop: 9.2)])
        XCTAssertEqual(quick.map(\.type), [.oldCamcorder, .photocopy])
        XCTAssertEqual(quick[1].start, 6)
        XCTAssertEqual(quick[1].duration, 0.4, accuracy: 0.001)
        // 冒頭の場面が無い、短い動画: はじめの挑戦に昔のビデオ、別の挑戦の滑り出しに白黒コピー
        let small = BoardFinisher.effects(for: [shot(0, 3, .attempt, pop: 1.2), shot(3, 6, .attempt, pop: 4), shot(6, 9, .best, pop: 7)])
        XCTAssertEqual(small.map(\.type), [.oldCamcorder, .photocopy])
        XCTAssertEqual(small.map(\.start), [0, 3])
        XCTAssertEqual(small[1].duration, 0.9, accuracy: 0.001)
        // 挑戦がほかに無ければ、いちばんの技の滑り出しに。技そのものは、色のまま
        let short = BoardFinisher.effects(for: [shot(0, 3, .attempt, pop: 1.2), shot(3, 6, .best, pop: 4), shot(6, 8, .replay)])
        XCTAssertEqual(short.map(\.type), [.oldCamcorder, .photocopy])
        XCTAssertEqual(short.map(\.start), [0, 3])
        XCTAssertEqual(short[1].duration, 0.9, accuracy: 0.001)
        let single = BoardFinisher.effects(for: [shot(0, 4, .best, pop: 1.6)])
        XCTAssertEqual(single.map(\.type), [.photocopy])
        XCTAssertEqual(single[0].duration, 1.5, accuracy: 0.001)
        // 近くの場面だけに効果があるとき
        let near = BoardFinisher.effects(for: [shot(0, 2, .opening, pop: 1, close: true), shot(2, 5, .attempt, pop: 3.4), shot(5, 8, .best, pop: 6)])
        XCTAssertEqual(near.map(\.type), [.fisheye, .oldCamcorder, .photocopy])
    }

    /// 形の違うクリップが先頭に来ても、画面の形は変わらない
    func testTheShapeOfThePictureStays() {
        func clip(_ width: CGFloat, _ height: CGFloat) -> Clip {
            Clip(url: URL(fileURLWithPath: "/tmp/\(Int(width)).mov"), duration: 5, naturalSize: CGSize(width: width, height: height),
                 preferredTransform: .identity, hasAudio: true, thumbnail: nil, name: "\(Int(width))")
        }
        let (tall, wide) = (clip(478, 850), clip(1920, 1080))
        var project = ProjectSnapshot(clips: [tall, wide], subtitles: [], subtitleStyle: SubtitleStyle.starter, audio: AudioSettings(),
                                      canvas: CanvasSettings())
        XCTAssertEqual(project.canvas.aspect, .original)
        XCTAssertEqual(AutoEditor.canvas(of: project, showing: [wide, tall]).aspect, .portrait9x16)
        XCTAssertEqual(AutoEditor.canvas(of: project, showing: [tall, wide]), project.canvas)
        project.clips = [wide, tall]
        XCTAssertEqual(AutoEditor.canvas(of: project, showing: [tall]).aspect, .landscape16x9)
        // 90 度回してあるクリップは、回したあとの形で見る
        project.clips[0].geometry.rotationQuarterTurns = 1
        XCTAssertEqual(AutoEditor.canvas(of: project, showing: [tall]).aspect, .original)
        // 自分で選んだ形は、そのまま
        project.canvas.aspect = .square
        XCTAssertEqual(AutoEditor.canvas(of: project, showing: [tall]).aspect, .square)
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
