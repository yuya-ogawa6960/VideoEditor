import XCTest
import Foundation
import CoreGraphics
@testable import VideoEditor

final class VideoPatternTests: XCTestCase {

    private func makeClip(
        name: String,
        duration: Double
    ) -> Clip {
        Clip(
            url: URL(fileURLWithPath: "/tmp/\(name).mov"),
            duration: duration,
            naturalSize: CGSize(width: 1080, height: 1920),
            preferredTransform: .identity,
            hasAudio: true,
            thumbnail: nil,
            name: name
        )
    }

    private func snapshot() -> ProjectSnapshot {
        ProjectSnapshot(
            clips: [makeClip(name: "source", duration: 30)],
            subtitles: [],
            subtitleStyle: SubtitleStyle(),
            audio: AudioSettings(),
            canvas: CanvasSettings()
        )
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("patterns.json")
    }

    // MARK: 保存数

    func testFreeLimit() {
        XCTAssertEqual(VideoPattern.limit(for: .free), 1)
        XCTAssertTrue(VideoPattern.canAdd(count: 0, tier: .free))
        XCTAssertFalse(VideoPattern.canAdd(count: 1, tier: .free))
        XCTAssertFalse(VideoPattern.canAdd(count: 5, tier: .free))
    }

    func testStandardLimit() {
        XCTAssertEqual(VideoPattern.limit(for: .standard), 5)
        XCTAssertTrue(VideoPattern.canAdd(count: 4, tier: .standard))
        XCTAssertFalse(VideoPattern.canAdd(count: 5, tier: .standard))
        XCTAssertFalse(VideoPattern.canAdd(count: 6, tier: .standard))
    }

    func testProHasNoLimit() {
        XCTAssertNil(VideoPattern.limit(for: .pro))
        XCTAssertTrue(VideoPattern.canAdd(count: 500, tier: .pro))
    }

    func testNameValidation() {
        XCTAssertNil(VideoPattern.validName(""))
        XCTAssertNil(VideoPattern.validName(" \n "))
        XCTAssertEqual(VideoPattern.validName(" 商品紹介 "), "商品紹介")
        XCTAssertNotNil(VideoPattern.validName(String(repeating: "あ", count: 48)))
        XCTAssertNil(VideoPattern.validName(String(repeating: "あ", count: 49)))
    }

    // MARK: おまかせ編集の引き継ぎ

    func testCleanSettingsDoesNotKeepTitleOrHints() {
        var settings = AutoEditSettings()
        settings.titleText = "前の商品の名前"
        settings.planHints = AutoEditPlanHints()
        settings.cutRetakes = false
        settings.pace = .fast
        settings.targetDuration = 45

        let result = VideoPattern.clean(settings, music: false)

        XCTAssertEqual(result.titleText, "")
        XCTAssertNil(result.planHints)
        XCTAssertFalse(result.cutRetakes)
        XCTAssertEqual(result.pace, .fast)
        XCTAssertEqual(result.targetDuration, 45)
        XCTAssertEqual(result.wantsMusic, false)
    }

    func testManualProjectUsesAutomaticLength() {
        let result = VideoPattern.clean(nil, music: true)

        XCTAssertTrue(result.automaticLength)
        XCTAssertEqual(result.wantsMusic, true)
    }

    func testPatternDoesNotApplyAnotherAutomaticLook() {
        let item = VideoPattern(source: snapshot(), name: "test")
        let settings = item.settingsForNewMaterial()

        XCTAssertFalse(settings.applyLook)
        XCTAssertNil(settings.planHints)
        XCTAssertTrue(settings.titleText.isEmpty)
    }

    // MARK: 字幕

    func testSubtitleStyleAndAspectAreReused() {
        var source = snapshot()
        source.canvas.aspect = .portrait9x16
        source.subtitleStyle.sizeRatio = 0.067
        source.subtitleStyle.hasBackground = true
        source.subtitleStyle.offsetY = -0.12
        source.subtitleStyle.fontName = "TestFont"

        let pattern = VideoPattern(source: source, name: "字幕")

        var target = snapshot()
        target.canvas.aspect = .landscape16x9
        pattern.prepareNewMaterial(&target)

        XCTAssertEqual(target.canvas.aspect, .portrait9x16)
        XCTAssertEqual(target.subtitleStyle.sizeRatio, 0.067, accuracy: 0.0001)
        XCTAssertTrue(target.subtitleStyle.hasBackground)
        XCTAssertEqual(target.subtitleStyle.offsetY, -0.12, accuracy: 0.0001)
        XCTAssertEqual(target.subtitleStyle.fontName, "TestFont")
    }

    func testSubtitleLanguageDisplayBelongsToNewProject() {
        var source = snapshot()
        source.subtitleStyle.displayMode = .both

        let item = VideoPattern(source: source, name: "test")

        var target = snapshot()
        target.subtitleStyle.displayMode = .original
        item.prepareNewMaterial(&target)

        XCTAssertEqual(target.subtitleStyle.displayMode, .original)
    }

    func testEmptyTextDoesNotCreateTextLook() {
        let item = VideoPattern(source: snapshot(), name: "test")
        XCTAssertNil(item.textLook)
    }

    func testTextAndSubtitleAreSeparate() {
        var source = snapshot()
        source.subtitleStyle.sizeRatio = 0.05

        var first = TextClip(text: "前の作品の文章", start: 1)
        first.style.bold = true

        var second = TextClip(text: "別の文章", start: 5)
        second.style.bold = false

        source.textClips = [second, first]

        let item = VideoPattern(source: source, name: "test")

        XCTAssertEqual(item.textLook?.style.bold, true)
        XCTAssertEqual(item.subtitle.value.sizeRatio, 0.05, accuracy: 0.0001)
    }

    func testSelectedMyStyleIsCopiedWithoutNameOrID() {
        var clip = TextClip(text: "秘密の文章", start: 0)
        clip.style.bold = true

        let saved = SavedTextStyle(
            id: UUID(),
            name: "秘密のマイスタイル名",
            look: TextLook(from: clip),
            createdAt: Date()
        )

        let pattern = VideoPattern(
            source: snapshot(),
            name: "型",
            selected: saved
        )

        XCTAssertEqual(pattern.textLook, saved.look)
        XCTAssertNotEqual(pattern.text?.id, saved.id)
        XCTAssertEqual(pattern.text?.name, "")
    }

    // MARK: 色

    func testLongestClipRepresentsColor() {
        var source = snapshot()

        var short = makeClip(name: "short", duration: 2)
        short.filter.adjustments.brightness = -0.2

        var long = makeClip(name: "long", duration: 20)
        long.filter.adjustments.brightness = 0.15
        long.filter.adjustments.contrast = 1.2
        long.filter.adjustments.saturation = 1.3
        long.filter.adjustments.temperature = 0.25

        source.clips = [short, long]

        let item = VideoPattern(source: source, name: "色")

        var target = snapshot()
        target.clips = [
            makeClip(name: "A", duration: 5),
            makeClip(name: "B", duration: 8)
        ]

        target.clips[0].filter.adjustments.exposure = 0.7

        item.prepareNewMaterial(&target)

        for clip in target.clips {
            XCTAssertEqual(
                clip.filter.adjustments.brightness,
                0.15,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                clip.filter.adjustments.contrast,
                1.2,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                clip.filter.adjustments.saturation,
                1.3,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                clip.filter.adjustments.temperature,
                0.25,
                accuracy: 0.0001
            )
        }

        XCTAssertEqual(
            target.clips[0].filter.adjustments.exposure,
            0.7,
            accuracy: 0.0001
        )
    }

    // MARK: BGM

    func testMainBGMVolumeIsSavedWithoutURL() throws {
        var source = snapshot()

        source.audio.bgmURL = URL(
            fileURLWithPath: "/tmp/secret-original-music.m4a"
        )
        source.audio.bgmVolume = 0.28

        let item = VideoPattern(source: source, name: "音")

        XCTAssertTrue(item.music.enabled)
        XCTAssertEqual(item.music.volume, 0.28, accuracy: 0.001)

        let data = try JSONEncoder().encode(item)
        let json = String(decoding: data, as: UTF8.self)

        XCTAssertFalse(json.contains("secret-original-music"))
    }

    func testExtraMusicAloneCountsAsMusic() {
        var source = snapshot()

        var extra = NarrationClip(
            url: URL(fileURLWithPath: "/tmp/extra.m4a"),
            name: "extra",
            start: 0,
            duration: 8
        )
        extra.isMusic = true
        extra.volume = 0.22

        source.narration = [extra]

        let item = VideoPattern(source: source, name: "test")

        XCTAssertTrue(item.music.enabled)
        XCTAssertEqual(item.music.volume, 0.22, accuracy: 0.001)
        XCTAssertEqual(item.settings.wantsMusic, true)
    }

    func testNarrationIsNotMusic() {
        var source = snapshot()

        source.narration = [
            NarrationClip(
                url: URL(fileURLWithPath: "/tmp/voice.m4a"),
                name: "voice",
                start: 0,
                duration: 5
            )
        ]

        let item = VideoPattern(source: source, name: "test")
        XCTAssertFalse(item.music.enabled)
        XCTAssertEqual(item.settings.wantsMusic, false)
    }

    func testMusicVolumeDoesNotChangeNarration() {
        var source = snapshot()
        source.audio.bgmURL = URL(fileURLWithPath: "/tmp/song.m4a")
        source.audio.bgmVolume = 0.31

        let pattern = VideoPattern(source: source, name: "test")

        var voice = NarrationClip(
            url: URL(fileURLWithPath: "/tmp/voice.m4a"),
            name: "voice",
            start: 0,
            duration: 10
        )
        voice.volume = 0.85

        var music = NarrationClip(
            url: URL(fileURLWithPath: "/tmp/music.m4a"),
            name: "music",
            start: 0,
            duration: 10
        )
        music.isMusic = true
        music.volume = 0.75

        var target = snapshot()
        target.narration = [voice, music]

        pattern.applyMusicVolume(to: &target)

        XCTAssertEqual(target.narration[0].volume, 0.85, accuracy: 0.001)
        XCTAssertEqual(target.narration[1].volume, 0.31, accuracy: 0.001)
    }

    // MARK: 元作品の内容を持ち込まない

    func testPatternDoesNotContainSourceMaterialOrOrders() throws {
        var source = snapshot()

        source.clips = [
            makeClip(name: "secret-video-source", duration: 30)
        ]

        source.textClips = [
            TextClip(text: "秘密のタイトル本文", start: 0)
        ]

        var settings = AutoEditSettings()
        settings.titleText = "秘密のタイトル設定"

        let recipe = AutoEditReport.Recipe(
            settings: settings,
            order: "秘密の依頼文",
            keeps: []
        )

        source.autoEditReport = AutoEditReport(
            original: source,
            recipe: recipe
        )

        var brief = SponsorBrief()
        brief.name = "秘密の案件名"
        brief.mustSay = ["秘密の商品名"]
        source.sponsorBrief = brief

        let item = VideoPattern(source: source, name: "テスト")
        let data = try JSONEncoder().encode(item)
        let json = String(decoding: data, as: UTF8.self)

        XCTAssertFalse(json.contains("secret-video-source"))
        XCTAssertFalse(json.contains("秘密のタイトル本文"))
        XCTAssertFalse(json.contains("秘密のタイトル設定"))
        XCTAssertFalse(json.contains("秘密の依頼文"))
        XCTAssertFalse(json.contains("秘密の案件名"))
        XCTAssertFalse(json.contains("秘密の商品名"))
    }

    func testNewMaterialIsNotReplaced() {
        let item = VideoPattern(source: snapshot(), name: "test")

        var target = snapshot()
        target.clips = [
            makeClip(name: "new-material", duration: 6)
        ]

        let id = target.clips[0].id
        let url = target.clips[0].url

        item.prepareNewMaterial(&target)

        XCTAssertEqual(target.clips.count, 1)
        XCTAssertEqual(target.clips[0].id, id)
        XCTAssertEqual(target.clips[0].url, url)
    }

    // MARK: 互換性

    func testOldReasonWithoutKindDecodes() throws {
        let json = """
        {
            "clip": 0,
            "start": 1.5,
            "end": 3.0,
            "text": "old reason"
        }
        """

        let reason = try JSONDecoder().decode(
            AutoEditReport.Reason.self,
            from: Data(json.utf8)
        )

        XCTAssertNil(reason.kind)
        XCTAssertEqual(reason.text, "old reason")
    }

    func testReasonKindSurvivesRoundTrip() throws {
        let value = AutoEditReport.Reason(
            clip: 0,
            start: 1,
            end: 2,
            text: "表示用の文章",
            kind: "silence"
        )

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(
            AutoEditReport.Reason.self,
            from: data
        )

        XCTAssertEqual(decoded.kind, "silence")
        XCTAssertEqual(decoded, value)
    }

    func testPatternRoundTrip() throws {
        var source = snapshot()
        source.subtitleStyle.sizeRatio = 0.04
        source.canvas.aspect = .portrait9x16

        let item = VideoPattern(source: source, name: "商品紹介")

        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(
            VideoPattern.self,
            from: data
        )

        XCTAssertEqual(decoded.id, item.id)
        XCTAssertEqual(decoded.name, item.name)
        XCTAssertEqual(decoded.settings, item.settings)
        XCTAssertEqual(decoded.color, item.color)
        XCTAssertEqual(decoded.music, item.music)
        XCTAssertEqual(decoded.ratio, item.ratio)
        XCTAssertEqual(decoded.subtitle.value, item.subtitle.value)
    }

    // MARK: 実際の端末保存と同じ保存処理

    @MainActor
    func testSaveRenameReloadAndDelete() throws {
        let file = temporaryFile()
        defer {
            try? FileManager.default.removeItem(
                at: file.deletingLastPathComponent()
            )
        }

        let store = VideoPatternStore(file: file)
        let item = VideoPattern(source: snapshot(), name: "最初")

        XCTAssertFalse(store.unavailable)

        try store.add(item, tier: .free)
        XCTAssertEqual(store.items.count, 1)

        try store.rename(item.id, to: "変更後")

        let reloaded = VideoPatternStore(file: file)

        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertEqual(reloaded.items.first?.name, "変更後")

        try reloaded.remove(item.id)

        let finalStore = VideoPatternStore(file: file)
        XCTAssertTrue(finalStore.items.isEmpty)
    }

    @MainActor
    func testFreeCannotSaveSecondPattern() throws {
        let file = temporaryFile()
        defer {
            try? FileManager.default.removeItem(
                at: file.deletingLastPathComponent()
            )
        }

        let store = VideoPatternStore(file: file)

        try store.add(
            VideoPattern(source: snapshot(), name: "1"),
            tier: .free
        )

        XCTAssertThrowsError(
            try store.add(
                VideoPattern(source: snapshot(), name: "2"),
                tier: .free
            )
        ) { error in
            guard case VideoPatternStore.Failure.full = error else {
                XCTFail("Expected full")
                return
            }
        }

        XCTAssertEqual(store.items.count, 1)
    }

    @MainActor
    func testDowngradeKeepsSavedPatterns() throws {
        let file = temporaryFile()
        defer {
            try? FileManager.default.removeItem(
                at: file.deletingLastPathComponent()
            )
        }

        let store = VideoPatternStore(file: file)

        for i in 1...6 {
            try store.add(
                VideoPattern(source: snapshot(), name: "\(i)"),
                tier: .pro
            )
        }

        XCTAssertEqual(store.items.count, 6)

        XCTAssertThrowsError(
            try store.add(
                VideoPattern(source: snapshot(), name: "7"),
                tier: .standard
            )
        )

        XCTAssertEqual(store.items.count, 6)

        let id = try XCTUnwrap(store.items.first?.id)
        try store.rename(id, to: "残す")

        XCTAssertEqual(store.item(id: id)?.name, "残す")

        try store.remove(id)
        XCTAssertEqual(store.items.count, 5)
    }

    @MainActor
    func testBrokenFileIsNotOverwritten() throws {
        let file = temporaryFile()
        defer {
            try? FileManager.default.removeItem(
                at: file.deletingLastPathComponent()
            )
        }

        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let broken = Data("not valid json".utf8)
        try broken.write(to: file)

        let store = VideoPatternStore(file: file)

        XCTAssertTrue(store.unavailable)

        XCTAssertThrowsError(
            try store.add(
                VideoPattern(source: snapshot(), name: "test"),
                tier: .pro
            )
        )

        XCTAssertEqual(try Data(contentsOf: file), broken)
    }
}
