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

    /// 1 秒の点の数(アプリで直した音は、元と違うことがある)
    private func frameRate(_ url: URL) throws -> Double { try AVAudioFile(forReading: url).processingFormat.sampleRate }

    /// はっきり聞こえる音が始まる所(秒)
    private func onset(_ sound: [[Float]], _ rate: Double) -> Double? { sound[0].firstIndex { abs($0) > 0.05 }.map { Double($0) / rate } }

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
        let begins = try XCTUnwrap(onset(music, 48_000))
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
            let sound = try read(url), rate = try frameRate(url)
            let length = Double(sound[0].count) / rate
            print("LAB cleaner \(name): \(Date().timeIntervalSince(start)) 秒、長さ \(length)、静かな所 \(Core.level(sound, 0.4, 1.1, rate: rate))(元 \(Core.level(noise, 0.4, 1.1)))、曲 \(Core.level(sound, 1.5, 5, rate: rate))(元 \(Core.level(music, 1.5, 5)))")
            XCTAssertGreaterThan(length, seconds - 0.02, name)
            XCTAssertLessThan(length, seconds + (name == "ひびき" ? 2.7 : 0.5), name)
            if name != SoundCleanup.Kind.voice.rawValue {
                XCTAssertLessThan(Core.level(sound, 0.4, 1.1, rate: rate), Core.level(noise, 0.4, 1.1) - 5, name)
                XCTAssertGreaterThan(Core.level(sound, 1.5, 5, rate: rate), Core.level(music, 1.5, 5) - 3, name)
                // 映像とずれない
                XCTAssertEqual(try XCTUnwrap(onset(sound, rate)), begins, accuracy: 0.01, name)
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

    /// 長い素材の一部だけを直したときも、伝えられる
    func testNothingToRemoveIsKnownForAPart() async throws {
        let input = try write(Core.song(6, rests: [0...1]))
        let effects = clean(.scene)
        made.append(try await FXPlan.$span.withValue(0..<4) {
            try await AudioEffectsRenderer.processedURL(for: input, effects: effects)
        })
        XCTAssertTrue(AudioEffectsRenderer.hadNoNoise(input, effects: effects))
    }

    // MARK: 計算を始める・止める

    @MainActor
    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private func clean(_ kind: SoundCleanup.Kind, noise: Double = 0.5) -> AudioEffects {
        var effects = AudioEffects()
        effects.clean(SoundCleanup(kind, noise: noise))
        return effects
    }

    /// 作品で使わなくなった計算は、すぐ止まる。また使えば、始めからやり直す。書き出しが待っている計算は止めない
    @MainActor
    func testACalculationNobodyUsesIsStopped() async throws {
        let tone = (0..<(48_000 * 40)).map { i -> Float in Float(0.1 * sin(Double(i) * 0.05)) }
        let long = try write([tone]), short = try write([Array(tone[..<(48_000 * 4)])])
        let effects = clean(.voice)
        let project = EditorProject()
        var sound = NarrationClip(url: long, name: "話", start: 0, duration: 40)
        sound.effects = effects
        project.narration = [sound]
        let used = project.snapshot(), empty = EditorProject().snapshot()
        let isRunning = { SoundProgress.shared.isRunning(long, effects) }

        for _ in 0..<2 {
            AudioEffectsRenderer.prepareInBackground(long, effects: effects)
            let started = await wait(5, until: isRunning)
            XCTAssertTrue(started)
            try await Task.sleep(for: .milliseconds(200))
            AudioEffectsRenderer.stopUnused(by: used)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertTrue(isRunning(), "使っている計算は続ける")
            let asked = Date()
            AudioEffectsRenderer.stopUnused(by: empty)
            let stopped = await wait(10, until: { !isRunning() })
            print("LAB stop \(Date().timeIntervalSince(asked)) 秒")
            XCTAssertTrue(stopped)
            XCTAssertNil(AudioEffectsRenderer.cachedProcessedURL(for: long, effects: effects))
        }

        async let waited = AudioEffectsRenderer.processedURL(for: short, effects: effects)
        try await Task.sleep(for: .milliseconds(100))
        AudioEffectsRenderer.stopUnused(by: empty)
        let url = try await waited
        made.append(url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// 決めてすぐ「元に戻す」: 計算を始めない。また選べば始まる
    @MainActor
    func testAChoiceTakenBackAtOnceIsNotCalculated() async throws {
        let tone = (0..<(48_000 * 4)).map { i -> Float in Float(0.1 * sin(Double(i) * 0.05)) }
        let file = try write([tone]), other = try write([tone])
        let effects = clean(.scene)
        let project = EditorProject()
        var sound = NarrationClip(url: file, name: "話", start: 0, duration: 4)
        sound.effects = effects
        project.narration = [sound]
        let used = project.snapshot(), empty = EditorProject().snapshot()
        AudioEffectsRenderer.prepareFirst(file, effects: effects, in: used)
        AudioEffectsRenderer.prepareInBackground(other, effects: effects)
        AudioEffectsRenderer.stopUnused(by: empty)
        try await Task.sleep(for: .seconds(3))
        for url in [file, other] {
            XCTAssertNil(AudioEffectsRenderer.cachedProcessedURL(for: url, effects: effects))
            XCTAssertFalse(SoundProgress.shared.isRunning(url, effects))
        }
        AudioEffectsRenderer.prepareFirst(file, effects: effects, in: used)
        AudioEffectsRenderer.stopUnused(by: used)
        let isReady = await wait(20, until: { AudioEffectsRenderer.cachedProcessedURL(for: file, effects: effects) != nil })
        XCTAssertTrue(isReady)
        if let ready = AudioEffectsRenderer.cachedProcessedURL(for: file, effects: effects) { made.append(ready) }
    }

    /// 書き出しをやめたら、待っていた計算も止まる。ほかに待っている人がいれば、続ける
    func testGivingUpStopsTheCalculation() async throws {
        let tone = (0..<(48_000 * 40)).map { i -> Float in Float(0.1 * sin(Double(i) * 0.05)) }
        let long = try write([tone]), effects = clean(.voice)
        func waiting() -> Task<URL, Error> { Task { try await AudioEffectsRenderer.processedURL(for: long, effects: effects) } }
        let alone = waiting()
        try await Task.sleep(for: .milliseconds(200))
        alone.cancel()
        let asked = Date()
        let ended = await alone.result
        print("LAB give up \(Date().timeIntervalSince(asked)) 秒")
        if case .success = ended { XCTFail("止まっていない") }
        XCTAssertNil(AudioEffectsRenderer.cachedProcessedURL(for: long, effects: effects))

        let first = waiting(), second = waiting()
        try await Task.sleep(for: .milliseconds(200))
        first.cancel()
        let url = try await second.value
        made.append(url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        _ = await first.result
    }

    /// 作れなかったら 1 回だけ知らせて、くり返さない。選び直したら、もう一度試す
    @MainActor
    func testAFailureIsToldOnce() async {
        let missing = URL(fileURLWithPath: "/tmp/not-there-\(UUID().uuidString).m4a")
        let effects = clean(.scene)
        func told() -> XCTestExpectation {
            expectation(forNotification: .audioEffectsDidFail, object: nil) { $0.userInfo?["url"] as? URL == missing }
        }
        let first = told()
        AudioEffectsRenderer.prepareInBackground(missing, effects: effects)
        await fulfillment(of: [first], timeout: 20)
        let repeated = told()
        repeated.isInverted = true
        AudioEffectsRenderer.prepareInBackground(missing, effects: effects)
        await fulfillment(of: [repeated], timeout: 0.5)
        let again = told()
        AudioEffectsRenderer.prepareFirst(missing, effects: effects, in: EditorProject().snapshot())
        await fulfillment(of: [again], timeout: 20)
    }

    /// 新しい音ができるまで、いまの音を続ける(元の音に戻って、効果が消えたように聞こえないように)
    func testTheSoundStaysUntilTheNewOneIsReady() throws {
        let source = URL(fileURLWithPath: "/tmp/show.mov")
        let file = try write([[Float](repeating: 0, count: 4_800)])
        let strong = clean(.music, noise: 0.8), item = UUID()
        let now = FXPlan.Key(url: source, fx: clean(.music, noise: 0.3)), next = FXPlan.Key(url: source, fx: strong)
        func heard(_ url: URL?, _ range: Range<Double>?, _ use: FXPlan.Key) -> FXPlan.File? {
            AudioEffectsRenderer.heard((url: url, range: range), use, by: item)
        }
        XCTAssertNil(heard(nil, 90..<330, now))
        XCTAssertEqual(heard(file, 90..<330, now)?.start, 90)
        let kept = heard(nil, 120..<300, next)
        XCTAssertEqual(kept?.url, file)
        XCTAssertEqual(kept?.start, 90)
        // いまの音に入っていない所を使う・別の素材に替えた・効果を外した: 元の音
        XCTAssertNil(heard(nil, 60..<300, next))
        _ = heard(file, 90..<330, now)
        XCTAssertNil(heard(nil, nil, next))
        _ = heard(file, nil, now)
        XCTAssertEqual(heard(nil, 60..<300, next)?.start, 0)
        XCTAssertNil(heard(nil, nil, FXPlan.Key(url: URL(fileURLWithPath: "/tmp/other.mov"), fx: strong)))
        _ = heard(file, nil, now)
        AudioEffectsRenderer.heardOriginal(by: item)
        XCTAssertNil(heard(nil, nil, next))
    }

    /// 「比較」の元の音は、逆再生のクリップでも同じ所から鳴る
    func testComparingAReversedClip() {
        var back = clip("back")
        back.startTime = 2
        back.endTime = 6
        XCTAssertEqual(FXPlan.original(back, at: 3).from, 3)
        XCTAssertEqual(FXPlan.original(back, at: 3).to, 6)
        back.isReversed = true
        back.reversedURL = URL(fileURLWithPath: "/tmp/back-reversed.mov")
        // 10 秒の素材を、終わりから並べたファイル: 6 秒の所は 4、2 秒の所は 8
        XCTAssertEqual(FXPlan.original(back, at: 2).from, 4)
        XCTAssertEqual(FXPlan.original(back, at: 5).from, 7)
        XCTAssertEqual(FXPlan.original(back, at: 2).to, 8)
        back.reversedRange = 1...7
        XCTAssertEqual(FXPlan.original(back, at: 2).from, 1)
        XCTAssertEqual(FXPlan.original(back, at: 2).to, 5)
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
        // 本物の録音で測った値: 拍手・雷・猫は、少し音楽に似て聞こえても「まわりの音」。鼓・寺の鐘・オルゴールは「歌・演奏」
        func kind(_ places: [(music: Double, scene: Double)]) -> SoundCleanup.Kind {
            SoundKindFinder.choose(places.map { Hearing(speech: 0, music: $0.music, scene: $0.scene) })
        }
        XCTAssertEqual(kind([(0.68, 0.98), (0.39, 0.98)]), .scene)
        XCTAssertEqual(kind([(0.61, 0.99), (0.34, 0.99)]), .scene)
        XCTAssertEqual(kind([(0.54, 1)]), .scene)
        XCTAssertEqual(kind([(0.63, 0.58)]), .music)
        XCTAssertEqual(kind([(0.71, 0.35), (0.36, 0.23)]), .music)
        XCTAssertEqual(kind([(0.97, 0.87), (0.95, 0.71)]), .music)
        XCTAssertEqual(SoundKindFinder.choose([]), .scene)
    }

    /// 3 秒より短い音も、聞き分けられる
    func testShortSoundsAreHeard() async throws {
        let sound = (0..<(48_000 * 6)).map { i -> Float in
            let t = Double(i) / 48_000
            let fade = exp(-2 * t.truncatingRemainder(dividingBy: 0.5))
            var sum = 0.0
            for tone in [262.0, 330.0, 392.0] { sum += sin(2 * Double.pi * tone * t) }
            return Float(0.15 * sum * fade)
        }
        let long = try write([sound]), short = try write([Array(sound[..<(48_000 * 2)])])
        let expected = await SoundKindFinder.find(url: long, ranges: [(0, 6)])
        let kind = await SoundKindFinder.find(url: short, ranges: [(0, 2)])
        print("LAB kind long \(expected) short \(kind)")
        try XCTSkipIf(expected != .music, "聞き分けが動かない環境")
        XCTAssertEqual(kind, .music)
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
