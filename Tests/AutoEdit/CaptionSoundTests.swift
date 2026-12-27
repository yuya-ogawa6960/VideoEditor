import AVFoundation
import CoreImage
import CoreText
import UIKit
import XCTest
@testable import VideoEditor

/// 字幕・テロップが出るときの音(泡の音)と、「ぷっくり」のデザイン
final class CaptionSoundTests: XCTestCase {
    private let base = URL(fileURLWithPath: "/tmp/sound")
    private func fake(_ kind: CaptionSound.Kind) -> URL? { base.appendingPathComponent("\(kind.rawValue).m4a") }

    private func cue(_ text: String, _ start: Double, _ end: Double) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    private func style(_ kind: CaptionSound.Kind?, template: CaptionTemplate = .plain) -> SubtitleStyle {
        var value = SubtitleStyle()
        value.template = template
        value.sound = kind.map { CaptionSound(kind: $0) }
        return value
    }

    private func clips(_ cues: [SubtitleCue], _ style: SubtitleStyle, texts: [TextClip] = [], total: Double = 60) -> [NarrationClip] {
        CaptionSound.clips(subtitles: cues, style: style, texts: texts, total: total, urlFor: fake)
    }

    // MARK: 1 文字ずつ

    func testLettersAppearEveryTenthOfASecond() {
        let start = CaptionSound.visibleLetters(count: 6, elapsed: 0, duration: 3)
        XCTAssertEqual(start.visible, 1)
        XCTAssertEqual(start.fresh, 1)
        XCTAssertEqual(CaptionSound.visibleLetters(count: 6, elapsed: 0.25, duration: 3).visible, 3)
        let done = CaptionSound.visibleLetters(count: 6, elapsed: 0.61, duration: 3)
        XCTAssertEqual(done.visible, 6)
        XCTAssertEqual(done.fresh, 0)
        XCTAssertEqual(CaptionSound.visibleLetters(count: 6, elapsed: -0.1, duration: 3).visible, 0)
    }

    /// 長い字幕でも、字幕の長さの 6 割までに全部の文字が出て、音の数は音のファイルに入っている数を超えない
    func testLongCaptionFinishesInTimeToRead() {
        for (count, duration) in [(20, 1.0), (45, 2.0), (120, 3.0), (300, 10.0), (3, 0.1), (1, 0.02)] {
            let steps = CaptionSound.letterSteps(count: count, duration: duration)
            XCTAssertGreaterThan(steps, 0)
            XCTAssertLessThanOrEqual(steps, CaptionSound.letterSoundCount)
            if steps > 1 { XCTAssertLessThanOrEqual(Double(steps) * CaptionSound.letterStep, duration * 0.6 + 0.001) }
            let end = CaptionSound.visibleLetters(count: count, elapsed: Double(steps) * CaptionSound.letterStep + 0.001, duration: duration)
            XCTAssertEqual(end.visible, count, "\(count) 文字・\(duration) 秒")
        }
        XCTAssertEqual(CaptionSound.letterSteps(count: 0, duration: 3), 0)
    }

    func testSpacesAreNotCountedAsLetters() {
        XCTAssertEqual(CaptionSound.letterCount("a b\nc"), 3)
        XCTAssertEqual(CaptionSound.prefixLength(of: "a b\nc", letters: 2), 3)
        XCTAssertEqual(CaptionSound.prefixLength(of: "a b\nc", letters: 0), 0)
        XCTAssertEqual(CaptionSound.prefixLength(of: "a b\nc", letters: 9), 5)
    }

    // MARK: 鳴らす場所

    func testEachCaptionMakesOneSoundWhereItAppears() throws {
        let made = clips([cue("ひとつめ", 1, 2), cue("ふたつめ", 4, 6)], style(.puku))
        XCTAssertEqual(made.map(\.start), [1, 4])
        XCTAssertEqual(made.map(\.url), [fake(.puku), fake(.puku)])
        XCTAssertEqual(try XCTUnwrap(made.first).volume, CaptionSound.defaultVolume, accuracy: 0.001)
        XCTAssertTrue(clips([cue("ひとつめ", 1, 2)], style(nil)).isEmpty)
    }

    /// 空の字幕・モザイク・タイムラインの外では鳴らさない。同時に出る字幕とテロップは 1 回だけ
    func testSilentCases() {
        var mosaic = TextClip(text: "かくす", start: 2)
        mosaic.mosaic = MosaicStyle()
        mosaic.sound = CaptionSound(kind: .poko)
        XCTAssertTrue(clips([cue(" ", 1, 2), cue("外", 80, 82)], style(.puku), texts: [mosaic]).isEmpty)

        var telop = TextClip(text: "いっしょ", start: 1.02)
        telop.sound = CaptionSound(kind: .poko)
        let made = clips([cue("字幕", 1, 3)], style(.puku), texts: [telop])
        XCTAssertEqual(made.count, 1)
        telop.start = 1.4
        XCTAssertEqual(clips([cue("字幕", 1, 3)], style(.puku), texts: [telop]).map(\.start), [1, 1.4])
    }

    /// この字幕だけのデザインで音を変えられる。音量 0 は鳴らさない
    func testOneCaptionCanDiffer() {
        var second = cue("二つ目", 3, 5)
        second.individualStyle = style(.powan)
        var third = cue("三つ目", 6, 8)
        third.individualStyle = style(nil)
        XCTAssertEqual(clips([cue("一つ目", 0, 2), second, third], style(.puku)).map(\.url), [fake(.puku), fake(.powan)])
        var quiet = style(.puku)
        quiet.sound?.volume = 0
        XCTAssertTrue(clips([cue("一つ目", 0, 2)], quiet).isEmpty)
    }

    /// 文字に合わせる音は、出る文字の数だけの長さ。単語ごとの描き方では 1 回の小さな泡になる
    func testLetterSoundLastsAsLongAsTheLetters() throws {
        let made = try XCTUnwrap(clips([cue("ぽこぽこする", 1, 5)], style(.letters)).first)
        XCTAssertEqual(made.duration, 0.6, accuracy: 0.001)
        XCTAssertEqual(made.url, fake(.letters))
        for template in CaptionTemplate.allCases where template.drawsWordByWord {
            XCTAssertEqual(clips([cue("ぽこぽこする", 1, 5)], style(.letters, template: template)).first?.url, fake(.petit))
            XCTAssertFalse(style(.letters, template: template).revealsLetters)
        }
        XCTAssertTrue(style(.letters, template: .glow).revealsLetters)
        // 終わりの近くでは、動画の長さまでで切る
        let last = try XCTUnwrap(clips([cue("ぽこぽこする", 9.8, 12)], style(.letters), total: 10).first)
        XCTAssertEqual(last.duration, 0.2, accuracy: 0.001)
    }

    /// 音のファイルは全部アプリの中にあり、文字に合わせる音は 40 回ぶんの長さがある
    func testSoundFilesAreInTheApp() async throws {
        for kind in CaptionSound.Kind.allCases {
            let url = try XCTUnwrap(kind.url, kind.rawValue)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), kind.rawValue)
        }
        let letters = try XCTUnwrap(CaptionSound.Kind.letters.url)
        let seconds = try await AVURLAsset(url: letters).load(.duration).seconds
        // 最後(40 回目)の泡は 3.9 秒から。m4a にすると、音の消えたあとの終わりが 0.05 秒ほど短くなる
        XCTAssertGreaterThan(seconds, Double(CaptionSound.letterSoundCount - 1) * CaptionSound.letterStep + 0.03)
        XCTAssertEqual(SFXCatalog.all.filter { $0.category == .bubble }.count, 16)
    }

    /// 効果音のファイルには「頭の何サンプルを捨てるか」が書いてある(tools/sfx/pack_m4a.py)。書いていないと、iPhone は 44 ミリ秒ぶんを捨てるので、
    /// 「カチッ」「ポン」のような短い音がほとんど鳴らない
    func testEverySoundPlaysFromItsBeginning() async throws {
        for item in SFXCatalog.all {
            let url = try XCTUnwrap(SFXLibrary.url(forFileName: SFXLibrary.fileName(for: item.id)), item.id)
            let data = try Data(contentsOf: url)
            // stsz: 版 4 バイト、大きさ 4 バイト、パケットの数 4 バイト。頭の 3 つは捨てる分
            let table = try XCTUnwrap(data.range(of: Data("stsz".utf8), options: .backwards), item.id).upperBound
            let packets = data[(table + 8)..<(table + 12)].reduce(0) { $0 << 8 | Int($1) }
            let expected = Double((packets - 3) * 1024) / 48000
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, expected, accuracy: 0.0005, item.id)
            let seconds = try await AVURLAsset(url: url).load(.duration).seconds
            XCTAssertEqual(seconds, expected, accuracy: 0.0005, item.id)
        }
    }

    /// 動画に入れたときも、置いた時刻から、頭を欠かさずに鳴る
    func testShortSoundKeepsItsBeginningInTheVideo() async throws {
        let url = try XCTUnwrap(CaptionSound.Kind.petit.url)
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let range = try await track.load(.timeRange)
        let composition = AVMutableComposition()
        let lane = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try lane.insertTimeRange(range, of: track, at: CMTime(value: 1, timescale: 1))
        // 書き出しと同じ読み方
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [lane], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var part = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 2, destination: &part)
            samples += part.map { Float($0) / 32768 }
        }
        XCTAssertEqual(reader.status, .completed)
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        XCTAssertGreaterThan(peak, 0.2)
        let first = try XCTUnwrap(samples.firstIndex { abs($0) > peak * 0.02 })
        let milliseconds = (Double(first) / 48000 - 1) * 1000
        XCTAssertGreaterThan(milliseconds, 11.5)
        XCTAssertLessThan(milliseconds, 25)
    }

    /// 前の版で終わりまで使っていた効果音は、開き直すと、いまのファイルの終わりまで鳴る。自分で短くした音は変えない
    @MainActor
    func testSoundsFromOlderProjectsKeepTheirEnd() throws {
        let url = try XCTUnwrap(CaptionSound.Kind.petit.url)
        let whole = try XCTUnwrap(SoundEffectLibrary.duration(of: url))
        let before = whole - 2112.0 / 48000
        var snapshot = EditorProject().snapshot()
        snapshot.narration = [
            NarrationClip(url: url, name: "前の版のまま", start: 1, duration: before),
            NarrationClip(url: url, name: "いまの版", start: 2, duration: whole),
            NarrationClip(url: url, name: "短くした", start: 3, duration: before - 0.01),
        ]
        let opened = try XCTUnwrap(ProjectStore.snapshot(fromProjectFileData: ProjectStore.projectFileData(from: snapshot)))
        XCTAssertEqual(opened.narration.map(\.start), [1, 2, 3])
        for (clip, expected) in zip(opened.narration, [whole, whole, before - 0.01]) {
            XCTAssertEqual(clip.duration, expected, accuracy: 0.0001, clip.name)
        }
    }

    /// 泡の音は、iPhone で読んでも頭が欠けず、遅れもしない。
    /// (音のファイルを作るときの変換は、最初の約 12 ミリ秒を消す。前は、短い音のいちばん大きい出だしが消えていた。process_sfx.py の LEAD)
    func testBubbleSoundsKeepTheirBeginning() throws {
        for item in SFXCatalog.all where item.category == .bubble && !item.isAmbience {
            let url = try XCTUnwrap(SFXLibrary.url(forFileName: SFXLibrary.fileName(for: item.id)), item.id)
            let file = try AVAudioFile(forReading: url)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let data = try XCTUnwrap(buffer.floatChannelData, item.id)
            let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
            XCTAssertGreaterThan(peak, 0.2, item.id)
            let first = try XCTUnwrap(samples.firstIndex { abs($0) > peak * 0.02 }, item.id)
            let milliseconds = Double(first) / file.processingFormat.sampleRate * 1000
            XCTAssertGreaterThan(milliseconds, 11.5, "\(item.id): 音の出だしが、消える所にかかっている")
            // シャボン玉は、1 秒あまりかけて大きくなる音なので、聞こえ始めも少しあとになる
            XCTAssertLessThan(milliseconds, item.id == "bubble_soap" ? 60 : 25, "\(item.id): 音が遅れて聞こえる")
        }
    }

    /// 書き出す動画に、字幕の数だけ音の部品が入る(音の付いていない作品では何も増えない)
    @MainActor
    func testSoundsAreMixedIntoTheFinishedVideo() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        var snapshot = try await AutoEditHarness.loadInput(urls: Array(urls.prefix(1)), bgmURL: nil).snapshot
        snapshot.subtitles = [cue("ひとつめ", 0.5, 1.5), cue("ふたつめ", 2, 3), cue("みっつめ", 3.5, 4.5)]
        let silent = try await CompositionBuilder.build(snapshot, purpose: .export)
        snapshot.subtitleStyle.sound = CaptionSound(kind: .poko)
        let popping = try await CompositionBuilder.build(snapshot, purpose: .export)
        func pieces(_ item: AVAsset) async throws -> Int {
            var count = 0
            for track in try await item.loadTracks(withMediaType: .audio) {
                count += try await track.load(.segments).filter { !$0.isEmpty }.count
            }
            return count
        }
        let before = try await pieces(silent.composition)
        let after = try await pieces(popping.composition)
        XCTAssertEqual(after - before, 3)
        XCTAssertTrue(popping.unreadableMedia.isEmpty)
    }

    // MARK: 保存

    @MainActor
    func testSoundIsSavedWithTheProject() throws {
        let project = EditorProject()
        project.subtitleStyle = style(.letters, template: .glow)
        project.subtitleStyle.sound?.volume = 0.35
        var telop = TextClip(text: "ぽこっ", start: 1)
        telop.sound = CaptionSound(kind: .poko, volume: 0.8)
        XCTAssertEqual(StoredSubtitleStyle(project.subtitleStyle).value.sound, project.subtitleStyle.sound)
        XCTAssertEqual(StoredSubtitleStyle(project.subtitleStyle).value.template, .glow)
        XCTAssertEqual(StoredTextClip(telop).value.sound, telop.sound)
        XCTAssertEqual(TextLook(from: telop).sound, telop.sound)
    }

    /// 前の版の保存データ(音の項目が無い)と、知らない音は「なし」として読む
    func testOldAndUnknownDataReadsAsSilent() throws {
        XCTAssertNil(CaptionSound(storedKind: nil, volume: 0.5))
        XCTAssertNil(CaptionSound(storedKind: "future", volume: 0.5))
        XCTAssertEqual(CaptionSound(storedKind: "puku", volume: nil)?.volume, CaptionSound.defaultVolume)
        XCTAssertEqual(CaptionSound(kind: .puku, volume: .nan).volume, CaptionSound.defaultVolume)
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(StoredSubtitleStyle(style(.puku)))) as? [String: Any])
        data["sound"] = nil
        data["soundVolume"] = nil
        let old = try JSONDecoder().decode(StoredSubtitleStyle.self, from: JSONSerialization.data(withJSONObject: data))
        XCTAssertNil(old.value.sound)
    }

    /// テロップを 2 つに分けたら、うしろは続きなので鳴らさない
    @MainActor
    func testSplitTelopSoundsOnlyOnce() throws {
        let project = EditorProject()
        var telop = TextClip(text: "続いている", start: 1)
        telop.duration = 4
        telop.sound = CaptionSound(kind: .puku)
        project.textClips = [telop]
        XCTAssertNotNil(project.splitTextClip(id: telop.id, at: 3))
        XCTAssertEqual(project.textClips.compactMap(\.sound).count, 1)
        XCTAssertEqual(project.textClips.first { $0.sound != nil }?.start, 1)
    }

    // MARK: ぷっくり

    func testPuffyBringsItsLetterAndColourAndGivesThemBack() {
        var value = SubtitleStyle()
        let original = value
        var before: PuffyCaption.Before?
        value.choose(.glow, before: &before)
        XCTAssertEqual(value.fontName, PuffyCaption.fontName)
        XCTAssertEqual(value.highlightColorHex, PuffyCaption.tones[0].hex)
        value.choose(.karaoke, before: &before)
        XCTAssertEqual(value.fontName, original.fontName)
        XCTAssertEqual(value.highlightColorHex, original.highlightColorHex)
        XCTAssertNil(before)
    }

    /// 自分で選んだフォントと色は変えない
    func testPuffyKeepsWhatThePersonChose() {
        var value = SubtitleStyle()
        value.fontName = "Keifont"
        value.highlightColorHex = "#112233"
        var before: PuffyCaption.Before?
        value.choose(.glow, before: &before)
        XCTAssertEqual(value.fontName, "Keifont")
        XCTAssertEqual(value.highlightColorHex, "#112233")
        value.fontName = "YuseiMagic-Regular"
        value.choose(.plain, before: &before)
        XCTAssertEqual(value.fontName, "YuseiMagic-Regular")
    }

    func testPopStartsSmallSwellsAndSettles() {
        XCTAssertLessThan(PuffyCaption.popScale(elapsed: 0), 0.8)
        XCTAssertGreaterThan(PuffyCaption.popScale(elapsed: 0.05), 1.05)
        XCTAssertEqual(PuffyCaption.popScale(elapsed: PuffyCaption.popLength), 1)
        XCTAssertEqual(PuffyCaption.popScale(elapsed: 5), 1)
        XCTAssertEqual(PuffyCaption.popScale(elapsed: .nan), 1)
    }

    /// 自作のフォントがアプリに入っていて、常用漢字・かな・英数字を全部持っている(欠けた字だけ別の細い字にならない)
    func testOwnFontCoversEverydayJapanese() throws {
        BundledFonts.registerAll()
        let font = try XCTUnwrap(UIFont(name: PuffyCaption.fontName, size: 40))
        XCTAssertEqual(font.fontName, PuffyCaption.fontName)
        let core = font as CTFont
        let kana = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽぁぃぅぇぉっゃゅょゎー"
            + "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲンガギグゲゴザジズゼゾダヂヅデドバビブベボパピプペポヴァィゥェォッャュョヮヵヶ"
        let marks = "、。！？「」『』（）…・〜♪♡♥☆★0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!?.,:;-+&%#@'\"áéíóúñãõçâêôà¿¡"
        // 常用漢字のうち、JIS の第 1・第 2 水準に無くて抜けやすい字と、画数の多い字
        let kanji = "塡剝頰叱餅淫葛僅嗅稽惧巾遡遜箸蔽喩鬱璽憂議護鷹驚響顧籠麓藍艶亜哀愛案旅行猫犬空海山川食飲今日楽"
        for text in [kana, marks, kanji] {
            for character in text {
                var units = Array(String(character).utf16)
                var glyphs = [CGGlyph](repeating: 0, count: units.count)
                XCTAssertTrue(CTFontGetGlyphsForCharacters(core, &units, &glyphs, units.count), "フォントに無い字: \(character)")
            }
        }
    }

    /// 出た瞬間はまん中のまま小さく、出そろうと「シンプル」より大きい。縁は選んだ色になる
    func testPuffyPictureIsCentredAndColoured() throws {
        BundledFonts.registerAll()
        let size = CGSize(width: 720, height: 1280)
        var value = SubtitleStyle()
        var before: PuffyCaption.Before?
        value.choose(.glow, before: &before)
        func picture(_ time: Double, _ style: SubtitleStyle) throws -> CIImage {
            try XCTUnwrap(SubtitleRenderer.positioned(lines: ["きょうは海へ"], words: [], originalText: "きょうは海へ", time: time,
                                                      cueStart: 1, cueEnd: 4, style: style, renderSize: size, letterboxBar: 0, placement: nil))
        }
        let whole = try picture(2, value).extent
        let first = try picture(1, value).extent
        XCTAssertLessThan(first.width, whole.width)
        XCTAssertEqual(first.midX, whole.midX, accuracy: 0.6)
        XCTAssertEqual(first.midY, whole.midY, accuracy: 0.6)
        XCTAssertGreaterThan(whole.height, try picture(2, SubtitleStyle()).extent.height)
        XCTAssertGreaterThanOrEqual(whole.minX, 0)
        XCTAssertLessThanOrEqual(whole.maxX, size.width)
        // 1 文字ずつのときは、出そろうまで絵が変わり、かたまりの場所は動かない
        value.sound = CaptionSound(kind: .letters)
        XCTAssertEqual(try picture(1, value).extent, try picture(3, value).extent)
    }
}
