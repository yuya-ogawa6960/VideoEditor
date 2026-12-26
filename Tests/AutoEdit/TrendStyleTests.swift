import AVFoundation
import UIKit
import XCTest
@testable import VideoEditor

/// 「流行りの作り方」(TrendStyle・TrendFinisher)と、BGM のうしろで流す泡の音(SoundBed)
final class TrendStyleTests: XCTestCase {
    private func clip(_ name: String, seconds: Double) -> Clip {
        Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds,
             naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
             hasAudio: true, thumbnail: nil, name: name)
    }

    private func snapshot(_ clips: [Clip], subtitles: [SubtitleCue] = []) -> ProjectSnapshot {
        ProjectSnapshot(clips: clips, subtitles: subtitles, subtitleStyle: SubtitleStyle.starter,
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    private func pick(_ style: TrendStyle, title: String = "", captions: Bool = true) -> TrendPick {
        TrendPick(style: style, title: title, captions: captions)
    }

    // MARK: 設定

    func testEachStyleSetsTheEditUp() {
        for style in TrendStyle.allCases {
            let settings = style.applying(to: AutoEditSettings())
            XCTAssertEqual(settings.style, style.base, style.rawValue)
            XCTAssertTrue(settings.styleIsExplicit, "素材を見てスタイルを選び直させない")
            XCTAssertEqual(settings.pace, style.pace)
            XCTAssertFalse(settings.addTitleCard)
            XCTAssertTrue(settings.applyLook, "色を付けるかどうかは、画面の切り替えで決められるまま")
            var hints = AutoEditPlanHints()
            hints.keeps = [AutoEditShotHint(clipID: UUID(), start: 1, end: 2)]
            style.apply(to: &hints, pace: settings.pace)
            XCTAssertEqual(hints.keeps.count, 1, "必ず残す場面は消さない")
            XCTAssertEqual(hints.shotSeconds, style.shotSeconds(for: style.pace))
            XCTAssertEqual(hints.musicMood.flatMap { BGMMood(rawValue: $0) }, style.musicMood)
            XCTAssertEqual(hints.subject, style.subject)
        }
    }

    /// テンポを選び直すと、1 カットの長さも変わる
    func testShotLengthFollowsThePace() {
        for style in TrendStyle.allCases {
            let slow = style.shotSeconds(for: .slow)
            let normal = style.shotSeconds(for: .normal)
            let fast = style.shotSeconds(for: .fast)
            XCTAssertGreaterThan(slow, normal)
            XCTAssertGreaterThan(normal, fast)
        }
        XCTAssertEqual(TrendStyle.miniVlog.shotSeconds(for: .fast), 1.2, accuracy: 0.001)
        XCTAssertEqual(TrendStyle.miniVlog.shotSeconds(for: .slow), 1.2 * 1.4 * 1.4, accuracy: 0.001)
        XCTAssertEqual(TrendStyle.pets.shotSeconds(for: .fast), 3 * 0.7, accuracy: 0.001)
    }

    func testAutomaticLengthStaysInRangeAndNeverExceedsTheFootage() {
        for style in TrendStyle.allCases {
            for footage in [6.0, 18, 40, 90, 300, 3600] {
                let target = style.automaticTarget(footage: footage)
                XCTAssertGreaterThanOrEqual(target, 5)
                XCTAssertLessThanOrEqual(target, max(footage, style.lengthRange.upperBound))
                if footage < style.lengthRange.lowerBound { XCTAssertLessThanOrEqual(target, footage) }
                if footage >= 300 { XCTAssertEqual(target, style.lengthRange.upperBound) }
            }
        }
    }

    /// 作り方を選んでも、書いてくれた言葉が勝つ
    func testWrittenWishesWin() async {
        let start = TrendStyle.poko.applying(to: AutoEditSettings())
        let slow = await AutoEditOrder.interpret("ゆっくりめで。BGMなし", current: start)
        XCTAssertEqual(slow.settings.pace, .slow)
        XCTAssertEqual(slow.settings.wantsMusic, false)
        var hints = AutoEditPlanHints()
        TrendStyle.poko.apply(to: &hints, pace: slow.settings.pace)
        XCTAssertGreaterThan(hints.shotSeconds ?? 0, TrendStyle.poko.shotSeconds(for: .normal))
        let long = await AutoEditOrder.interpret("1分にまとめて", current: start)
        XCTAssertEqual(long.settings.targetDuration, 60)
    }

    // MARK: AI に渡す文

    func testInstructionReachesTheOrderOnce() {
        var talk = AutoEditTalk(request: "友だちとカフェに行った日")
        talk.trend = .cafe
        let order = talk.completeOrderText(clipIDs: [])
        XCTAssertTrue(order.hasPrefix("友だちとカフェに行った日"), order)
        XCTAssertEqual(order.components(separatedBy: TrendStyle.cafe.instruction).count, 2, order)
        XCTAssertTrue(talk.askOrder.contains(TrendStyle.cafe.instruction))

        // 直しのときは、前の文にもう入っているので足さない
        talk.isFollowUp = true
        XCTAssertFalse(talk.completeOrderText(clipIDs: []).contains(TrendStyle.cafe.instruction))
    }

    func testAskOrderFitsTheServer() {
        for style in TrendStyle.allCases {
            var talk = AutoEditTalk(request: "")
            talk.trend = style
            XCTAssertEqual(talk.askOrder, style.instruction)
            XCTAssertLessThanOrEqual(talk.askOrder.count, AutoEditTalk.maxAskCharacters)
            XCTAssertFalse(talk.understandingText.isEmpty)
            talk.request = String(repeating: "あ", count: 480)
            XCTAssertEqual(talk.askOrder, talk.request, "長すぎるときは、書いてくれた文だけを送る")
        }
    }

    /// 作り方を選んであるとき、AI の提案は文・長さ・場面だけを使う
    func testProposalKeepsTheChosenStyle() {
        let moment = AutoEditTalk.Proposal.Moment(id: "s0", hint: AutoEditShotHint(clipID: UUID(), start: 0, end: 3), clipIndex: 0,
                                                 quote: "", shorten: false, local: false)
        let plan = AutoEditTalk.Proposal(summary: "ひと口目を残す", moments: [moment], seconds: 45, style: .documentary, pace: .slow,
                                         music: false, transitions: true, look: true).keepingTrend()
        XCTAssertNil(plan.style)
        XCTAssertNil(plan.pace)
        XCTAssertNil(plan.music)
        XCTAssertNil(plan.transitions)
        XCTAssertNil(plan.look)
        XCTAssertEqual(plan.seconds, 45)
        XCTAssertEqual(plan.moments.count, 1)
        XCTAssertEqual(plan.summary, "ひと口目を残す")
    }

    // MARK: 仕上げ

    func testFinishingKeepsWhatThePersonMade() throws {
        var edited = clip("b", seconds: 5)
        edited.filter.adjustments.saturation = 0
        var made = snapshot([clip("a", seconds: 5), edited], subtitles: [SubtitleCue(start: 0, end: 2, text: "おいしい")])
        made.textClips = [TextClip(text: "自分の文字", start: 3)]
        made.audio.bgmURL = URL(fileURLWithPath: "/tmp/song.m4a")
        made.audio.bgmVolume = 0.62

        let finished = TrendFinisher.finish(made, pick: pick(.poko, title: "今日のおやつ"), colors: true, pickedMusic: false)
        let done = finished.snapshot
        XCTAssertEqual(finished.added?.style, "poko")
        XCTAssertEqual(finished.added?.bed, true)
        XCTAssertEqual(finished.added?.opening, done.textClips.first?.id)
        XCTAssertEqual(done.clips[0].filter.adjustments, TrendStyle.poko.color)
        XCTAssertEqual(done.clips[1].filter.adjustments.saturation, 0, "自分で変えた色はそのまま")
        XCTAssertEqual(done.audio.bgmVolume, 0.62, accuracy: 0.001, "自分で選んだ曲の音量はそのまま")
        XCTAssertEqual(done.subtitleStyle.fontName, PuffyCaption.fontName)
        XCTAssertEqual(done.subtitleStyle.sound?.kind, .puku)
        XCTAssertEqual(done.audio.bed, SoundBed())
        XCTAssertEqual(done.textClips.map(\.text), ["今日のおやつ", "自分の文字"])
        XCTAssertLessThanOrEqual(try XCTUnwrap(done.textClips.first).end, 3)
        XCTAssertEqual(done.subtitles, made.subtitles, "字幕の言葉は変えない")

        let quiet = TrendFinisher.finish(made, pick: pick(.poko, captions: false), colors: false, pickedMusic: true, addsBed: false).snapshot
        XCTAssertEqual(quiet.clips[0].filter.adjustments, ColorAdjustments())
        XCTAssertEqual(quiet.subtitleStyle, made.subtitleStyle)
        XCTAssertEqual(quiet.audio.bgmVolume, TrendStyle.poko.musicVolume, accuracy: 0.001)
        XCTAssertNil(quiet.audio.bed)
        XCTAssertEqual(quiet.textClips.count, 1, "書いていない文字を勝手に出さない")

        let nothing = TrendFinisher.finish(made, pick: TrendPick(), colors: true, pickedMusic: true)
        XCTAssertEqual(nothing.snapshot, made, "選んでいなければ何もしない")
        XCTAssertNil(nothing.added)

        // もう流している泡の音は、自分で決めた音量のまま
        made.audio.bed = SoundBed(volume: 0.12)
        let own = TrendFinisher.finish(made, pick: pick(.poko), colors: true, pickedMusic: false)
        XCTAssertEqual(own.snapshot.audio.bed, SoundBed(volume: 0.12))
        XCTAssertNil(own.added?.bed)
    }

    /// 長い「最初の文字」は、言葉の途中で改行されない
    func testALongOpeningBreaksBetweenWords() throws {
        BundledFonts.registerAll()
        let canvas = CGSize(width: 1080, height: 1920)
        let title = "いちごのパフェを食べに"
        for style in TrendStyle.allCases {
            let opening = try XCTUnwrap(style.openingText(title, total: 20))
            let text = TextRenderer.brokenBetweenWords(opening, canvasSize: canvas)
            XCTAssertEqual(text.replacingOccurrences(of: "\n", with: ""), title, style.rawValue)
            let lines = text.components(separatedBy: "\n")
            if lines.count > 1 {
                XCTAssertTrue(["食べに", "パフェを食べに"].contains(lines.last ?? ""), "\(style.rawValue): \(lines)")
                // 描くときの折り返しは増えない(入れた改行の数だけになる)
                var broken = opening
                broken.text = text
                var single = opening
                single.text = lines.max { $0.count < $1.count } ?? ""
                let whole = try XCTUnwrap(TextRenderer.blockSize(for: broken, canvasSize: canvas)).height
                let one = try XCTUnwrap(TextRenderer.blockSize(for: single, canvasSize: canvas)).height
                XCTAssertLessThan(whole, one * (CGFloat(lines.count) + 0.4), style.rawValue)
            }
            let short = try XCTUnwrap(style.openingText("海の日", total: 20))
            XCTAssertEqual(TextRenderer.brokenBetweenWords(short, canvasSize: canvas), "海の日")
        }
        var typed = try XCTUnwrap(TrendStyle.cafe.openingText(title, total: 20))
        typed.text = "いちごの\nパフェを食べに行ってきたよ"
        XCTAssertEqual(TextRenderer.brokenBetweenWords(typed, canvasSize: canvas), typed.text, "自分で入れた改行はそのまま")
        let long = try XCTUnwrap(TrendStyle.cafe.openingText("夏休みに家族みんなでいちごのパフェを食べに行ってきた日の話", total: 20))
        XCTAssertGreaterThan(TextRenderer.brokenBetweenWords(long, canvasSize: canvas).components(separatedBy: "\n").count, 2)
        // 仕上げのときに入る
        let done = TrendFinisher.finish(snapshot([clip("a", seconds: 9)]), pick: pick(.cafe, title: title), colors: true, pickedMusic: false)
        XCTAssertTrue(done.snapshot.textClips.first?.text.contains("\n") == true)
    }

    /// 文字と字幕に使うフォントと音が、全部アプリに入っている
    func testFontsAndSoundsAreInTheApp() throws {
        BundledFonts.registerAll()
        for style in TrendStyle.allCases {
            let caption = style.captionStyle(from: SubtitleStyle())
            let opening = try XCTUnwrap(style.openingText("ためし", total: 20))
            for name in [caption.fontName, opening.style.fontName] {
                let name = try XCTUnwrap(name, style.rawValue)
                XCTAssertNotNil(UIFont(name: name, size: 20), "\(style.rawValue): \(name)")
            }
            for sound in [caption.sound, opening.sound].compactMap({ $0 }) {
                let url = try XCTUnwrap(sound.kind.url, sound.kind.rawValue)
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            }
            XCTAssertGreaterThanOrEqual(caption.sizeRatio, 0.04)
            XCTAssertLessThanOrEqual(opening.end, 20)
        }
        let bed = try XCTUnwrap(SoundBed().kind.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bed.path))
    }

    func testOpeningTextNeedsWordsAndRoom() throws {
        XCTAssertNil(TrendStyle.outing.openingText("  \n", total: 30))
        XCTAssertNil(TrendStyle.outing.openingText("海", total: 0.5))
        let short = try XCTUnwrap(TrendStyle.outing.openingText("海", total: 1.5))
        XCTAssertLessThanOrEqual(short.end, 1.5)
        let shown = SubtitleStyle()
        var translated = shown
        translated.displayMode = .translated
        XCTAssertEqual(TrendStyle.cafe.captionStyle(from: translated).displayMode, .translated)
    }

    // MARK: 泡の音

    func testBedCoversTheWholeVideoAndNoMore() throws {
        let file = URL(fileURLWithPath: "/tmp/bed.m4a")
        for total in [0.5, 3, 23.8, 24, 47.5, 61, 600] {
            let clips = SoundBed(volume: 0.4).clips(total: total) { _ in file }
            XCTAssertEqual(try XCTUnwrap(clips.first).start, 0)
            XCTAssertEqual(try XCTUnwrap(clips.last).end, total, accuracy: 0.01, "\(total) 秒")
            for (a, b) in zip(clips, clips.dropFirst()) {
                XCTAssertLessThan(b.start, a.end, "すき間を作らない")
                XCTAssertGreaterThan(b.start, a.start)
            }
            for item in clips {
                XCTAssertLessThanOrEqual(item.duration, 23.87)
                XCTAssertLessThanOrEqual(item.fadeIn + item.fadeOut, item.duration + 0.001)
                XCTAssertEqual(item.volume, 0.4, accuracy: 0.001)
            }
        }
        XCTAssertTrue(SoundBed(volume: 0).clips(total: 10) { _ in file }.isEmpty)
        XCTAssertTrue(SoundBed().clips(total: 0) { _ in file }.isEmpty)
        XCTAssertTrue(SoundBed().clips(total: .nan) { _ in file }.isEmpty)
        XCTAssertTrue(SoundBed().clips(total: 10) { _ in nil }.isEmpty)
    }

    func testBedIsSavedWithTheProject() throws {
        var saved = snapshot([])
        for bed in [nil, SoundBed(), SoundBed(volume: 0.12)] {
            saved.audio.bed = bed
            let data = try ProjectStore.projectFileData(from: saved)
            let opened = try XCTUnwrap(ProjectStore.snapshot(fromProjectFileData: data))
            XCTAssertEqual(opened.audio.bed, bed)
        }
        XCTAssertNil(SoundBed(storedKind: "rain-from-the-future", volume: 0.5))
        XCTAssertNil(SoundBed(storedKind: nil, volume: 0.5))
        XCTAssertEqual(SoundBed(storedKind: "bubbles", volume: nil), SoundBed())
        XCTAssertEqual(SoundBed(volume: .nan).volume, SoundBed.defaultVolume)
    }

    // MARK: 映っているもの

    func testSubjectsMatchWholeWords() {
        XCTAssertTrue(AutoEditSubject.food.matches("Ice_Cream"))
        XCTAssertTrue(AutoEditSubject.animal.matches("cat"))
        XCTAssertFalse(AutoEditSubject.animal.matches("cathedral"))
        XCTAssertFalse(AutoEditSubject.food.matches("teapot"))
        XCTAssertTrue(AutoEditSubject.scenery.matches("sunset_sunrise"))
        XCTAssertEqual(AutoEditSubject.food.presence(in: [("cake", 0.05)]), 0)
        XCTAssertEqual(AutoEditSubject.food.presence(in: [("cake", 0.9), ("table", 1)]), 1)
        XCTAssertEqual(AutoEditSubject.food.presence(in: [("dog", 0.9)]), 0)
        XCTAssertEqual(AutoEditSubject.food.presence(in: [("cake", .nan)]), 0)
        XCTAssertEqual(AutoEditSubject.food.presence(in: []), 0)
    }

    // MARK: 記録と作り直し

    func testRecordRemembersTheChoice() throws {
        var recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        XCTAssertEqual(recipe.trendPick, TrendPick())
        let old = try JSONEncoder().encode(recipe)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("trend"), "選んでいない作品の記録は、前の版と同じ形のまま")

        recipe.trendPick = pick(.pets, title: "おひるね", captions: false)
        let opened = try JSONDecoder().decode(AutoEditReport.Recipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(opened.trendPick, pick(.pets, title: "おひるね", captions: false))

        recipe.trend = "style-from-the-future"
        let unknown = try JSONDecoder().decode(AutoEditReport.Recipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertNil(unknown.trendPick.style, "知らない作り方は、選んでいないものとして開く")
    }

    /// 前に作った作品で別の作り方を選んだら、切る前の動画から作り直す
    func testRestartUsesTheOriginalButKeepsThePersonsSong() {
        let whole = clip("a", seconds: 60)
        let original = snapshot([whole])
        var piece = whole.duplicated()
        piece.startTime = 10
        piece.endTime = 12
        var present = snapshot([piece])
        present.canvas.aspect = .portrait9x16
        present.audio.bed = SoundBed()
        present.audio.bgmURL = URL(fileURLWithPath: "/tmp/picked.m4a")
        XCTAssertTrue(TrendFinisher.canRestart(from: original, present: present.clips))
        XCTAssertFalse(TrendFinisher.canRestart(from: original, present: present.clips + [clip("added", seconds: 4)]),
                       "あとから足した動画があれば、いまの作品から作る")

        let again = TrendFinisher.restart(from: original, present: present, added: .init(song: "picked.m4a", style: "poko", bed: true))
        XCTAssertEqual(again.clips, original.clips)
        XCTAssertNil(again.audio.bgmURL, "アプリが選んだ曲は選び直す")
        XCTAssertNil(again.audio.bed, "前の作り方の泡の音を引きつがない")
        XCTAssertEqual(again.canvas.aspect, .portrait9x16)

        let own = TrendFinisher.restart(from: original, present: present, added: .init(song: "other.m4a", style: "poko", bed: true))
        XCTAssertEqual(own.audio.bgmURL, present.audio.bgmURL, "自分で選んだ曲はそのまま")
        XCTAssertNil(own.audio.bed)

        // 前の版で作った作品・作り方を使わずに作った作品: 泡の音は自分で流したもの
        let plain = TrendFinisher.restart(from: original, present: present, added: nil)
        XCTAssertEqual(plain.audio.bgmURL, present.audio.bgmURL)
        XCTAssertEqual(plain.audio.bed, SoundBed())

        // 元の作品にあった曲を自分で外してあれば、作り直しても戻らない
        var withSong = original
        withSong.audio.bgmURL = URL(fileURLWithPath: "/tmp/mine.m4a")
        withSong.markers = [TimelineMarker(time: 1, fromBGM: true)]
        var silent = present
        silent.audio.bgmURL = nil
        let quiet = TrendFinisher.restart(from: withSong, present: silent, added: .init(style: "poko", bed: true))
        XCTAssertNil(quiet.audio.bgmURL)
        XCTAssertTrue(quiet.markers.isEmpty)
    }

    /// 作り方で作ったあとに動画を足して、もう一度作ったとき。「最初の作品」に、前の回にアプリが足したものが残らない
    func testTheFirstWorkHasNothingTheAppAdded() throws {
        var quiet = clip("a", seconds: 30)
        quiet.audio.volume = 0.8
        let original = snapshot([quiet])
        var built = original
        built.clips[0].endTime = 12
        built.clips[0].audio.lower(to: TrendStyle.poko.ambientLevel)
        built.audio.bgmURL = URL(fileURLWithPath: "/tmp/picked.m4a")
        let first = TrendFinisher.finish(built, pick: pick(.poko, title: "今日のおやつ"), colors: true, pickedMusic: true)
        let recipe = AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: [])
        var report = AutoEditReport(original: original, recipe: recipe)
        report.additions = first.added
        report.additions?.song = "picked.m4a"

        var start = first.snapshot
        start.clips.append(clip("b", seconds: 8))
        var second = AutoEditReport(original: start, recipe: recipe)
        second.inheritFirst(from: report)
        XCTAssertEqual(second.original.count, 2)
        XCTAssertEqual(second.original[0].textClips.count, 1, "この回を始めたときの作品は、そのまま")
        let clean = try XCTUnwrap(second.firstOriginal)
        XCTAssertEqual(clean.clips.map(\.name), ["a", "b"])
        XCTAssertTrue(clean.textClips.isEmpty)
        XCTAssertTrue(clean.clips.allSatisfy { $0.filter.isIdentity })
        XCTAssertNil(clean.audio.bed)
        XCTAssertNil(clean.audio.bgmURL)
        XCTAssertEqual(clean.clips[0].audio.volume, 0.8, accuracy: 0.001)

        // そのあとで別の作り方を選ぶ(2 回目は作り方を選んでいないので、文字も色も 1 回目のまま)
        second.additions = AutoEditReport.Additions.merged(nil, report.additions, in: start)
        XCTAssertTrue(TrendFinisher.canRestart(from: clean, present: start.clips))
        let again = TrendFinisher.restart(from: clean, present: start, added: second.additions, next: .cafe)
        let done = TrendFinisher.finish(again, pick: pick(.cafe, title: "パフェ"), colors: true, pickedMusic: false).snapshot
        XCTAssertEqual(done.textClips.map(\.text), ["パフェ"], "文字が 2 つ重ならない")
        XCTAssertTrue(done.clips.allSatisfy { $0.filter.adjustments == TrendStyle.cafe.color })
        XCTAssertEqual(done.clips[0].audio.volume, 0.8, accuracy: 0.001, "音を 2 回小さくしない")
        XCTAssertNil(done.audio.bed)
        XCTAssertNil(done.audio.bgmURL)
    }

    /// 泡の音の音量を自分で変えてあれば、次も泡の音を流す作り方ではそのまま使い、流さない作り方では外す
    func testBedVolumeChangedByHand() throws {
        let done = TrendFinisher.finish(snapshot([clip("a", seconds: 9)]), pick: pick(.poko), colors: true, pickedMusic: false)
        var louder = done.snapshot
        louder.audio.bed = SoundBed(volume: 0.55)
        XCTAssertEqual(TrendFinisher.removing(done.added, from: louder, next: .poko).audio.bed, SoundBed(volume: 0.55))
        XCTAssertNil(TrendFinisher.removing(done.added, from: louder, next: .cafe).audio.bed)
        XCTAssertNil(TrendFinisher.removing(done.added, from: louder).audio.bed)
        XCTAssertNil(TrendFinisher.removing(done.added, from: done.snapshot, next: .poko).audio.bed, "変えていなければ、仕上げで入れ直す")
        let other = AutoEditReport.Additions(style: "cafe")
        XCTAssertEqual(TrendFinisher.removing(other, from: louder, next: .cafe).audio.bed, SoundBed(volume: 0.55), "自分で流した泡の音は外さない")
        // 選び直したあとも、アプリが足した音として覚えている
        let base = TrendFinisher.restart(from: snapshot([clip("a", seconds: 9)]), present: louder, added: done.added, next: .poko)
        let again = TrendFinisher.finish(base, pick: pick(.poko), colors: true, pickedMusic: false)
        XCTAssertEqual(again.snapshot.audio.bed, SoundBed(volume: 0.55))
        XCTAssertEqual(AutoEditReport.Additions.merged(again.added, done.added, in: again.snapshot)?.bed, true)
    }

    /// 先頭の場面を戻しても、「最初の文字」は最初に 1 つだけ出る
    func testRestoringTheFirstSceneKeepsOneOpening() throws {
        let whole = clip("a", seconds: 30)
        let before = snapshot([whole])
        var piece = whole
        piece.startTime = 10
        piece.endTime = 20
        let done = TrendFinisher.finish(snapshot([piece]), pick: pick(.cafe, title: "パフェ"), colors: true, pickedMusic: false)
        let head = AutoEditScene(clipIndex: 0, clipID: whole.id, start: 0, end: 10)
        func restored(_ work: ProjectSnapshot, _ report: AutoEditReport) throws -> [TextClip] {
            let project = EditorProject()
            project.restore(work)
            XCTAssertEqual(try XCTUnwrap(project.restoreCutScene(head, from: report)), 0, accuracy: 0.01)
            XCTAssertEqual(project.layoutDuration, 20, accuracy: 0.05)
            return project.textClips
        }
        // 切る前の動画から作った作品
        var report = AutoEditReport(original: before)
        report.additions = done.added
        XCTAssertEqual(try restored(done.snapshot, report).map(\.start), [TrendStyle.openingStart])
        // できあがりから続けて作った作品。この回を始めたときの作品にも、同じ文字がある
        var started = before
        started.textClips = done.snapshot.textClips
        var next = AutoEditReport(original: started)
        next.additions = done.added
        XCTAssertEqual(try restored(done.snapshot, next).map(\.start), [TrendStyle.openingStart])
        // 自分で動かした文字は、ほかの文字と同じに、映像と一緒にずれる
        var moved = done.snapshot
        moved.textClips[0].start = 3
        let shifted = try restored(moved, report)
        XCTAssertEqual(try XCTUnwrap(shifted.first).start, 13, accuracy: 0.05)
    }

    /// 作品を取り込んで曲のファイル名が変わっても、アプリが選んだ曲だと分かる
    func testPickedSongIsKnownAfterItsFileIsRenamed() throws {
        var work = snapshot([])
        var report = AutoEditReport(original: snapshot([]))
        report.additions = .init(song: "picked.m4a", style: "poko")
        work.autoEditReport = report
        let data = try ProjectStore.rewritingMediaFileNames(inProjectFileData: ProjectStore.projectFileData(from: work),
                                                            mediaMapping: ["picked.m4a": "picked-2.m4a"], lutMapping: [:])
        let opened = try XCTUnwrap(ProjectStore.snapshot(fromProjectFileData: data))
        XCTAssertEqual(opened.autoEditReport?.additions, AutoEditReport.Additions(song: "picked-2.m4a", style: "poko"))
    }

    /// 元の動画から作り直せないとき(動画を足したあとなど)は、前の回に足したものだけを外してから、次の作り方で仕上げる
    func testSwitchingStylesDoesNotPileUp() throws {
        var quiet = clip("a", seconds: 5)
        quiet.audio.volume = 0.8
        let start = snapshot([quiet, clip("b", seconds: 5)], subtitles: [SubtitleCue(start: 0, end: 2, text: "おいしい")])
        var built = start
        built.clips[0].audio.lower(to: TrendStyle.poko.ambientLevel)
        built.audio.bgmURL = URL(fileURLWithPath: "/tmp/picked.m4a")
        built.audio.bgmName = "picked.m4a"
        built.markers = [TimelineMarker(time: 1, fromBGM: true)]
        built.textClips = [TextClip(text: "自分の文字", start: 3)]
        let first = TrendFinisher.finish(built, pick: pick(.poko, title: "今日のおやつ"), colors: true, pickedMusic: true)
        var added = try XCTUnwrap(first.added)
        added.song = "picked.m4a"

        let plain = TrendFinisher.removing(added, from: first.snapshot)
        XCTAssertEqual(plain.textClips.map(\.text), ["自分の文字"])
        XCTAssertNil(plain.audio.bgmURL, "アプリが選んだ曲は選び直す")
        XCTAssertNil(plain.audio.bed)
        XCTAssertTrue(plain.markers.isEmpty)
        XCTAssertTrue(plain.clips.allSatisfy { $0.filter.isIdentity })
        XCTAssertEqual(plain.clips[0].audio.volume, 0.8, accuracy: 0.001, "曲の下で小さくした音は、元の大きさに戻す")
        XCTAssertEqual(plain.clips[1].audio.volume, 1, accuracy: 0.001)

        let second = TrendFinisher.finish(plain, pick: pick(.cafe, title: "いちごのパフェ"), colors: true, pickedMusic: false).snapshot
        XCTAssertEqual(second.textClips.map(\.text), ["いちごのパフェ", "自分の文字"])
        XCTAssertEqual(second.clips[0].filter.adjustments, TrendStyle.cafe.color)
        XCTAssertEqual(second.subtitleStyle.fontName, TrendStyle.cafe.captionStyle(from: SubtitleStyle()).fontName)
        XCTAssertNil(second.audio.bed)
    }

    func testRemovingKeepsWhatThePersonChanged() throws {
        var made = snapshot([clip("a", seconds: 5), clip("b", seconds: 5)])
        made.audio.bgmURL = URL(fileURLWithPath: "/tmp/mine.m4a")
        var done = TrendFinisher.finish(made, pick: pick(.poko, title: "おやつ"), colors: true, pickedMusic: false)
        done.snapshot.clips[1].filter.adjustments.saturation = 0.3
        for i in done.snapshot.clips.indices { done.snapshot.clips[i].audio.lower(to: TrendStyle.poko.ambientLevel) }
        done.snapshot.clips[0].audio.volume = 0.6
        let plain = TrendFinisher.removing(done.added, from: done.snapshot, keepsEditedOpening: true)
        XCTAssertTrue(plain.textClips.isEmpty, "出したままの文字は外す")
        XCTAssertEqual(plain.audio.bgmURL, made.audio.bgmURL)
        XCTAssertEqual(plain.clips[1].filter.adjustments.saturation, 0.3)
        XCTAssertEqual(plain.clips[0].audio.volume, 0.6, accuracy: 0.001, "自分で変えた音量は残す")
        XCTAssertEqual(plain.clips[1].audio.volume, 1, accuracy: 0.001)

        // 出る時刻や長さだけ変えた文字は「出したまま」。言葉や見た目を直した文字は、新しい文字を出すときだけ入れ替える
        done.snapshot.textClips[0].start = 2
        done.snapshot.textClips[0].duration = 1
        XCTAssertTrue(TrendFinisher.removing(done.added, from: done.snapshot, keepsEditedOpening: true).textClips.isEmpty)
        done.snapshot.textClips[0].text = "おやつの時間"
        XCTAssertEqual(TrendFinisher.removing(done.added, from: done.snapshot, keepsEditedOpening: true).textClips.map(\.text), ["おやつの時間"])
        XCTAssertTrue(TrendFinisher.removing(done.added, from: done.snapshot).textClips.isEmpty)
        XCTAssertEqual(TrendFinisher.removing(nil, from: done.snapshot), done.snapshot, "記録の無い作品には何もしない")
    }

    /// 手直しを守る直しで始まりの場面が切られても、「最初の文字」は最初に出る
    func testOpeningStaysAtTheStart() throws {
        let done = TrendFinisher.finish(snapshot([clip("a", seconds: 9)]), pick: pick(.outing, title: "海まで"), colors: true, pickedMusic: false)
        let id = try XCTUnwrap(done.added?.opening)
        var shorter = done.snapshot
        shorter.textClips = []
        shorter.clips[0].endTime = 2
        let kept = TrendFinisher.keepingOpening(done.added, of: done.snapshot, in: shorter)
        XCTAssertEqual(kept.textClips.map(\.id), [id])
        XCTAssertEqual(try XCTUnwrap(kept.textClips.first).start, TrendStyle.openingStart, accuracy: 0.001)
        XCTAssertLessThanOrEqual(try XCTUnwrap(kept.textClips.first).end, 2.001)
        // 途中へ動いていたら、最初に戻す(2 つにはならない)
        var moved = done.snapshot
        moved.textClips[0].start = 5
        XCTAssertEqual(TrendFinisher.keepingOpening(done.added, of: done.snapshot, in: moved).textClips.map(\.start), [TrendStyle.openingStart])
        // 長さだけ変えてあれば、その長さのまま
        var longer = done.snapshot
        longer.textClips[0].duration = 4
        XCTAssertEqual(try XCTUnwrap(TrendFinisher.keepingOpening(done.added, of: longer, in: moved).textClips.first).duration, 4, accuracy: 0.001)

        // 自分で直した文字・動かした文字は、組み立てにまかせる
        var edited = done.snapshot
        edited.textClips[0].text = "海まで行ってきた"
        XCTAssertTrue(TrendFinisher.keepingOpening(done.added, of: edited, in: shorter).textClips.isEmpty)
        var later = done.snapshot
        later.textClips[0].start = 4
        XCTAssertTrue(TrendFinisher.keepingOpening(done.added, of: later, in: shorter).textClips.isEmpty)
        XCTAssertEqual(TrendFinisher.keepingOpening(nil, of: done.snapshot, in: shorter), shorter)
    }

    func testAdditionsCarryOverToTheNextRound() throws {
        let done = TrendFinisher.finish(snapshot([clip("a", seconds: 9)]), pick: pick(.poko, title: "おやつ"), colors: true, pickedMusic: false)
        var before = try XCTUnwrap(done.added)
        before.song = "picked.m4a"
        var present = done.snapshot
        present.audio.bgmURL = URL(fileURLWithPath: "/tmp/picked.m4a")
        typealias Additions = AutoEditReport.Additions
        // クリップ 1 つの編集・作り方を選ばない直しでは、全部まだ残っている
        XCTAssertEqual(Additions.merged(nil, before, in: present), before)
        // 自分で曲を変えて、文字と泡の音を消したら、その分は数えない
        present.audio.bgmURL = URL(fileURLWithPath: "/tmp/mine.m4a")
        present.audio.bed = nil
        present.textClips = []
        XCTAssertEqual(Additions.merged(nil, before, in: present), Additions(style: "poko"))
        // 次の作り方で仕上げたら、その回のもの
        let next = TrendFinisher.finish(snapshot([clip("a", seconds: 9)]), pick: pick(.cafe), colors: true, pickedMusic: false)
        XCTAssertEqual(Additions.merged(next.added, before, in: next.snapshot), Additions(style: "cafe"))
        // 文字を出さない作り方に替えても、自分で直して残した文字は覚えておく(忘れると、次に文字を出すとき 2 つ重なる)
        var edited = done.snapshot
        edited.textClips[0].text = "おやつの時間"
        let base = TrendFinisher.removing(before, from: edited, next: .cafe, keepsEditedOpening: true)
        let silent = TrendFinisher.finish(base, pick: pick(.cafe), colors: true, pickedMusic: false)
        XCTAssertEqual(silent.snapshot.textClips.map(\.text), ["おやつの時間"])
        let kept = try XCTUnwrap(Additions.merged(silent.added, before, in: silent.snapshot))
        XCTAssertTrue(TrendFinisher.removing(kept, from: silent.snapshot, next: .poko).textClips.isEmpty)
        let stays = TrendFinisher.removing(kept, from: silent.snapshot, next: .poko, keepsEditedOpening: true)
        XCTAssertEqual(stays.textClips.map(\.text), ["おやつの時間"])
        XCTAssertNil(Additions.merged(nil, nil, in: present))
        XCTAssertNil(Additions.merged(Additions(), nil, in: snapshot([])))
    }

    /// 曲の下で小さくした音は、何度作り直しても 1 回分だけ小さくする。自分で変えた音量は、そこから小さくする
    func testSoundUnderMusicIsLoweredOnlyOnce() throws {
        var sound = ClipAudioSettings()
        sound.volume = 0.8
        sound.lower(to: 0.25)
        XCTAssertEqual(sound.volume, 0.2, accuracy: 0.001)
        sound.lower(to: 0.25)
        XCTAssertEqual(sound.volume, 0.2, accuracy: 0.001, "作り直すたびに小さくなる")
        sound.lower(to: 0.5)
        XCTAssertEqual(sound.volume, 0.4, accuracy: 0.001, "別の作り方では、元の音量からその分だけ")
        sound.lower(to: 1)
        XCTAssertEqual(sound.volume, 0.4, accuracy: 0.001, "手直しを守るときは変えない")

        // 保存して開き直しても、元の音量を覚えている
        var work = snapshot([clip("a", seconds: 5)])
        work.clips[0].audio = sound
        let opened = try XCTUnwrap(ProjectStore.snapshot(fromProjectFileData: ProjectStore.projectFileData(from: work)))
        var again = try XCTUnwrap(opened.clips.first).audio
        XCTAssertEqual(again.volume, 0.4, accuracy: 0.001)
        again.undoLowering()
        XCTAssertEqual(again.volume, 0.8, accuracy: 0.001)
        XCTAssertNil(again.ownVolume)

        // 自分で変えた音量は、元に戻さない
        sound.volume = 0.6
        sound.undoLowering()
        XCTAssertEqual(sound.volume, 0.6, accuracy: 0.001)
        sound.lower(to: 0.5)
        XCTAssertEqual(sound.volume, 0.3, accuracy: 0.001)
    }

    /// カットした場面を戻すとき、残っている場面に合わせて小さくした音も、次に作り直すときにもう一度小さくしない
    func testRestoredSceneIsNotLoweredAgain() throws {
        let whole = clip("a", seconds: 30)
        var piece = whole
        piece.startTime = 10
        piece.endTime = 20
        piece.audio.lower(to: 0.25)
        let project = EditorProject()
        project.restore(snapshot([piece]))
        let head = AutoEditScene(clipIndex: 0, clipID: whole.id, start: 0, end: 10)
        XCTAssertNotNil(project.restoreCutScene(head, from: AutoEditReport(original: snapshot([whole]))))
        XCTAssertEqual(project.clips.count, 2)
        for clip in project.clips {
            var sound = clip.audio
            XCTAssertEqual(sound.volume, 0.25, accuracy: 0.001)
            sound.lower(to: 0.25)
            XCTAssertEqual(sound.volume, 0.25, accuracy: 0.001)
        }
    }

    /// 「こだわり設定」で自分で変えた所は、作り方を選び直しても残る
    func testManualSettingsSurviveChoosingAStyleAgain() {
        let before = TrendStyle.outing.applying(to: AutoEditSettings())
        var after = before
        after.addTransitions = false
        after.applyLook = false
        after.pace = .slow
        let again = TrendStyle.outing.applying(to: AutoEditSettings(), keeping: [(previous: before, current: after)])
        XCTAssertFalse(again.addTransitions)
        XCTAssertFalse(again.applyLook)
        XCTAssertEqual(again.pace, .slow)
        XCTAssertEqual(again.storyOrder, before.storyOrder, "変えていない所は、作り方の値")

        // 作り方を選ぶ前に選んだスタイルは、作り方のほうが勝つ
        var byHand = AutoEditSettings()
        byHand.style = .howto
        byHand.preferFaces = false
        let chosen = TrendStyle.poko.applying(to: byHand, keeping: [(previous: AutoEditSettings(), current: byHand)])
        XCTAssertEqual(chosen.style, TrendStyle.poko.base)
        XCTAssertFalse(chosen.preferFaces)
        XCTAssertEqual(TrendStyle.pets.applying(to: AutoEditSettings(), keeping: []), TrendStyle.pets.applying(to: AutoEditSettings()))
    }

    // MARK: 通しで作る

    /// できあがりにもう一度おまかせ編集をかけても、話していない場面の音がさらに小さくならない
    func testQuietScenesAreNotLoweredTwice() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let music = try await FootageLibrary.shared.musicFile()
        let input = try await AutoEditHarness.loadInput(urls: [urls[4], urls[5]], bgmURL: music)
        let clips = input.snapshot.clips
        var settings = AutoEditSettings()
        settings.style = .vlog
        settings.addTitleCard = false
        settings.addTransitions = false
        settings.useBGMBeats = false
        // 2 本とも、音のない所
        let shots = [AutoEditShotHint(clipID: clips[0].id, start: 7, end: 11),
                     AutoEditShotHint(clipID: clips[1].id, start: 1, end: 5)]
        settings.targetDuration = 8
        settings.planHints = AutoEditPlanHints(shots: shots, exclusiveShots: true)
        let once = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: [], progress: nil)
        let level = try XCTUnwrap(once.clips.first).audio.volume
        XCTAssertLessThan(level, 0.5, "曲の下で、話していない場面の音を小さくしていない")

        settings.targetDuration = 0
        settings.planHints = nil
        let twice = try await AutoEditor.build(snapshot: once, settings: settings, highlights: [], progress: nil)
        XCTAssertFalse(twice.clips.isEmpty)
        for clip in twice.clips { XCTAssertEqual(clip.audio.volume, level, accuracy: 0.001) }

        // 「流行りの作り方」では、元の音量からその作り方の分だけ
        var hints = AutoEditPlanHints()
        TrendStyle.cafe.apply(to: &hints, pace: .normal)
        settings.planHints = hints
        let cafe = try await AutoEditor.build(snapshot: once, settings: settings, highlights: [], progress: nil)
        XCTAssertFalse(cafe.clips.isEmpty)
        for clip in cafe.clips { XCTAssertEqual(clip.audio.volume, TrendStyle.cafe.ambientLevel, accuracy: 0.001) }
    }

    /// 合成した動画 2 本で、組み立てから仕上げ・再生の準備まで通す
    @MainActor
    func testWholeEdit() async throws {
        let urls = try await FootageLibrary.shared.shortSet()
        let input = try await AutoEditHarness.loadInput(urls: Array(urls.prefix(2)), bgmURL: nil)
        for style in [TrendStyle.poko, .cafe] {
            var settings = style.applying(to: AutoEditSettings())
            settings.targetDuration = style.automaticTarget(footage: input.footageSeconds)
            settings.applyLook = false
            var hints = AutoEditPlanHints()
            style.apply(to: &hints, pace: settings.pace)
            settings.planHints = hints
            let built = try await AutoEditor.build(snapshot: input.snapshot, settings: settings, highlights: nil, progress: nil)
            var spoken = built
            spoken.subtitles = [SubtitleCue(start: 0.5, end: 1.5, text: "おいしい"), SubtitleCue(start: 2, end: 3, text: "また来たい")]
            let done = TrendFinisher.finish(spoken, pick: pick(style, title: "ためし"), colors: true, pickedMusic: false).snapshot
            let total = CompositionBuilder.totalDuration(for: done)
            XCTAssertGreaterThan(total, 4, style.rawValue)
            XCTAssertLessThan(total, settings.targetDuration * 1.6 + 5, style.rawValue)

            let playable = try await CompositionBuilder.build(done, purpose: .preview)
            let sound = playable.composition.tracks(withMediaType: .audio).map { $0.timeRange.end.seconds }.max() ?? 0
            XCTAssertLessThanOrEqual(sound, total + 0.2, "音が動画より長くならない")
        }
    }
}
