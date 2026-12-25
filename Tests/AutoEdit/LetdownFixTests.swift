import XCTest
import CoreGraphics
@testable import VideoEditor

// =====================================================================
// 「できる」と見せているのに、そうなっていなかった所の直し(1.12.139)の検査。
// 消した音・声の加工・訳の無い行・読めない返事のポイント・読み方・見どころの理由・ビート・色や音量の見立て。
// モザイクは MosaicCarryTests、色合わせは AllColorMatchTests、話の言い直しは SpokenCutTests で確かめる。
// =====================================================================

final class LetdownFixTests: XCTestCase {

    // MARK: 部品

    private func clip(_ name: String, seconds: Double) -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds,
             naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
             hasAudio: true, thumbnail: nil, name: name)
    }

    private func snapshot(_ clips: [Clip], subtitles: [SubtitleCue] = []) -> ProjectSnapshot {
        ProjectSnapshot(clips: clips, subtitles: subtitles, subtitleStyle: SubtitleStyle.starter,
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    /// 映像から分けた音声(from〜 は素材の秒)
    private func linkedSound(_ url: URL, from: Double, length: Double, volume: Float = 1) -> NarrationClip {
        var part = NarrationClip(url: url, name: "音声", start: 0, duration: length)
        part.sourceStart = from
        part.volume = volume
        part.track = 1
        return part
    }

    // MARK: AI カット: 消した音は送らない

    func testMutedSoundIsNotSentToTheAI() {
        var a = clip("a", seconds: 20)
        a.startTime = 2
        a.endTime = 18
        let other = URL(fileURLWithPath: "/tmp/other.mov")
        XCTAssertTrue(AICutPrivacy.keptAudio(of: a, narration: [linkedSound(other, from: 0, length: 20),
                                                                linkedSound(a.url, from: 0, length: 20, volume: 0)]).isEmpty,
                      "別の動画の音声や音量 0 の音声を、このクリップの音とみなした")
        var voice = linkedSound(a.url, from: 3, length: 4)
        voice.track = nil
        XCTAssertTrue(AICutPrivacy.keptAudio(of: a, narration: [voice]).isEmpty)
        // 真ん中を消して残った 2 つ(使う範囲の外は入れない)
        XCTAssertEqual(AICutPrivacy.keptAudio(of: a, narration: [linkedSound(a.url, from: 10, length: 10),
                                                                 linkedSound(a.url, from: 0, length: 6)]),
                       [2...6, 10...18])
        XCTAssertEqual(AICutPrivacy.keptAudio(of: a, narration: [linkedSound(a.url, from: 4, length: 4),
                                                                 linkedSound(a.url, from: 6, length: 5)]),
                       [4...11])

        var muted = a
        muted.isMuted = true
        var all = snapshot([muted])
        let place = CompositionBuilder.timelineLayout(for: all).first
        let silent = AICutPrivacy(clip: muted, placement: place, snapshot: all)
        XCTAssertTrue(silent.dropsAudio)
        XCTAssertTrue(silent.keptAudio.isEmpty, "消した音が送られる")
        all.narration = [linkedSound(a.url, from: 10, length: 2)]
        let partly = AICutPrivacy(clip: muted, placement: place, snapshot: all)
        XCTAssertTrue(partly.dropsAudio)
        XCTAssertEqual(partly.keptAudio, [10...12])
        XCTAssertFalse(AICutPrivacy(clip: a, placement: place, snapshot: snapshot([a])).dropsAudio)
    }

    func testPhotosAreOfferedOnlyWhenTheyCouldWork() {
        XCTAssertTrue(AICutEditor.mayWorkWithStills(AICutError.videoExportFailed))
        XCTAssertTrue(AICutEditor.mayWorkWithStills(AICutError.videoTooLarge))
        XCTAssertTrue(AICutEditor.mayWorkWithStills(ScriptWriterError.requestFailed("通信")))
        XCTAssertFalse(AICutEditor.mayWorkWithStills(AICutError.tooManyClips))
        XCTAssertFalse(AICutEditor.mayWorkWithStills(AICutError.noFrames))
        XCTAssertFalse(AICutEditor.mayWorkWithStills(AICutError.unavailable))
        XCTAssertFalse(AICutEditor.mayWorkWithStills(ScriptWriterError.sessionExpired))
        XCTAssertFalse(AICutEditor.mayWorkWithStills(ScriptWriterError.insufficientPoints))
    }

    // MARK: 書き出し: 声の加工に失敗したら止める

    func testExportStopsWhenAVoiceEffectFails() throws {
        let failed = UnreadableMedia(name: "はなし", affectsAudio: true, isEffectFailure: true)
        let broken = UnreadableMedia(name: "海の動画", affectsAudio: true)
        let message = try XCTUnwrap(ExportManager.unreadableMediaMessage([failed]))
        XCTAssertTrue(message.contains("はなし"))
        XCTAssertNotEqual(message, ExportManager.unreadableMediaMessage([UnreadableMedia(name: "はなし", affectsAudio: true)]),
                          "「読めない素材」と同じ文では、何をすればよいか分からない")
        XCTAssertEqual(ExportManager.unreadableMediaMessage([failed], audioOnly: true), message)
        let both = try XCTUnwrap(ExportManager.unreadableMediaMessage([failed, broken]))
        XCTAssertTrue(both.contains("海の動画"))
        XCTAssertNil(ExportManager.unreadableMediaMessage([]))
    }

    // MARK: AI 翻訳・仕上げ: 途中で切れた返事

    private func reply(_ lines: [Int]) -> String {
        "{\"items\":[" + lines.map { "{\"i\":\($0),\"t\":\"直した文\($0)\"}" }.joined(separator: ",") + "]}"
    }

    func testFinishedLinesOfACutOffReplyAreUsed() throws {
        let raw = "{\"items\":[{\"i\":0,\"t\":\"一行目\"},{\"i\":1,\"t\":\"二行目の \\\"引用\\\" と {かっこ}\"},{\"i\":2,\"t\":\"途中で切"
        XCTAssertEqual(SubtitlePolisher.completeObjects(in: raw).count, 2)
        let lines = try XCTUnwrap(SubtitlePolisher.parseItems(raw))
        XCTAssertEqual(lines, [0: "一行目", 1: "二行目の \"引用\" と {かっこ}"])
        XCTAssertNil(SubtitlePolisher.parseItems("すみません、できませんでした。"))
    }

    private final class Requests: @unchecked Sendable {
        var asked: [[Int]] = []
    }

    /// クラウドの AI には、ポイントが戻ったときだけ、返事に無かった行を頼み直す
    func testLinesAreAskedAgainOnlyWhenPointsCameBack() async {
        let lines = Array(0..<80)

        let kept = Requests()
        let none = await SubtitlePolisher.process(indices: lines, depth: 0, engine: .cloud) { asked in
            kept.asked.append(asked)
            return SubtitlePolisher.Reply(text: "読めない返事", mayAskAgain: false)
        }
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(kept.asked.count, 1, "ポイントが戻っていないのに頼み直した")

        let returned = Requests()
        let first = reply(Array(0..<50)).replacingOccurrences(of: "]}", with: ",{\"i\":50,\"t\":\"とちゅ")
        let rest = reply(Array(50..<80))
        let all = await SubtitlePolisher.process(indices: lines, depth: 0, engine: .cloud) { asked in
            returned.asked.append(asked)
            return returned.asked.count == 1
                ? SubtitlePolisher.Reply(text: first, mayAskAgain: true)
                : SubtitlePolisher.Reply(text: rest, mayAskAgain: false)
        }
        XCTAssertEqual(all.count, 80)
        XCTAssertEqual(returned.asked, [lines, Array(50..<80)], "もう読めた行まで頼み直した")

        let offline = Requests()
        let nothing = await SubtitlePolisher.process(indices: lines, depth: 0, engine: .cloud) { asked in
            offline.asked.append(asked)
            return nil
        }
        XCTAssertTrue(nothing.isEmpty)
        XCTAssertEqual(offline.asked.count, 1)

        // 端末の中の AI(無料)は、半分に割って試す
        let local = Requests()
        _ = await SubtitlePolisher.process(indices: Array(0..<16), depth: 0, engine: .onDevice) { asked in
            local.asked.append(asked)
            return nil
        }
        XCTAssertGreaterThan(local.asked.count, 1)
    }

    func testBlankTranslationIsNotCounted() {
        XCTAssertTrue(SubtitleTranslationGrouping.isBlank(nil))
        XCTAssertTrue(SubtitleTranslationGrouping.isBlank(" \n"))
        XCTAssertFalse(SubtitleTranslationGrouping.isBlank("Hello"))
    }

    // MARK: 字幕: 間の前の言葉

    func testWordsBeforeAPauseAreKept() {
        func word(_ text: String, _ start: Double, _ duration: Double = 0.4) -> TranscriptionWord {
            TranscriptionWord(text: text, start: start, duration: duration)
        }
        // 区切りごとに、その区切りの言葉だけが届く
        let joined = RecognizedPhrases()
        joined.add([word("こんにちは", 0.5)])
        joined.add([word("今日は", 3.0), word("いい天気", 3.5)])
        XCTAssertEqual(joined.words.map { $0.text }, ["こんにちは", "今日は", "いい天気"])
        XCTAssertTrue(joined.isSure)
        // 最後にはじめからの全部が届いても、2 回にならない
        joined.add([word("こんにちは", 0.5), word("今日は", 3.0), word("いい天気", 3.5), word("ですね", 4.0)])
        XCTAssertEqual(joined.words.map { $0.text }, ["こんにちは", "今日は", "いい天気", "ですね"])
        XCTAssertTrue(joined.isSure)

        // 区切りごとに時刻が 0 から数え直されるとき: 話し始めの時刻が分かれば、そこへ置く
        let restarted = RecognizedPhrases()
        restarted.add([word("こんにちは", 0.2)])
        restarted.add([word("今日は", 0.1), word("いい天気", 0.6)], speechStart: 4)
        XCTAssertEqual(restarted.words.map { $0.text }, ["こんにちは", "今日は", "いい天気"])
        XCTAssertEqual(restarted.words[1].start, 4, accuracy: 0.001)
        XCTAssertEqual(restarted.words[2].start, 4.5, accuracy: 0.001)
        XCTAssertFalse(restarted.isSure, "直した時刻で声を切ってはいけない")
        XCTAssertTrue(restarted.isWhole, "言葉は全部ある")

        // 分からなければ、まちがった所で切らないように使わない
        let broken = RecognizedPhrases()
        broken.add([word("こんにちは", 0.2)])
        broken.add([word("今日は", 0.1)])
        XCTAssertTrue(broken.words.isEmpty)
        XCTAssertFalse(broken.isSure)

        // 同じ言い出しで 2 回話しても、1 回目の言葉は消えない(前は 2 文字が同じだと入れ替えていた)
        let twice = RecognizedPhrases()
        twice.add([word("今日は", 0.2), word("駅前の", 0.8), word("お店に", 1.4), word("行きます", 2.0)])
        twice.add([word("今日は", 0.1), word("雨", 0.6)], speechStart: 5)
        XCTAssertEqual(twice.words.map { $0.text }, ["今日は", "駅前の", "お店に", "行きます", "今日は", "雨"])
        XCTAssertFalse(twice.isSure)
        // 最後の区切りがもう一度届いても、2 回にならず、前の言葉も消えない
        twice.add([word("今日は", 0.1), word("雨です", 0.6)], speechStart: 5)
        XCTAssertEqual(twice.words.map { $0.text }, ["今日は", "駅前の", "お店に", "行きます", "今日は", "雨です"])
        // 話し始めの時刻が分からなければ、どちらか決められないので使わない
        let unknown = RecognizedPhrases()
        unknown.add([word("今日は", 0.2), word("駅前の", 0.8), word("お店に", 1.4), word("行きます", 2.0)])
        unknown.add([word("今日は", 0.1), word("雨", 0.6)])
        XCTAssertTrue(unknown.words.isEmpty)
        XCTAssertFalse(unknown.isSure)
        // 数え直した時刻が、前の言い出しより少し後ろから始まっていても、前の言葉は消えない
        let late = RecognizedPhrases()
        late.add([word("こんにちは", 0.1), word("みなさん", 2.0)])
        late.add([word("今日は", 0.9)], speechStart: 4)
        XCTAssertEqual(late.words.map { $0.text }, ["こんにちは", "みなさん", "今日は"])
    }

    /// 途中のエラーで止まったのに、そこまでの言葉を「全部読めた」ことにしない
    func testReadingThatStopsHalfwayIsNotComplete() {
        func error(_ domain: String, _ code: Int) -> NSError {
            NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "x"])
        }
        let silence = error("kAFAssistantErrorDomain", 1110)
        let again = error("kAFAssistantErrorDomain", 203)
        let stopped = error("kAFAssistantErrorDomain", 1101)
        XCTAssertEqual(TranscriptionService.ending(for: silence, hasWords: true), .complete)
        XCTAssertEqual(TranscriptionService.ending(for: silence, hasWords: false), .complete)
        XCTAssertEqual(TranscriptionService.ending(for: again, hasWords: true), .incomplete)
        XCTAssertEqual(TranscriptionService.ending(for: again, hasWords: false), .complete)
        XCTAssertEqual(TranscriptionService.ending(for: stopped, hasWords: true), .failed)
        XCTAssertEqual(TranscriptionService.ending(for: stopped, hasWords: false), .failed)

        let read = RecognizedPhrases()
        read.add([TranscriptionWord(text: "こんにちは", start: 0.5, duration: 0.4, confidence: nil)])
        XCTAssertTrue(read.isSure)
        XCTAssertTrue(read.isWhole)
        read.markIncomplete()
        XCTAssertTrue(read.isWhole, "最後まで読んだ結果は覚えてよい")
        read.markIncomplete(stoppedEarly: true)
        XCTAssertFalse(read.isWhole)
        XCTAssertFalse(read.isSure, "途中までの言葉を、全部として覚えてしまう")
        XCTAssertEqual(read.words.count, 1)
    }

    // MARK: 吹き替え: 訳の無い行

    @MainActor
    func testUntranslatedLineKeepsTheOriginalVoice() throws {
        let cues = [SubtitleCue(start: 1, end: 4, text: "一"), SubtitleCue(start: 5, end: 8, text: "二"),
                    SubtitleCue(start: 10, end: 13, text: "三")]
        let missing: Set<UUID> = [cues[1].id]
        let ranges = DubbingRenderer.keptVoiceRanges(skipped: missing, cues: cues)
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(ranges.first?.start ?? 0, 4.85, accuracy: 0.001)
        XCTAssertEqual(ranges.first?.end ?? 0, 8.25, accuracy: 0.001)
        XCTAssertTrue(DubbingRenderer.keptVoiceRanges(skipped: [], cues: cues).isEmpty)

        let voice = NarrationClip(url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString)_vmdub.m4a"), name: "吹き替え",
                                  start: 1, duration: 3)
        @MainActor func dub(_ clip: Clip, _ mode: DubbingOriginalAudio, skipped: Set<UUID>) -> (project: EditorProject, lowered: Int) {
            let project = EditorProject()
            project.restore(snapshot([clip], subtitles: cues))
            let result = DubbingRenderer.apply(clips: [voice], translations: [:], originalAudio: mode, showTranslation: false,
                                               to: project, skipped: skipped)
            return (project, result.lowered)
        }

        // 消す: 訳の無い行の間だけ、元の声が元の大きさで残る
        let muted = dub(clip("a", seconds: 20), .mute, skipped: missing)
        XCTAssertTrue(muted.project.clips[0].isMuted)
        XCTAssertEqual(muted.lowered, 0)
        let kept = muted.project.narration.filter { $0.track != nil }
        XCTAssertEqual(kept.count, 1, "訳の無い行の声が消えた")
        let part = try XCTUnwrap(kept.first)
        XCTAssertEqual(part.start, 4.85, accuracy: 0.001)
        XCTAssertEqual(part.end, 8.25, accuracy: 0.001)
        XCTAssertEqual(part.sourceStart, 4.85, accuracy: 0.001)
        XCTAssertEqual(part.effectiveVolume, 1, accuracy: 0.001)

        // 小さく: 残った小さい音と合わせて、元の大きさになる
        let lowered = dub(clip("a", seconds: 20), .lower, skipped: missing)
        XCTAssertFalse(lowered.project.clips[0].isMuted)
        let low = lowered.project.clips[0].audio.volume
        XCTAssertEqual(low, DubbingRenderer.loweredVolume, accuracy: 0.001)
        let added = try XCTUnwrap(lowered.project.narration.first { $0.track != nil })
        XCTAssertEqual(added.effectiveVolume + low, 1, accuracy: 0.001)

        // 速さを変えたクリップは声だけを分けられないので、消さずに小さくして残す
        var fast = clip("a", seconds: 40)
        fast.speed = 2
        let sped = dub(fast, .mute, skipped: missing)
        XCTAssertFalse(sped.project.clips[0].isMuted)
        XCTAssertEqual(sped.project.clips[0].audio.volume, DubbingRenderer.loweredVolume, accuracy: 0.001)
        XCTAssertEqual(sped.lowered, 1)

        // 全部に訳があれば、今までどおり消すだけ
        let full = dub(clip("a", seconds: 20), .mute, skipped: [])
        XCTAssertTrue(full.project.clips[0].isMuted)
        XCTAssertTrue(full.project.narration.allSatisfy { $0.track == nil })
    }

    // MARK: 読み方の登録

    func testRegisteredReadingMakesANewVoice() {
        let empty = ReadingDictionary.Table([])
        let table = ReadingDictionary.Table([ReadingEntry(word: "家系", reading: "いえけい"),
                                             ReadingEntry(word: "家系ラーメン", reading: "いえけいらーめん"),
                                             ReadingEntry(word: "空", reading: "")])
        XCTAssertEqual(table.apply(to: "家系ラーメンと家系の空"), "いえけいらーめんといえけいの空")
        XCTAssertEqual(empty.apply(to: "家系"), "家系")
        func key(_ text: String, _ readings: ReadingDictionary.Table) -> String {
            TTSResumeCache.key(choice: .device(nil), text: text, rate: 0.5, pitch: 1, readings: readings)
        }
        XCTAssertNotEqual(key("家系に行く", empty), key("家系に行く", table), "読み方を登録しても、前の声が使い回される")
        XCTAssertEqual(key("海に行く", empty), key("海に行く", table))
    }

    // MARK: 背景を消す・編集チェックのポイント

    func testBackgroundCheckLooksAcrossTheClip() {
        let times = BackgroundRemovalCheck.times(from: 10, to: 20, first: 12.3)
        XCTAssertEqual(times.first, 12.3)
        XCTAssertTrue(times.allSatisfy { $0 >= 10 && $0 < 20 })
        XCTAssertLessThan(times.min() ?? 99, 11.5)
        XCTAssertGreaterThan(times.max() ?? 0, 18.5)
        XCTAssertEqual(BackgroundRemovalCheck.times(from: 10, to: 20, first: 30).first ?? 0, 15, accuracy: 0.001)
        XCTAssertFalse(BackgroundRemovalCheck.changesPicture(shareKept: 0), "何も残らないなら、切り抜けていない")
        XCTAssertFalse(BackgroundRemovalCheck.changesPicture(shareKept: 1), "全部残るなら、背景は消えていない")
        XCTAssertTrue(BackgroundRemovalCheck.changesPicture(shareKept: 0.02))
        XCTAssertTrue(BackgroundRemovalCheck.changesPicture(shareKept: 0.7))
    }

    func testEditCheckKnowsWhatItCanCheck() throws {
        XCTAssertFalse(PacingAnalyzer.canCheck(snapshot([])))
        XCTAssertFalse(PacingAnalyzer.canCheck(snapshot([clip("a", seconds: 0.9)])))
        XCTAssertTrue(PacingAnalyzer.canCheck(snapshot([clip("a", seconds: 3)])))

        // 「音量をそろえる」・クリップの音量のあとの大きさで比べる
        var a = clip("a", seconds: 3)
        XCTAssertEqual(try XCTUnwrap(PacingAnalyzer.playedLoudness(-20, of: a)), -20, accuracy: 0.01)
        a.audio.gain = 2
        XCTAssertEqual(try XCTUnwrap(PacingAnalyzer.playedLoudness(-20, of: a)), -13.98, accuracy: 0.01)
        a.audio.gain = 100
        XCTAssertEqual(try XCTUnwrap(PacingAnalyzer.playedLoudness(-20, of: a)), -7.96, accuracy: 0.01, "書き出しの上限より大きく数えた")
        a.audio.volume = 0
        XCTAssertNil(PacingAnalyzer.playedLoudness(-20, of: a))

        // 効果音・曲は話し声に数えない
        let file = URL(fileURLWithPath: "/tmp/voice.m4a")
        var item = NarrationClip(url: file, name: "n", start: 0, duration: 1)
        XCTAssertEqual(PacingAnalyzer.soundKind(of: item), .voice)
        item.soundRecipeID = "pop"
        XCTAssertEqual(PacingAnalyzer.soundKind(of: item), .effect)
        item.isMusic = true
        XCTAssertEqual(PacingAnalyzer.soundKind(of: item), .music)
    }

    // MARK: 見どころの理由

    func testQuietSceneIsNotCalledLoud() {
        let none = HighlightAnalyzer.noReason
        XCTAssertEqual(HighlightAnalyzer.leadingReason([0, 0, 0, 0, 0], isLoud: false), none)
        XCTAssertEqual(HighlightAnalyzer.leadingReason([0.4, 0.1, 0, 0, 0], isLoud: false), 1)
        XCTAssertEqual(HighlightAnalyzer.leadingReason([0.4, 0.1, 0, 0, 0], isLoud: true), 0)
        XCTAssertEqual(HighlightAnalyzer.leadingReason([0, 0, 0.3, 0.5, 0], isLoud: false), 3)
        XCTAssertEqual(HighlightAnalyzer.majority([]), none)
        XCTAssertEqual(HighlightAnalyzer.majority([none, none, none, none, 2]), none)
        XCTAssertEqual(HighlightAnalyzer.majority([none, none, 2, 2]), 2)

        var a = clip("a", seconds: 10)
        XCTAssertTrue(HighlightAnalyzer.isHeard(a, in: snapshot([a])))
        var quiet = snapshot([a])
        quiet.audio.originalVolume = 0
        XCTAssertFalse(HighlightAnalyzer.isHeard(a, in: quiet))
        a.isMuted = true
        var all = snapshot([a])
        XCTAssertFalse(HighlightAnalyzer.isHeard(a, in: all))
        all.narration = [linkedSound(a.url, from: 0, length: 10)]
        XCTAssertTrue(HighlightAnalyzer.isHeard(a, in: all), "リンクを解除しただけの音は聞こえている")
    }

    func testMutedClipIsNotPickedForItsSound() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        var muted = try await AutoEditHarness.loadInput(urls: [urls[0]], bgmURL: nil).snapshot
        muted.clips[0].isMuted = true
        var settings = AutoEditSettings()
        settings.style = .short
        settings.targetDuration = 10
        let found = try await HighlightAnalyzer.analyze(snapshot: muted, settings: settings, progress: nil)
        XCTAssertFalse(found.isEmpty)
        let loud = String(localized: "音が盛り上がる場面")
        XCTAssertFalse(found.contains { $0.reason == loud }, "音を消したクリップに「\(loud)」と付いた")
    }

    // MARK: ビート

    /// AI カットは、AI が選んだ所の外を映さずに、終わりを少し早めてビートに合わせる
    func testAICutFollowsTheBeatOnlyByEndingEarlier() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let music = try await FootageLibrary.shared.musicFile()
        let input = try await AutoEditHarness.loadInput(urls: [urls[4], urls[5]], bgmURL: music)
        let clips = input.snapshot.clips
        let shots = [AutoEditShotHint(clipID: clips[0].id, start: 1, end: 4.3),
                     AutoEditShotHint(clipID: clips[1].id, start: 2, end: 6.8),
                     AutoEditShotHint(clipID: clips[0].id, start: 10, end: 13.7),
                     AutoEditShotHint(clipID: clips[1].id, start: 15, end: 19.4)]
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.addTitleCard = false
        settings.addTransitions = false
        settings.targetDuration = shots.reduce(0) { $0 + $1.end - $1.start }
        settings.planHints = AutoEditPlanHints(shots: shots, exclusiveShots: true)
        settings.useBGMBeats = false
        let plain = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: [], progress: nil)
        settings.useBGMBeats = true
        var found: Bool?
        let timed = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: [],
                                               foundBeats: { found = $0 }, progress: nil)
        XCTAssertEqual(found, true, "曲のビートを読み取れなかった")
        XCTAssertEqual(plain.clips.count, timed.clips.count)
        var moved = 0
        for (before, after) in zip(plain.clips, timed.clips) {
            XCTAssertEqual(before.url, after.url)
            XCTAssertEqual(before.startTime, after.startTime, accuracy: 0.001)
            XCTAssertLessThanOrEqual(after.endTime, before.endTime + 0.001, "AI が選んでいない所が映る")
            XCTAssertGreaterThanOrEqual(after.endTime, before.endTime - 0.51 * max(1, before.speed))
            if before.endTime - after.endTime > 0.001 { moved += 1 }
        }
        XCTAssertGreaterThan(moved, 0, "ビートに合わせていない")
    }

    /// クリップ 1 つだけを作るときは、そのクリップの所で鳴っている曲の拍に合わせる(曲の頭の拍ではなく)
    func testBeatsAreCountedFromWhereTheSongPlays() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let music = try await FootageLibrary.shared.musicFile()
        let input = try await AutoEditHarness.loadInput(urls: [urls[5]], bgmURL: music)
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.targetDuration = 14
        settings.useBGMBeats = true
        settings = settings.forClipCut(hasBGM: true)
        let highlights = try await HighlightAnalyzer.analyze(snapshot: input.snapshot, settings: settings, progress: nil)
        func edges(songStart: Double) async throws -> [Double] {
            let built = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: highlights,
                                                   songStart: songStart, progress: nil)
            return CompositionBuilder.timelineLayout(for: built).dropLast().map { $0.end }
        }
        /// 合成した曲の拍は 0.5 秒ごと。切れ目と、いちばん近い拍のずれの平均
        func gap(_ edges: [Double], songStart: Double) -> Double {
            let gaps = edges.map { edge -> Double in
                let beats = (edge - songStart) / 0.5
                return abs(beats - beats.rounded()) * 0.5
            }
            return gaps.reduce(0, +) / Double(max(1, gaps.count))
        }
        let late = try await edges(songStart: -7.25)
        XCTAssertGreaterThan(late.count, 0, "切れ目が無いので確かめられない")
        print("beat edges: \(late.map { String(format: "%.2f", $0) }) gap \(gap(late, songStart: -7.25)) / head \(gap(late, songStart: 0))")
        XCTAssertLessThan(gap(late, songStart: -7.25), gap(late, songStart: 0), "曲の頭の拍に合わせている")
    }

    // MARK: テンプレート: 字幕が無いときの言いよどみ

    @MainActor
    func testTemplateCutsSpokenFillersWithoutCaptions() throws {
        let a = clip("a", seconds: 20)
        let filler = SpokenTidy.Drop(before: 4, start: 5, end: 5.6, after: 6.5, kind: .filler)
        let retake = SpokenTidy.Drop(before: 10, start: 10.6, end: 13, after: 13.8, kind: .retake)
        var options = TalkCleanupOptions(cutNonSpeech: true, cutRetakes: true, cutLookups: false)
        let spoken = [a.id: [filler, retake]]
        let plan = TalkCleanup.spokenPlan(snapshot: snapshot([a]), options: options, spoken: spoken)
        XCTAssertEqual(plan.cuts.map { $0.reason }, [.thinking, .retake])
        XCTAssertTrue(plan.cuts.allSatisfy { $0.spoken })
        let first = try XCTUnwrap(plan.cuts.first)
        XCTAssertGreaterThan(first.start, 4)
        XCTAssertLessThanOrEqual(first.start, 5)
        XCTAssertGreaterThanOrEqual(first.end, 5.6)
        XCTAssertLessThan(first.end, 6.5)

        let project = EditorProject()
        project.restore(snapshot([a]))
        TalkCleanup.apply(plan, to: project)
        for piece in project.clips {
            for drop in [filler, retake] {
                XCTAssertLessThanOrEqual(min(piece.endTime, drop.end) - max(piece.startTime, drop.start), 0.02, "言葉の切れ端が残った")
            }
        }

        // 言いよどみカットを使わないとき・音を消したクリップでは切らない
        options.cutFillers = false
        XCTAssertEqual(TalkCleanup.spokenPlan(snapshot: snapshot([a]), options: options, spoken: spoken).cuts.map { $0.reason }, [.retake])
        var muted = a
        muted.isMuted = true
        XCTAssertTrue(TalkCleanup.spokenPlan(snapshot: snapshot([muted]), options: TalkCleanupOptions(), spoken: spoken).isEmpty)
    }
}
