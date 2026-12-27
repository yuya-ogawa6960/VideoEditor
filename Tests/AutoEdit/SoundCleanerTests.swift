import XCTest
import AVFoundation
import CryptoKit
@testable import VideoEditor

/// 「音をきれいに」をアプリで使う所: ファイル・保存・聞き分け・まとめてかける
final class SoundCleanerTests: XCTestCase {
    private typealias Core = SoundCleanTests
    private var made: [URL] = []

    override func tearDown() {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made = []
        super.tearDown()
    }

    private func place(_ ending: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clean-\(UUID().uuidString).\(ending)")
        made.append(url)
        return url
    }

    private func write(_ sound: [[Float]], rate: Double = 48_000) throws -> URL {
        let url = place("caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(sound.count)))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { file.close() }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sound[0].count)))
        buffer.frameLength = buffer.frameCapacity
        let data = try XCTUnwrap(buffer.floatChannelData)
        for (c, samples) in sound.enumerated() { for i in samples.indices { data[c][i] = samples[i] } }
        try file.write(from: buffer)
        return url
    }

    private func read(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536))
        let data = try XCTUnwrap(buffer.floatChannelData)
        var sound = [[Float]](repeating: [], count: Int(file.processingFormat.channelCount))
        // 1 回で全部は読めないことがある
        while file.framePosition < file.length {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            for c in sound.indices { sound[c] += UnsafeBufferPointer(start: data[c], count: Int(buffer.frameLength)) }
        }
        return sound
    }

    /// いちばん大きい所
    private func top(_ x: [Float]) -> Int? {
        let size = x.map(abs).max() ?? 0
        return x.firstIndex { abs($0) == size }
    }

    // MARK: ファイル

    /// 直しても、長さも時刻も変わらない(映像とずれない)
    func testFilesKeepTheirTimeAndLength() throws {
        for (rate, channels) in [(48_000.0, 2), (44_100.0, 1), (24_000.0, 1), (16_000.0, 1)] {
            let n = Int(2.5 * rate)
            var dice = Core.Dice(state: 3)
            var mono = (0..<n).map { _ -> Float in Float(0.002 * dice.normal()) }
            for i in 0..<40 { mono[Int(1.2 * rate) + i] = 0.8 * Float(40 - i) / 40 }
            let input = try write([[Float]](repeating: mono, count: channels), rate: rate)
            for ending in ["caf", "m4a"] {
                let output = place(ending)
                try SoundCleaner.process(input: input, output: output, plan: SoundCleanup(.music, noise: 0.5, finish: 0).plan)
                let back = try read(output)
                XCTAssertEqual(back.count, channels)
                XCTAssertEqual(back[0].count, n, accuracy: ending == "caf" ? 0 : 2048, ending)
                XCTAssertEqual(try XCTUnwrap(top(back[0])), Int(1.2 * rate), accuracy: ending == "caf" ? 0 : 24, "\(ending) \(rate)")
            }
        }
    }

    /// どの種類・どの組み合わせでも、できあがりは同じ長さ(ひびきは、終わりに余韻が付くだけ)
    func testEveryKindMakesASoundOfTheSameLength() async throws {
        let seconds = 6.0
        let music = Core.song(seconds, rests: [0...1.2]), noise = Core.hiss(seconds, dB: -46, seed: 11)
        let input = try write(Core.plus(music, noise))
        var cases: [(String, AudioEffects)] = []
        for kind in SoundCleanup.Kind.allCases {
            var effects = AudioEffects()
            effects.clean(SoundCleanup(kind))
            cases.append((kind.rawValue, effects))
        }
        var hall = AudioEffects()
        hall.clean(SoundCleanup(.music, space: 0.6))
        cases.append(("ひびき", hall))
        var deep = AudioEffects()
        deep.clean(SoundCleanup(.music))
        deep.eqLow = 4
        cases.append(("低音も", deep))
        for (name, effects) in cases {
            let start = Date()
            let url = try await AudioEffectsRenderer.processedURL(for: input, effects: effects)
            made.append(url)
            let sound = try read(url)
            let length = Double(sound[0].count) / 48_000
            print("LAB cleaner \(name): \(Date().timeIntervalSince(start)) 秒、長さ \(length)、静かな所 \(Core.level(sound, 0.4, 1.1))(元 \(Core.level(noise, 0.4, 1.1)))、曲 \(Core.level(sound, 1.5, 5))(元 \(Core.level(music, 1.5, 5)))")
            XCTAssertGreaterThan(length, seconds - 0.02, name)
            XCTAssertLessThan(length, seconds + (name == "ひびき" ? 2.7 : 0.5), name)
            if name != SoundCleanup.Kind.voice.rawValue {
                XCTAssertLessThan(Core.level(sound, 0.4, 1.1), Core.level(noise, 0.4, 1.1) - 5, name)
                XCTAssertGreaterThan(Core.level(sound, 1.5, 5), Core.level(music, 1.5, 5) - 3, name)
            }
        }
    }

    /// 消す雑音が無ければ、そう伝えられる
    func testNothingToRemoveIsKnown() async throws {
        let music = Core.song(5, rests: [0...1])
        var effects = AudioEffects()
        effects.clean(SoundCleanup(.music, finish: 0))
        for (sound, expected) in [(music, true), (Core.plus(music, Core.hiss(5, dB: -46, seed: 12)), false)] {
            let input = try write(sound)
            XCTAssertFalse(AudioEffectsRenderer.hadNoNoise(input, effects: effects))
            made.append(try await AudioEffectsRenderer.processedURL(for: input, effects: effects))
            XCTAssertEqual(AudioEffectsRenderer.hadNoNoise(input, effects: effects), expected)
        }
    }

    private static func waitUntilCancelled() -> Bool {
        if Thread.isMainThread { return false }
        let end = Date().addingTimeInterval(20)
        while !Task.isCancelled, Date() < end { Thread.sleep(forTimeInterval: 0.002) }
        return Task.isCancelled
    }

    /// 計算の列で動かしても、途中で止められる。画面の動きは止めない
    func testTheSoundQueueCanBeStopped() async {
        let task = Task { () async -> Bool in
            await withTaskExecutorPreference(SoundQueue.panel) { () async -> Bool in Self.waitUntilCancelled() }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let stopped = await task.value
        XCTAssertTrue(stopped)
    }

    // MARK: 値・保存

    /// 前の版で作った音は、作り直さない(キーが同じ)。前の「スピーチを強調」は、声として見せる
    func testOlderProjectsKeepTheirSound() throws {
        var old = AudioEffects()
        old.noiseReduction = 0.5
        let url = URL(fileURLWithPath: "/tmp/not-there.mov")
        let parts = ["not-there.mov", "0.000", "0.000", "0.000", "0.000", VoicePreset.none.rawValue, "0.500", "v3"]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        XCTAssertEqual(AudioEffectsRenderer.cacheKey(for: url, effects: old), digest.prefix(16).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(old.shownCleanup, SoundCleanup(.voice, noise: 0.5, finish: 0))
        var now = old
        now.clean(SoundCleanup(.voice))
        XCTAssertEqual(now.noiseReduction, 0)
        XCTAssertNotEqual(AudioEffectsRenderer.cacheKey(for: url, effects: now), AudioEffectsRenderer.cacheKey(for: url, effects: old))
        now.clean(nil)
        XCTAssertTrue(now.isIdentity)
        XCTAssertNil(now.shownCleanup)
    }

    func testStrengthsBelongToTheKind() {
        let music = SoundCleanup(.music, noise: 0.7, finish: 0.2, space: 0.4)
        XCTAssertEqual(music.changed(to: .scene), SoundCleanup(.scene, noise: 0.7))
        XCTAssertEqual(music.changed(to: .scene).changed(to: .voice), SoundCleanup(.voice, noise: 0.7, finish: 0.5))
        XCTAssertEqual(SoundCleanup(.scene).plan.finish, 0)
        XCTAssertEqual(SoundCleanup(.voice).plan.noise, 0)
        XCTAssertTrue(SoundCleanup(.voice).voiceShare > 0.7)
        var effects = AudioEffects()
        effects.clean(SoundCleanup(.music, noise: 0, finish: 0))
        XCTAssertTrue(effects.isIdentity)
        effects.clean(SoundCleanup(.music, noise: 0, finish: 0, space: 0.1))
        XCTAssertFalse(effects.isIdentity)
    }

    @MainActor
    func testItIsSavedWithTheProject() throws {
        let url = try write([[Float](repeating: 0.1, count: 48_000)])
        var sound = NarrationClip(url: url, name: "演奏", start: 0, duration: 1)
        sound.effects.clean(SoundCleanup(.music, noise: 0.7, finish: 0.2, space: 0.4))
        var snapshot = EditorProject().snapshot()
        snapshot.narration = [sound, NarrationClip(url: url, name: "なし", start: 1, duration: 1)]
        let opened = try XCTUnwrap(ProjectStore.snapshot(fromProjectFileData: ProjectStore.projectFileData(from: snapshot)))
        XCTAssertEqual(opened.narration.map(\.effects), snapshot.narration.map(\.effects))
    }

    // MARK: 聞き分け

    func testTheKindFollowsWhatIsHeard() {
        typealias Hearing = SoundKindFinder.Hearing
        func heard(_ names: [(String, Double)]) -> Hearing {
            var hearing = Hearing()
            for (name, confidence) in names { SoundKindFinder.add(name, confidence, to: &hearing) }
            return hearing
        }
        let guitar = heard([("music", 0.8), ("acoustic_guitar", 0.9), ("speech", 0.2)])
        let singing = heard([("singing", 0.8), ("speech", 0.7)])
        let talk = heard([("speech", 0.9), ("music", 0.4)])
        let sea = heard([("ocean_waves", 0.8), ("wind", 0.4)])
        let nothing = heard([("silence", 0.9)])
        XCTAssertEqual(nothing, Hearing())
        XCTAssertEqual(SoundKindFinder.choose([guitar, guitar, talk]), .music)
        XCTAssertEqual(SoundKindFinder.choose([singing]), .music)
        XCTAssertEqual(SoundKindFinder.choose([talk, talk, sea]), .voice)
        XCTAssertEqual(SoundKindFinder.choose([sea, sea, talk]), .scene)
        // 演奏の前後が無音でも、演奏
        XCTAssertEqual(SoundKindFinder.choose([nothing, guitar, guitar, nothing, nothing]), .music)
        XCTAssertEqual(SoundKindFinder.choose([nothing]), .scene)
        XCTAssertEqual(SoundKindFinder.choose([]), .scene)
    }

    func testOnlyTheUsedPartIsHeard() {
        XCTAssertEqual(SoundKindFinder.places([(10, 12)]), [11])
        XCTAssertEqual(SoundKindFinder.places([(0, 8)]), [2, 6])
        XCTAssertEqual(SoundKindFinder.places([(100, 105), (0, 5)]), [1, 3, 5, 102, 104])
        XCTAssertEqual(SoundKindFinder.places([]), [])
        XCTAssertEqual(SoundKindFinder.places([(5, 5)]), [])
    }

    // MARK: まとめて

    private func clip(_ name: String, sound: Bool = true) -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: 10, naturalSize: .zero, preferredTransform: .identity,
             hasAudio: sound, thumbnail: nil, name: name)
    }

    func testAllClipsAtOnce() {
        let stage = clip("stage-\(UUID().uuidString)"), talk = clip("talk-\(UUID().uuidString)"), silent = clip("silent", sound: false)
        SoundKindFinder.remember(.music, stage.url)
        SoundKindFinder.remember(.voice, talk.url)
        var clips = [stage, talk, silent]
        clips.cleanSounds(nil)
        XCTAssertEqual(clips.map(\.audio.effects.cleanup), [SoundCleanup(.music), SoundCleanup(.voice), nil])
        // もう一度かけても同じ。「もっと」なら強くなり、いっぱいで止まる
        let once = clips
        clips.cleanSounds(nil)
        XCTAssertEqual(clips.map(\.audio.effects), once.map(\.audio.effects))
        for expected in [0.75, 1, 1] {
            clips.cleanSounds(nil, stronger: true)
            XCTAssertEqual(clips[0].audio.effects.cleanup?.noise, expected)
        }
        // 種類を言われたら、強さはそのままで、全部その種類
        clips.cleanSounds(.voice)
        XCTAssertEqual(clips.map(\.audio.effects.cleanup?.kind), [.voice, .voice, nil])
        XCTAssertEqual(clips[0].audio.effects.cleanup?.noise, 1)
    }

    /// 会話の「雑音を消して」
    @MainActor
    func testAskingInTheConversation() {
        let project = EditorProject()
        project.clips = [clip("walk-\(UUID().uuidString)"), clip("photo", sound: false)]
        let before = project.snapshot()
        let once = AutoEditChat.Touch.clean(.voice).apply(to: before)
        XCTAssertEqual(once.clips[0].audio.effects.cleanup, SoundCleanup(.voice, noise: 0.75))
        XCTAssertNil(once.clips[1].audio.effects.cleanup)
        let twice = AutoEditChat.Touch.clean(nil).apply(to: once)
        XCTAssertEqual(twice.clips[0].audio.effects.cleanup, SoundCleanup(.voice, noise: 1))
        XCTAssertEqual(AutoEditChat.Touch.clean(nil).apply(to: twice), twice)
    }

    func testTheButtonHasAPicture() {
        XCTAssertNotNil(UIImage(systemName: "waveform.path.badge.minus"))
    }
}
