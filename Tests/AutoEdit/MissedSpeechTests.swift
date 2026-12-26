import XCTest
@testable import VideoEditor

/// 話し声が入っているのに字幕が無い所の見つけ方(字幕の抜けを探す)
final class MissedSpeechTests: XCTestCase {
    private func spots(_ voices: [MissedSpeech.Span], _ captions: [MissedSpeech.Span]) -> [MissedSpeech.Spot] {
        MissedSpeech.spots(voices: voices, captions: captions)
    }

    func testAPlaceWithAVoiceAndNoCaptionIsFound() {
        // 0〜4 秒と 10〜12 秒に話し声。字幕は最初の話だけ
        XCTAssertEqual(spots([(0, 4), (10, 12)], [(0, 3.8)]), [MissedSpeech.Spot(start: 10, end: 12)])
    }

    func testTheEdgesOfACaptionAreNotReported() {
        // 音の分類は 1 秒ごとなので、声の端は字幕より少しはみ出す
        XCTAssertEqual(spots([(0, 5)], [(0.6, 3.8)]), [])
        // 1 秒以上続くなら、同じ声の続きでも出す
        XCTAssertEqual(spots([(0, 8)], [(0, 4)]), [MissedSpeech.Spot(start: 4.5, end: 8)])
    }

    func testAHoleBetweenTwoCaptionsIsFound() {
        XCTAssertEqual(spots([(0, 12)], [(8, 12), (0, 4)]), [MissedSpeech.Spot(start: 4.5, end: 7.5)])
    }

    func testShortSoundsAreLeftOut() {
        XCTAssertEqual(spots([(3, 3.9), (7, 7.4)], []), [])
        // 近い声は 1 つの話としてまとめる
        XCTAssertEqual(spots([(3, 3.6), (4.1, 4.7)], []), [MissedSpeech.Spot(start: 3, end: 4.7)])
    }

    func testOverlappingCaptionsAndEmptyLists() {
        XCTAssertEqual(spots([(0, 6)], [(0, 3), (1, 6), (2, 4)]), [])
        XCTAssertEqual(spots([], [(0, 3)]), [])
        XCTAssertEqual(spots([(0, 2)], []), [MissedSpeech.Spot(start: 0, end: 2)])
    }

    #if canImport(UIKit)
    /// 録音した声と、音の出る重ねた動画も調べる(前は調べずに「どこも字幕があります」と出していた)
    func testRecordedVoicesAndAudibleOverlaysAreExaminedToo() {
        func file(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }
        func overlay(_ name: String, volume: Float, isImage: Bool = false) -> OverlayClip {
            var item = OverlayClip(url: file(name), isImage: isImage, name: name, naturalSize: CGSize(width: 1920, height: 1080),
                                   preferredTransform: .identity, sourceDuration: 60, start: 20, duration: 4)
            item.volume = volume
            return item
        }
        let voice = NarrationClip(url: file("voice.m4a"), name: "声", start: 5, sourceStart: 1, duration: 6)
        var song = NarrationClip(url: file("song.m4a"), name: "曲", start: 0, duration: 30)
        song.isMusic = true
        let dubbing = NarrationClip(url: file("line_vmdub.m4a"), name: "吹き替え", start: 0, duration: 3)
        var effect = NarrationClip(url: file("sound.wav"), name: "効果音", start: 0, duration: 1)
        effect.soundRecipeID = "pop"
        let silent = NarrationClip(url: file("muted.m4a"), name: "消した声", start: 9, duration: 3, volume: 0)
        var fast = overlay("wipe.mov", volume: 0.8)
        fast.sourceStart = 10
        fast.speed = 2
        var snapshot = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle.starter, audio: AudioSettings(), canvas: CanvasSettings())
        snapshot.narration = [voice, song, dubbing, effect, silent]
        snapshot.overlays = [fast, overlay("broll.mov", volume: 0), overlay("photo.jpg", volume: 1, isImage: true)]

        let extras = MissedSpeech.extras(in: snapshot)
        XCTAssertEqual(extras.map(\.clip.id), [voice.id, fast.id])
        // 声: 素材の 2〜4 秒は、動画の 6〜8 秒
        let first = extras[0].span(2...4)
        XCTAssertEqual(first?.start ?? 0, 6, accuracy: 0.001)
        XCTAssertEqual(first?.end ?? 0, 8, accuracy: 0.001)
        XCTAssertNil(extras[0].span(0...0.9), "使っていない所")
        // 2 倍速の重ねた動画: 素材の 12〜30 秒のうち使っているのは 18 秒までで、動画の 21〜24 秒
        let second = extras[1].span(12...30)
        XCTAssertEqual(second?.start ?? 0, 21, accuracy: 0.001)
        XCTAssertEqual(second?.end ?? 0, 24, accuracy: 0.001)
    }
    #endif

    func testOnlyTheLoudPartOfTheClassifiedWindowsIsKept() {
        // 分類の窓 2〜5 秒のうち、音が鳴っているのは 2.4〜3.1 秒と 3.5〜4.2 秒
        XCTAssertEqual(MissedSpeech.overlap([2...5], [0...1, 2.4...3.1, 3.5...4.2, 6...7]), [2.4...3.1, 3.5...4.2])
        XCTAssertEqual(MissedSpeech.overlap([], [0...1]), [])
    }
}
