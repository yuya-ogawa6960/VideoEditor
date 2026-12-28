import CoreGraphics
import XCTest
@testable import VideoEditor

/// おまかせ編集の会話が、動画と値段に当てはめる所(文の読み取りは AutoEditChatTests、画面の通しは AutoEditChatFlowTests)
final class AutoEditChatProjectTests: XCTestCase {
    private typealias Touch = AutoEditChat.Touch

    private func clip(_ name: String, seconds: Double, from: Double = 0, to: Double? = nil) -> Clip {
        var clip = Clip(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: seconds,
                        naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                        hasAudio: true, thumbnail: nil, name: name)
        clip.startTime = from
        clip.endTime = to ?? seconds
        return clip
    }

    private func snapshot(_ clips: [Clip], subtitles: [SubtitleCue] = []) -> ProjectSnapshot {
        ProjectSnapshot(clips: clips, subtitles: subtitles, subtitleStyle: SubtitleStyle.starter,
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    private func sound(_ name: String, isMusic: Bool, volume: Float) -> NarrationClip {
        var clip = NarrationClip(url: URL(fileURLWithPath: "/tmp/\(name).m4a"), name: name, start: 0, duration: 8)
        clip.isMusic = isMusic
        clip.volume = volume
        return clip
    }

    /// 曲(BGM と 2 曲目)と、ナレーションのある動画
    private func withMusic(_ clips: [Clip]) -> ProjectSnapshot {
        var made = snapshot(clips)
        made.audio.bgmURL = URL(fileURLWithPath: "/tmp/bgm.m4a")
        made.audio.bgmName = "曲"
        made.audio.bgmVolume = 0.5
        made.narration = [sound("second", isMusic: true, volume: 0.5), sound("voice", isMusic: false, volume: 1)]
        return made
    }

    // MARK: 明るさ・音・形

    func testColorsChangeOnEveryClipAndStopAtTheLimit() {
        let before = snapshot([clip("a", seconds: 5), clip("b", seconds: 5)])
        let brighter = Touch.brighter.apply(to: before)
        XCTAssertEqual(brighter.clips.map(\.filter.adjustments.exposure), [0.3, 0.3])
        XCTAssertEqual(Touch.darker.apply(to: brighter).clips[0].filter.adjustments.exposure, 0, accuracy: 0.0001)

        var bright = before
        for _ in 0..<10 { bright = Touch.brighter.apply(to: bright) }
        XCTAssertEqual(bright.clips[1].filter.adjustments.exposure, 2, accuracy: 0.0001)
        // 同じままなら「これ以上は変えられません」と言う
        XCTAssertEqual(Touch.brighter.apply(to: bright), bright)

        let mono = Touch.mono.apply(to: before)
        XCTAssertEqual(mono.clips.map(\.filter.adjustments.saturation), [0, 0])
        XCTAssertEqual(Touch.mono.apply(to: mono), mono)
        XCTAssertGreaterThan(Touch.vivid.apply(to: before).clips[0].filter.adjustments.saturation, 1)
    }

    func testMusicIsChangedWithoutTheVoice() {
        let before = withMusic([clip("a", seconds: 5)])
        let lower = Touch.quieterMusic.apply(to: before)
        XCTAssertEqual(lower.audio.bgmVolume, 0.3, accuracy: 0.0001)
        XCTAssertEqual(lower.narration[0].volume, 0.3, accuracy: 0.0001)
        XCTAssertEqual(lower.narration[1].volume, 1, accuracy: 0.0001)
        XCTAssertEqual(lower.clips, before.clips)
        XCTAssertEqual(Touch.louderMusic.apply(to: before).audio.bgmVolume, 0.75, accuracy: 0.0001)

        // 曲が無いときは何も変わらず、そう伝える
        let silent = snapshot([clip("a", seconds: 5)])
        XCTAssertEqual(Touch.quieterMusic.apply(to: silent), silent)
        XCTAssertEqual(Touch.quieterMusic.unchanged(hasMusic: false), String(localized: "曲は入っていません。"))
    }

    func testVoiceIsRaisedOnlyWhereItIsHeard() {
        var muted = clip("b", seconds: 5)
        muted.isMuted = true
        let before = withMusic([clip("a", seconds: 5), muted])
        let louder = Touch.louderVoice.apply(to: before)
        XCTAssertEqual(louder.clips[0].audio.volume, 1.4, accuracy: 0.0001)
        XCTAssertEqual(louder.clips[1].audio.volume, 1, accuracy: 0.0001)
        XCTAssertEqual(louder.audio.bgmVolume, 0.4, accuracy: 0.0001)
        // 記録してあるものを付け直すときは、曲の大きさに触らない(いまの動画から写してある)
        let again = Touch.louderVoice.apply(to: before, onlyClips: true)
        XCTAssertEqual(again.clips[0].audio.volume, 1.4, accuracy: 0.0001)
        XCTAssertEqual(again.audio, before.audio)
        XCTAssertEqual(again.narration, before.narration)

        let quieter = Touch.quieter.apply(to: before)
        XCTAssertEqual(quieter.clips[0].audio.volume, 0.7, accuracy: 0.0001)
        XCTAssertEqual(quieter.audio.bgmVolume, 0.35, accuracy: 0.0001)
    }

    func testMuteLeavesTheMusic() {
        let before = withMusic([clip("a", seconds: 5), clip("b", seconds: 5)])
        let after = Touch.mute.apply(to: before)
        XCTAssertTrue(after.clips.allSatisfy(\.isMuted))
        XCTAssertEqual(after.audio, before.audio)
        XCTAssertEqual(after.narration, before.narration)
        XCTAssertEqual(Touch.mute.apply(to: after), after)
    }

    func testShapeChangesTheCanvasOnly() {
        let before = snapshot([clip("a", seconds: 5)])
        let after = Touch.shape(.square).apply(to: before)
        XCTAssertEqual(after.canvas.aspect, .square)
        XCTAssertEqual(after.clips, before.clips)
        XCTAssertEqual(Touch.shape(.square).apply(to: after), after)
    }

    func testRemovingMusicKeepsTheNarration() {
        var before = withMusic([clip("a", seconds: 5)])
        before.markers = [TimelineMarker(time: 1, fromBGM: true), TimelineMarker(time: 2)]
        let after = EditMusic.removed(from: before)
        XCTAssertFalse(EditMusic.hasMusic(after))
        XCTAssertEqual(after.narration.map(\.name), ["voice"])
        XCTAssertEqual(after.markers.map(\.time), [2])
        XCTAssertEqual(after.clips, before.clips)
    }

    // MARK: タイトル

    func testTitleIsAddedReplacedAndRemoved() {
        let settings = AutoEditSettings()
        let plain = snapshot([clip("a", seconds: 10)])
        let titled = AutoEditChat.titled(plain, .set("夏の思い出"), settings: settings, opening: nil)
        XCTAssertEqual(titled.titleCards.map(\.title), ["夏の思い出"])
        XCTAssertEqual(titled.titleCards.first?.start, 0)
        XCTAssertEqual(titled.clips, plain.clips)

        var chapters = titled
        chapters.titleCards.append(TitleCard(start: 5, heading: "第2章", title: "帰り道"))
        XCTAssertEqual(AutoEditChat.titled(chapters, .set("冬の旅"), settings: settings, opening: nil).titleCards.map(\.title), ["冬の旅", "帰り道"])
        // 途中の章の題名は消さない
        XCTAssertEqual(AutoEditChat.titled(chapters, .remove, settings: settings, opening: nil).titleCards.map(\.title), ["帰り道"])
        XCTAssertEqual(AutoEditChat.titled(plain, .remove, settings: settings, opening: nil), plain)
        XCTAssertEqual(AutoEditChat.titled(titled, .unclear, settings: settings, opening: nil), titled)
    }

    /// 「流行りの作り方」で出した最初の文字があれば、もう 1 つ題名を重ねずに、その文字を替える
    func testTitleReplacesTheOpeningOfAStyle() {
        let plain = snapshot([clip("a", seconds: 10)])
        let opening = TextClip(text: "おでかけ", start: 0), note = TextClip(text: "メモ", start: 4)
        var trendy = plain
        trendy.textClips = [opening, note]

        let changed = AutoEditChat.titled(trendy, .set("海の日"), settings: AutoEditSettings(), opening: opening.id)
        XCTAssertEqual(changed.textClips.map { $0.text.replacingOccurrences(of: "\n", with: "") }, ["海の日", "メモ"])
        XCTAssertTrue(changed.titleCards.isEmpty)
        XCTAssertEqual(AutoEditChat.titled(trendy, .remove, settings: AutoEditSettings(), opening: opening.id).textClips.map(\.text), ["メモ"])
    }

    /// 元の動画から作り直しても、同じタイトルで作る。出した文字を替えたときは、題名のカードを重ねない
    func testTitlesAreRemembered() {
        var settings = AutoEditSettings()
        var trend = TrendPick(style: .cafe, title: "おでかけ")
        AutoEditChat.remember(.set("海の日"), replacesOpening: true, settings: &settings, trend: &trend)
        XCTAssertEqual(trend.title, "海の日")
        XCTAssertFalse(settings.addTitleCard)
        XCTAssertEqual(settings.titleText, "")

        AutoEditChat.remember(.set("冬の旅"), replacesOpening: false, settings: &settings, trend: &trend)
        XCTAssertEqual(trend.title, "海の日")
        XCTAssertTrue(settings.addTitleCard)
        XCTAssertEqual(settings.titleText, "冬の旅")

        let (same, kept) = (settings, trend)
        AutoEditChat.remember(.unclear, replacesOpening: false, settings: &settings, trend: &trend)
        XCTAssertEqual(settings, same)
        XCTAssertEqual(trend, kept)

        AutoEditChat.remember(.remove, replacesOpening: false, settings: &settings, trend: &trend)
        XCTAssertEqual(trend.title, "")
        XCTAssertFalse(settings.addTitleCard)
    }

    /// 会話で替えた「最初の文字」は、そのあとの直しでも、始まりに出し続ける。自分で直した文字は、自分のものとして扱う
    func testAReplacedOpeningStaysTheOpening() {
        var movie = snapshot([clip("a", seconds: 20)])
        movie.textClips = [TextClip(text: "おでかけ", start: TrendStyle.openingStart, duration: 2.5)]
        let opening = movie.textClips[0]
        let added = AutoEditReport.Additions(opening: opening.id, openingMark: VM4Baseline.mark(opening))
        let changed = AutoEditChat.titled(movie, .set("海の日"), settings: AutoEditSettings(), opening: opening.id)
        XCTAssertNil(added.untouchedOpening(in: changed))
        let next = added.followingOpening(from: movie, to: changed)
        XCTAssertEqual(next.untouchedOpening(in: changed)?.text.filter { !$0.isWhitespace }, "海の日")
        XCTAssertEqual(TrendFinisher.keepingOpening(next, of: changed, in: snapshot([clip("a", seconds: 8)])).textClips.count, 1)

        var edited = movie
        edited.textClips[0].text = "自分で書いた文字"
        let again = AutoEditChat.titled(edited, .set("海の日"), settings: AutoEditSettings(), opening: opening.id)
        XCTAssertEqual(added.followingOpening(from: edited, to: again), added)
        // 消したら、覚えていた印はそのまま(もう無い文字なので、出したままとは見なさない)
        let none = AutoEditChat.titled(movie, .remove, settings: AutoEditSettings(), opening: opening.id)
        XCTAssertNil(added.followingOpening(from: movie, to: none).untouchedOpening(in: none))
    }

    /// 始まりの場面を切っても、始まりのタイトルは、始まりに元の長さで出す。途中の題名は動かさない
    func testTheOpeningTitleStaysAtTheStart() {
        var before = snapshot([clip("a", seconds: 10)])
        before.titleCards = [TitleCard(start: 0, heading: "", title: "夏の思い出"), TitleCard(start: 5, heading: "", title: "帰り道")]
        before.titleCards[0].duration = 3
        var after = snapshot([clip("a", seconds: 6)])
        var later = before.titleCards[1]
        later.start = 1
        after.titleCards = [later]
        let kept = TrendFinisher.keepingOpeningCards(of: before, in: after)
        XCTAssertEqual(kept.titleCards.map(\.title), ["夏の思い出", "帰り道"])
        XCTAssertEqual(kept.titleCards.map(\.start), [0, 1])
        XCTAssertEqual(kept.titleCards.first?.duration, 3)
        // 短い動画では、動画より長く出さない
        XCTAssertEqual(TrendFinisher.keepingOpeningCards(of: before, in: snapshot([clip("a", seconds: 2)])).titleCards.map(\.duration), [2])
        // 始まりに題名が無ければ、何もしない
        before.titleCards.removeFirst()
        XCTAssertEqual(TrendFinisher.keepingOpeningCards(of: before, in: after), after)
    }

    // MARK: できあがりの下に出す結果

    /// 直しのときは、その回に頼まれたことだけを出す(「BGMなし」とだけ頼んだのに、「目標 1 分」や「テンポよく」を並べない)
    func testAFollowUpShowsOnlyWhatWasAsked() {
        let movie = snapshot([clip("a", seconds: 20), clip("b", seconds: 20)])
        var before = AutoEditSettings()
        before.pace = .fast
        before.automaticLength = false
        before.targetDuration = 40
        before.wantsMusic = true
        before.addTitleCard = true
        var asked = before
        asked.wantsMusic = false
        func names(_ before: AutoEditSettings?, asksLength: Bool) -> [String] {
            AutoEditFreeVerification.evaluate(original: movie, output: movie, settings: asked, keeps: [], wish: "", reading: AutoEditOrder.Reading(),
                                              before: before, asksLength: asksLength).map(\.request)
        }
        XCTAssertEqual(names(before, asksLength: false), [String(localized: "BGMなし")])
        XCTAssertEqual(names(before, asksLength: true).count, 2)
        // 最初に作るときは、全部
        XCTAssertEqual(names(nil, asksLength: true).count, 4)
    }

    func testShortfallIsToldOnlyWhenItIsLarge() {
        XCTAssertNil(AutoEditChat.shortfall(asked: 60, actual: 58))
        XCTAssertNil(AutoEditChat.shortfall(asked: 15, actual: 13.5))
        XCTAssertNotNil(AutoEditChat.shortfall(asked: 60, actual: 55))
        XCTAssertNotNil(AutoEditChat.shortfall(asked: 25, actual: 22.5))
        XCTAssertNil(AutoEditChat.shortfall(asked: 60, actual: 90))
        XCTAssertNil(AutoEditChat.shortfall(asked: 0, actual: 30))
        let asked = AutoEditOrder.durationText(120), actual = AutoEditOrder.durationText(25)
        XCTAssertEqual(AutoEditChat.shortfall(asked: 120, actual: 25.3), String(localized: "\(asked)には届かず、\(actual)です。"))
    }

    // MARK: 時刻と場面

    /// 「5秒から12秒を切って」は、できあがりの時刻。速さを変えたクリップでは、元の動画の倍の長さになる
    func testTimesBecomePlacesInTheOriginal() throws {
        var fast = clip("fast", seconds: 20)
        fast.speed = 2
        let slow = clip("slow", seconds: 10, from: 1)
        let movie = snapshot([fast, slow])
        let total = CompositionBuilder.totalDuration(for: movie)
        XCTAssertEqual(total, 19, accuracy: 0.01)

        let middle = AutoEditChat.hints(for: [.between(5, 12)], in: movie)
        XCTAssertEqual(middle.map(\.clipID), [fast.id, slow.id])
        guard middle.count == 2 else { return }
        XCTAssertEqual(middle[0].start, 10, accuracy: 0.05)
        XCTAssertEqual(middle[0].end, 20, accuracy: 0.05)
        XCTAssertEqual(middle[1].start, 1, accuracy: 0.05)
        XCTAssertEqual(middle[1].end, 3, accuracy: 0.05)

        let end = try XCTUnwrap(AutoEditChat.hints(for: [.last(3)], in: movie).first)
        XCTAssertEqual(end.start, 7, accuracy: 0.05)
        XCTAssertEqual(end.end, 10, accuracy: 0.05)
        // 全部を切ることになる頼みは、しない
        XCTAssertTrue(AutoEditChat.hints(for: [.first(60)], in: movie).isEmpty)
    }

    /// AI に見せる「いまの並び」は、元の動画の秒。あとから足した動画は入れない
    func testPresentCutPointsIntoTheOriginal() {
        let a = clip("a", seconds: 30), b = clip("b", seconds: 30)
        var late = a.duplicated()
        late.startTime = 12
        late.endTime = 18
        var early = b.duplicated()
        early.startTime = 2
        early.endTime = 6
        let shots = AutoEditChat.presentCut([early, clip("added", seconds: 4), late], in: [a, b])
        XCTAssertEqual(shots, [AutoEditShotHint(clipID: b.id, start: 2, end: 6), AutoEditShotHint(clipID: a.id, start: 12, end: 18)])
    }

    /// 作り直すとクリップの印は変わるので、使っている所と見た目で「変わった所はありませんでした」を決める
    func testSameMovieIsToldApartFromAChangedOne() {
        let source = clip("a", seconds: 20)
        let before = snapshot([source], subtitles: [SubtitleCue(start: 0, end: 2, text: "こんにちは")])
        var same = before
        var copy = source.duplicated()
        copy.startTime = 0.02
        same.clips = [copy]
        XCTAssertTrue(AutoEditChat.looksSame(before, same))

        var shorter = before
        shorter.clips[0].endTime = 15
        var bright = before
        bright.clips[0].filter.adjustments.exposure = 0.3
        var reworded = before
        reworded.subtitles[0].text = "こんばんは"
        var titled = before
        titled.titleCards = [TitleCard(start: 0, heading: "", title: "題名")]
        for other in [shorter, bright, reworded, titled] { XCTAssertFalse(AutoEditChat.looksSame(before, other)) }
    }

    // MARK: 元に戻す

    /// この画面でしたことだけを戻せるように、積んだ回数を数える。記録は 50 個までしか残らないので、残りの数では数えられない
    func testHistoryCountsStepsBeyondItsLimit() {
        let project = EditorProject()
        project.restore(snapshot([clip("a", seconds: 100)]))
        let history = EditorHistory()
        XCTAssertEqual(history.steps, 0)
        for step in 1...60 {
            history.record(project)
            project.clips[0].endTime = 100 - Double(step)
        }
        XCTAssertEqual(history.steps, 60)
        history.undo(project)
        XCTAssertEqual(history.steps, 59)
        XCTAssertEqual(project.clips[0].endTime, 41, accuracy: 0.001)
        history.redo(project)
        XCTAssertEqual(history.steps, 60)
        XCTAssertEqual(project.clips[0].endTime, 40, accuracy: 0.001)

        // 開いて閉じただけの記録は、数に入れない
        history.record(project)
        history.record(project)
        XCTAssertEqual(history.steps, 61)
        history.discardLastIfUnchanged(project)
        XCTAssertEqual(history.steps, 60)
    }

    // MARK: 長くする

    /// 25 か所を切った動画。「長くして」は少しだけ、「1分半にして」は言われた長さまで、「全部使って」は全部戻す
    func testLengtheningStopsAtTheAskedLength() async throws {
        let source = clip("long", seconds: 100)
        let pieces = (0..<25).map { index -> Clip in
            var piece = source.duplicated()
            piece.startTime = Double(index) * 4
            piece.endTime = piece.startTime + 2
            return piece
        }
        var report = AutoEditReport(original: snapshot([source]),
                                    recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
        report.fillReasons(current: pieces)
        var current = snapshot(pieces)
        current.autoEditReport = report

        func length(_ seconds: Double?) async throws -> Double {
            let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: seconds)
            return CompositionBuilder.totalDuration(for: try XCTUnwrap(made).snapshot)
        }
        let little = try await length(nil), asked = try await length(40), all = try await length(.infinity)
        XCTAssertEqual(little, 65, accuracy: 1.1)
        XCTAssertEqual(asked, 90, accuracy: 1.1)
        XCTAssertEqual(all, 100, accuracy: 0.5)
    }

    /// 残した所だけの動画と、その記録
    private func edited(_ pieces: [Clip], from sources: [Clip]) -> ProjectSnapshot {
        var report = AutoEditReport(original: snapshot(sources),
                                    recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
        report.fillReasons(current: pieces)
        var made = snapshot(pieces)
        made.autoEditReport = report
        return made
    }

    /// 長い素材から少しだけ残した動画も、言われた長さになる(前は、1 か所戻した所で止まることがあった)
    func testLengtheningFromLongFootageReachesTheAskedLength() async throws {
        let a = clip("a", seconds: 1400), b = clip("b", seconds: 1000)
        var one = a, two = a.duplicated(), three = b
        (one.startTime, one.endTime) = (100, 120)
        (two.startTime, two.endTime) = (700, 710)
        (three.startTime, three.endTime) = (300, 330)
        let current = edited([one, two, three], from: [a, b])
        for more in [30.0, 60, 300] {
            let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: more)
            let result = try XCTUnwrap(made).snapshot
            XCTAssertEqual(CompositionBuilder.totalDuration(for: result), 60 + more, accuracy: 1.1, "\(more)")
            // 残してあった所は、少しも減らない
            for piece in [one, two, three] {
                XCTAssertTrue(result.clips.contains { $0.id == piece.id && $0.startTime == piece.startTime && $0.endTime == piece.endTime })
            }
        }
    }

    /// 素材が変わる所のつなぎの効果は、長くしても、素材の変わる所に残る(前は、効果のある所には戻せず、頼まれた長さに届かなかった)
    func testLengtheningKeepsTransitionsWhereTheFootageChanges() async throws {
        let a = clip("a", seconds: 14), b = clip("b", seconds: 16)
        var head = a, tail = b
        (head.startTime, head.endTime) = (2, 7)
        (tail.startTime, tail.endTime) = (3, 9)
        head.transition = ClipTransition(type: .dissolve, duration: 0.5)
        let current = edited([head, tail], from: [a, b])
        let wishes: [(Double, Double)] = [(4, 15), (14, 25), (Double.infinity, 30)]
        for (more, length) in wishes {
            let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: more)
            let result = try XCTUnwrap(made).snapshot
            XCTAssertEqual(CompositionBuilder.totalDuration(for: result), length, accuracy: 0.35, "\(more)")
            for (left, right) in zip(result.clips, result.clips.dropFirst()) {
                let changes = ClipOrigin.key(left) != ClipOrigin.key(right)
                XCTAssertEqual(left.transition.isActive, changes, "\(more)")
                if !changes { XCTAssertEqual(left.endTime, right.startTime, accuracy: 0.09, "\(more)") }
            }
            XCTAssertEqual(result.clips.filter(\.transition.isActive).map(\.transition), [head.transition], "\(more)")
        }

        // 前後が重なる古いつなぎ方の所と、音をとなりの場面まで続けてある所には、入れない
        var old = current
        old.clips[0].transition.keepsContent = false
        var sounding = current
        sounding.clips[0].transition = ClipTransition()
        sounding.clips[0].audio.audioTailOut = 0.5
        for present in [old, sounding] {
            let made = try await AutoEditQuickEditor.expand(snapshot: present, change: .longer, seconds: .infinity)
            let result = try XCTUnwrap(made).snapshot
            // 頭の 2 秒と、終わりの 7 秒だけ
            XCTAssertEqual(result.clips.map(\.startTime), [0, 2, 3, 9])
        }
    }

    private func lengthened(_ current: ProjectSnapshot, by seconds: Double? = .infinity, isLimit: Bool = false,
                            file: StaticString = #filePath, line: UInt = #line) async throws -> ProjectSnapshot {
        let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: seconds, isLimit: isLimit)
        return try XCTUnwrap(made, file: file, line: line).snapshot
    }

    /// 丸ごと切られた素材も、効果でつないだ場面の間に戻せる(前は、素材が変わるたびに効果の付く動画では、ほとんど長くできなかった)
    func testLengtheningBringsBackAWholeClipBetweenEffects() async throws {
        let sources = [clip("a", seconds: 6), clip("b", seconds: 4), clip("c", seconds: 6), clip("d", seconds: 6)]
        func clips(_ effects: [ClipTransition]) async throws -> [Clip] {
            var kept = [sources[0], sources[2], sources[3]]
            for index in effects.indices { kept[index].transition = effects[index] }
            return try await lengthened(edited(kept, from: sources)).clips
        }
        let none = ClipTransition()
        let dissolve = ClipTransition(type: .dissolve, duration: 0.4), whip = ClipTransition(type: .whipLeft, duration: 0.3)
        // 素材が変わるたびに付けてあれば、増えた所にも
        let family = try await clips([dissolve, dissolve])
        XCTAssertEqual(family.map { ClipOrigin.key($0) }, sources.map { ClipOrigin.key($0) })
        XCTAssertEqual(family.map(\.transition), [dissolve, dissolve, dissolve, none])
        // ときどきだけなら、数は増やさない
        let vlog = try await clips([whip, none])
        XCTAssertEqual(vlog.map { ClipOrigin.key($0) }, sources.map { ClipOrigin.key($0) })
        XCTAssertEqual(vlog.map(\.transition), [whip, none, none, none])
    }

    /// ひと続きに戻った撮影の途中には、効果を残さない
    func testAShotThatIsWholeAgainHasNoEffectInside() async throws {
        let a = clip("a", seconds: 20)
        let flash = ClipTransition(type: .exposureFlash, duration: 0.2)
        var head = a, tail = a.duplicated()
        head.endTime = 8
        tail.startTime = 12
        head.transition = flash
        let current = edited([head, tail], from: [a])
        let whole = try await lengthened(current)
        XCTAssertEqual(whole.clips.map(\.startTime), [0, 8, 12])
        XCTAssertFalse(whole.clips.contains { $0.transition.isActive })
        // 一部だけなら、まだ切れている所に付く
        let part = try await lengthened(current, by: 2)
        XCTAssertEqual(part.clips.map(\.startTime), [0, 8, 12])
        XCTAssertEqual(part.clips[1].endTime, 10, accuracy: 0.01)
        XCTAssertEqual(part.clips.map(\.transition), [ClipTransition(), flash, ClipTransition()])
    }

    /// もともと 1 秒しか映らない素材も、丸ごとなら戻せる
    func testShortDroppedClipsComeBack() async throws {
        var quick = clip("quick", seconds: 8)
        quick.speed = 8
        let sources = [clip("a", seconds: 6), clip("b", seconds: 1), quick, clip("c", seconds: 6)]
        let result = try await lengthened(edited([sources[0], sources[3]], from: sources))
        XCTAssertEqual(result.clips.map { ClipOrigin.key($0) }, sources.map { ClipOrigin.key($0) })
        XCTAssertEqual(CompositionBuilder.totalDuration(for: result), 14, accuracy: 0.05)
    }

    /// 見どころから始まる動画で、始まりに出した場面の続きだけを、途中に一瞬はさまない
    func testLengtheningDoesNotFlashNextToTheOpening() async throws {
        let a = clip("a", seconds: 20)
        let kept: [(Double, Double)] = [(10, 13), (2, 5), (16, 19)]
        let pieces = kept.enumerated().map { index, range -> Clip in
            var piece = index == 0 ? a : a.duplicated()
            (piece.startTime, piece.endTime) = range
            return piece
        }
        let result = try await lengthened(edited(pieces, from: [a]), by: 8)
        XCTAssertEqual(CompositionBuilder.totalDuration(for: result), 17, accuracy: 0.35)
        let clips = result.clips
        XCTAssertEqual(clips[0].id, pieces[0].id)
        for index in clips.indices.dropFirst() where clips[index].outputDuration < 1.2 {
            let follows = index > 1 && abs(clips[index - 1].endTime - clips[index].startTime) < 0.09
            let leads = index + 1 < clips.count && abs(clips[index].endTime - clips[index + 1].startTime) < 0.09
            XCTAssertTrue(follows || leads, "\(clips.map { [$0.startTime, $0.endTime] })")
        }
    }

    /// 音のある素材でも、頼まれた長さとの差は 1 秒まで。途中で終わる所は、音の切れ目。「以内」は超えない
    func testLengtheningOfSoundingFootageEndsInAPause() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-lengthen-\(UUID().uuidString).mov")
        // 0.8 秒ごとに、0.35 秒だけ鳴る
        let spec = SyntheticClipSpec(name: "tones", width: 360, height: 640, duration: 24,
                                     visuals: [(.moving, 24)], sounds: [(.tones, 24)], seed: 7)
        try await SyntheticFootage.writeClip(spec, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await MediaStore.makeClip(from: url)
        var head = source, tail = source.duplicated()
        (head.startTime, head.endTime) = (4, 8)
        (tail.startTime, tail.endTime) = (16, 20)
        let current = edited([head, tail], from: [source])
        let wishes: [(more: Double, isLimit: Bool)] = [(2.5, false), (5.2, false), (7.1, false), (9.3, false), (5.2, true), (9.3, true)]
        for wish in wishes {
            let result = try await lengthened(current, by: wish.more, isLimit: wish.isLimit)
            let gained = CompositionBuilder.totalDuration(for: result) - 8
            XCTAssertGreaterThan(gained, wish.more - 1.05, "\(wish)")
            XCTAssertLessThan(gained, wish.more + (wish.isLimit ? 0.01 : 0.55), "\(wish)")
            for (left, right) in zip(result.clips, result.clips.dropFirst()) where abs(left.endTime - right.startTime) > 0.09 {
                for place in [left.endTime, right.startTime] where ![4.0, 8, 16, 20].contains(where: { abs($0 - place) < 0.01 }) {
                    let phase = place.truncatingRemainder(dividingBy: 0.8)
                    XCTAssertTrue(phase > 0.35 && phase < 0.8, "\(wish): \(place) 秒は、音の途中")
                }
            }
        }
        // 「10.5秒以内で」と頼んだ動画は、「もう少し長く」しても超えない
        var limited = current
        limited.autoEditReport?.recipe?.settings.limit(to: 10.5)
        let longer = CompositionBuilder.totalDuration(for: try await lengthened(limited, by: nil))
        XCTAssertLessThanOrEqual(longer, 10.51)
        XCTAssertGreaterThan(longer, 9)
    }

    private func sounding(_ kind: SyntheticSound, seconds: Double) async throws -> Clip {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(kind.rawValue)-\(UUID().uuidString).mov")
        let spec = SyntheticClipSpec(name: kind.rawValue, width: 180, height: 320, duration: seconds,
                                     visuals: [(.flat, seconds)], sounds: [(kind, seconds)], seed: 7)
        try await SyntheticFootage.writeClip(spec, to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try await MediaStore.makeClip(from: url)
    }

    /// 前後が切れている場面だけを足すときも、言葉の切れ目を探したあとの長さが、頼まれた長さ
    func testALooseSceneIsAsLongAsAsked() async throws {
        // 2.6 秒話して、0.5 秒休む
        let talk = try await sounding(.speechLike, seconds: 24)
        let other = clip("other", seconds: 4)
        var current = edited([other], from: [other, talk])
        // 言葉のある場面(8〜18.1 秒)から戻す
        current.autoEditReport?.original[0].subtitles = [SubtitleCue(start: 21, end: 22, text: "海がきれい")]
        let result = try await lengthened(current, by: 6.4)
        XCTAssertEqual(result.clips.count, 2)
        let added = try XCTUnwrap(result.clips.last)
        XCTAssertEqual(added.outputDuration, 6.4, accuracy: 0.3)
        for place in [added.startTime, added.endTime] {
            XCTAssertGreaterThan(place.truncatingRemainder(dividingBy: 3.1), 2.55, "\(place) 秒は、話の途中")
        }
    }

    /// 早送りの素材でも、戻した場面の間に、短い穴を残さない
    func testFastFootageComesBackWithoutHoles() async throws {
        var talk = try await sounding(.speechLike, seconds: 31)
        talk.speed = 2
        var head = talk, tail = talk.duplicated()
        head.endTime = 9
        tail.startTime = 27
        let result = try await lengthened(edited([head, tail], from: [talk]), by: 9)
        XCTAssertEqual(CompositionBuilder.totalDuration(for: result), talk.outputDuration, accuracy: 0.1)
        for (left, right) in zip(result.clips, result.clips.dropFirst()) {
            XCTAssertEqual(left.endTime, right.startTime, accuracy: 0.09)
        }
    }

    /// 「1分以内で」と頼まれた動画は、「ゆったり」にしても超えない。「もう少し長く」は、もう余りが無ければ超えてよい
    func testARememberedLimitHoldsWhenSlowingDown() async throws {
        let a = clip("a", seconds: 30)
        var head = a, tail = a.duplicated()
        head.endTime = 8
        tail.startTime = 22
        func length(_ change: AutoEditTalk.QuickChange, most: Double?) async throws -> Double? {
            var current = edited([head, tail], from: [a])
            if let most { current.autoEditReport?.recipe?.settings.limit(to: most) }
            let made = try await AutoEditQuickEditor.expand(snapshot: current, change: change)
            return made.map { CompositionBuilder.totalDuration(for: $0.snapshot) }
        }
        let free = try await length(.slower, most: nil)
        XCTAssertGreaterThan(try XCTUnwrap(free), 17.5)
        let close = try await length(.slower, most: 17)
        XCTAssertGreaterThan(try XCTUnwrap(close), 16.4)
        XCTAssertLessThanOrEqual(try XCTUnwrap(close), 17.01)
        let full = try await length(.slower, most: 16.2)
        XCTAssertNil(full)
        let longer = try await length(.longer, most: 16.2)
        XCTAssertGreaterThan(try XCTUnwrap(longer), 18)
    }

    /// 足した場面の字幕は、付いている字幕の間に入れる。付いている字幕は変えない
    func testCaptionsOfAddedScenesFitBetweenTheOthers() {
        func cue(_ start: Double, _ end: Double, _ text: String) -> SubtitleCue {
            var cue = SubtitleCue(start: start, end: end, text: text)
            cue.words = [SubtitleWord(text: text, start: start, end: end)]
            return cue
        }
        let old = [cue(5, 7, "海へ"), cue(0, 2, "今日は")]
        let made = CaptionCleanup.fitted([cue(8, 9, "帰った"), cue(1.5, 4, "電車で"), cue(4.2, 5.4, "着いた"), cue(5.2, 6.5, "波")], around: old)
        XCTAssertEqual(made.map(\.text), ["電車で", "着いた", "帰った"])
        for (cue, range) in zip(made, [(2.05, 4.0), (4.2, 4.95), (8.0, 9.0)]) {
            XCTAssertEqual(cue.start, range.0, accuracy: 0.001)
            XCTAssertEqual(cue.end, range.1, accuracy: 0.001)
            XCTAssertEqual(cue.words[0].start, cue.start, accuracy: 0.001)
            XCTAssertEqual(cue.words[0].end, cue.end, accuracy: 0.001)
        }
        XCTAssertEqual(CaptionCleanup.fitted([], around: old), [])
    }

    /// 足した場面で話していなければ、ほかの長い場面までは調べない
    @MainActor
    func testOnlyTheAddedSceneIsListenedTo() async throws {
        let talk = try await sounding(.speechLike, seconds: 4), quiet = try await sounding(.silence, seconds: 3)
        let present = snapshot([talk, quiet], subtitles: [SubtitleCue(start: 0, end: 4, text: "今日は海に来ました")])
        let reader = SpokenReader(originals: present.clips, captions: [], options: SpokenTidy.Options(retakes: false, fillers: false),
                                  language: .japanese)
        let made = try await TrendFinisher.captions(for: present, reader: reader, scopes: CaptionScopes(), only: [quiet.id],
                                                    followsRest: true, started: { XCTFail("話していない") }, progress: { _ in })
        XCTAssertEqual(made.trouble, .silent)
        XCTAssertTrue(made.cues.isEmpty)
        XCTAssertTrue(HighlightAnalyzer.hasVoiceAnalysis(for: quiet))
        XCTAssertFalse(HighlightAnalyzer.hasVoiceAnalysis(for: talk))
    }

    /// 曲の下で小さくしてある動画に戻した場面も、同じだけ小さい。音を分けてある素材の消音は、写さない
    func testAddedScenesFollowTheLoudnessOfTheRest() async throws {
        let a = clip("a", seconds: 10), b = clip("b", seconds: 5)
        var head = a
        head.endTime = 6
        let plain = edited([head], from: [a, b])
        let loud = try await lengthened(plain)
        XCTAssertEqual(loud.clips.map(\.audio.volume), [1, 1, 1])
        XCTAssertEqual(loud.clips.map(\.isMuted), [false, false, false])

        var music = plain
        music.clips[0].audio.lower(to: 0.3)
        let quiet = try await lengthened(music)
        // a の続きと、はじめて出てくる b(どちらにも、声は入っていない)
        XCTAssertEqual(quiet.clips.map(\.audio.volume), [0.3, 0.3, 0.3])
        XCTAssertEqual(quiet.clips.map(\.audio.ownVolume), [1, 1, 1])

        // 自分で消した
        var muted = plain
        muted.clips[0].isMuted = true
        let silent = try await lengthened(muted)
        XCTAssertEqual(silent.clips.map(\.isMuted), [true, true, true])
        // 音を分けたので、映像のほうは消してある
        var voice = NarrationClip(url: a.url, name: "音声", start: 0, duration: 6)
        voice.track = 1
        muted.narration = [voice]
        let separate = try await lengthened(muted)
        XCTAssertEqual(separate.clips.map(\.isMuted), [true, false, false])
    }

    /// 足した場面は、付いている字幕と同じ言語で読む。日本語でも英語でもなければ、読まない
    @MainActor
    func testCaptionsAreReadInTheirOwnLanguage() {
        func language(_ lines: [String]) -> TranscriptionLanguage? {
            SpokenReader.language(of: lines.enumerated().map { SubtitleCue(start: Double($0.offset), end: Double($0.offset) + 0.9, text: $0.element) })
        }
        XCTAssertEqual(language(["今日は海に来ました", "OK!"]), .japanese)
        XCTAssertEqual(language(["We went to the beach today.", "The water was really cold, but it was fun."]), .english)
        XCTAssertNil(language(["Hoy fuimos a la playa con mis amigos.", "El agua estaba muy fría, pero fue divertido."]))
        XCTAssertNil(language([]))
    }

    /// 写真は、残りの秒数だけ見せる。一瞬だけの写真は足さない
    func testLengtheningWithPhotosStopsAtTheAskedLength() async throws {
        var photos = (0..<4).map { clip("photo\($0)", seconds: 5) }
        for index in photos.indices { photos[index].stillImageURL = URL(fileURLWithPath: "/tmp/photo\(index).jpg") }
        let current = edited([photos[0], photos[2]], from: photos)
        let wishes: [(Double, Double)] = [(5, 15), (8, 18), (6, 15), (Double.infinity, 20)]
        for (more, length) in wishes {
            let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: more)
            XCTAssertEqual(CompositionBuilder.totalDuration(for: try XCTUnwrap(made).snapshot), length, accuracy: 0.05, "\(more)")
        }
    }

    /// 途中で終わらせるときは、言葉の切れ目で
    func testLengtheningEndsBetweenWords() {
        var levels = [Float](repeating: -20, count: 75)
        for index in 50..<60 { levels[index] = -50 }
        XCTAssertEqual(AutoEditQuickEditor.calmPlace(levels, from: 10, near: 11.5), 11.1, accuracy: 0.05)
        // 終わりのすぐそばの切れ目のほうがよい
        for index in 66..<75 { levels[index] = -48 }
        XCTAssertEqual(AutoEditQuickEditor.calmPlace(levels, from: 10, near: 11.5), 11.41, accuracy: 0.03)
        // ずっと同じ音(波など)なら、頼まれた所
        let steady = [Float](repeating: -30, count: 75)
        XCTAssertEqual(AutoEditQuickEditor.calmPlace(steady, from: 10, near: 11.42), 11.42, accuracy: 0.011)
        XCTAssertEqual(AutoEditQuickEditor.calmPlace([], from: 10, near: 11.5), 11.5)
        // 字幕の途中の間より、字幕と字幕の間
        var pauses = [Float](repeating: -20, count: 75)
        for index in Array(25..<35) + Array(55..<65) { pauses[index] = -50 }
        XCTAssertEqual(AutoEditQuickEditor.calmPlace(pauses, from: 10, near: 11.5), 11.22, accuracy: 0.03)
        let line = AutoEditScenes.Line(start: 10.8, end: 12.5, text: "海がきれい")
        XCTAssertEqual(AutoEditQuickEditor.calmPlace(pauses, from: 10, near: 11.5, lines: [line]), 10.62, accuracy: 0.03)
    }

    /// 字幕の途中まで戻した動画も、もう一度長くできる(前は、字幕の続きの言葉が戻ると、直した字幕が変わったと数えて、戻せなかった)
    func testLengtheningCompletesACaption() async throws {
        let a = clip("a", seconds: 40)
        var head = a, tail = a.duplicated()
        head.endTime = 10
        tail.startTime = 30
        var line = SubtitleCue(start: 12, end: 28, text: "今日は海で泳いで帰った")
        line.words = [("今日は", 12.0), ("海で", 16), ("泳いで", 20), ("帰った", 25)].map {
            SubtitleWord(text: $0.0, start: $0.1, end: $0.1 + 1)
        }
        line.cutTimed = true
        var current = edited([head, tail], from: [a])
        current.autoEditReport?.original[0].subtitles = [line]
        let project = EditorProject()
        project.restore(current)
        let report = try XCTUnwrap(current.autoEditReport)
        XCTAssertNotNil(project.restoreCutScene(AutoEditScene(clipIndex: 0, clipID: a.id, start: 10, end: 19), from: report))
        XCTAssertEqual(project.subtitles.map(\.text), ["今日は海で"])
        let result = try await lengthened(project.snapshot())
        XCTAssertEqual(CompositionBuilder.totalDuration(for: result), 40, accuracy: 0.1)
        XCTAssertEqual(result.subtitles.map(\.text), [line.text])
        XCTAssertEqual(result.subtitles.map(\.cutTimed), [true])
        XCTAssertEqual(try XCTUnwrap(result.subtitles.first).start, 12, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(result.subtitles.first).end, 28, accuracy: 0.01)
    }

    /// 戻した場面の音は、となりの同じ素材と同じ。はじめて出てくる素材なら、全部の場面で同じものだけ
    func testAddedScenesSoundLikeTheRest() {
        // 全部消してある
        var clips = [clip("a", seconds: 5), clip("b", seconds: 5), clip("c", seconds: 5)]
        clips[0].isMuted = true
        clips[1].isMuted = true
        AutoEditQuickEditor.matchSound(in: &clips, at: 2)
        XCTAssertTrue(clips[2].isMuted)

        // 全部同じ「音をきれいに」
        clips = [clip("a", seconds: 5), clip("b", seconds: 5), clip("c", seconds: 5)]
        for index in 0..<2 { clips[index].audio.effects.cleanup = SoundCleanup(.voice, noise: 0.75) }
        AutoEditQuickEditor.matchSound(in: &clips, at: 2)
        XCTAssertFalse(clips[2].isMuted)
        XCTAssertEqual(clips[2].audio.effects.cleanup, SoundCleanup(.voice, noise: 0.75))

        // 場面ごとに違うときは、そのまま(演奏に、声の処理をかけない)
        clips[1].audio.effects.cleanup = SoundCleanup(.music, noise: 0.5)
        clips[2].audio.effects.cleanup = nil
        AutoEditQuickEditor.matchSound(in: &clips, at: 2)
        XCTAssertNil(clips[2].audio.effects.cleanup)

        // 同じ素材があれば、いちばん近い場面と同じ。となりまで音を続ける設定は写さない
        let source = clip("a", seconds: 30)
        var far = source, near = source.duplicated(), added = source.duplicated()
        (far.startTime, far.endTime) = (0, 5)
        (near.startTime, near.endTime) = (20, 30)
        (added.startTime, added.endTime) = (14, 20)
        far.audio.volume = 0.3
        near.audio.volume = 1.4
        near.audio.audioTailOut = 0.5
        near.audio.effects.cleanup = SoundCleanup(.music)
        clips = [far, added, near]
        AutoEditQuickEditor.matchSound(in: &clips, at: 1)
        XCTAssertEqual(clips[1].audio.volume, 1.4)
        XCTAssertEqual(clips[1].audio.audioTailOut, 0)
        XCTAssertEqual(clips[1].audio.effects.cleanup, SoundCleanup(.music))
        // 「くわしい結果」で戻すときは、音量は戻す側で決めてある
        clips[1].audio.volume = 0.8
        AutoEditQuickEditor.matchSound(in: &clips, at: 1, keepsVolume: true)
        XCTAssertEqual(clips[1].audio.volume, 0.8)
        XCTAssertEqual(clips[1].audio.effects.cleanup, SoundCleanup(.music))
        XCTAssertEqual(clips[2].audio.audioTailOut, 0.5)
    }

    /// 字幕の付いた動画を長くしたら、足した場面にも字幕が要る。自分で 1 行だけ書いた動画には足さない
    func testAddedScenesOfACaptionedMovieNeedCaptions() {
        let a = clip("a", seconds: 20)
        var one = a, two = a.duplicated(), added = a.duplicated()
        (one.startTime, one.endTime) = (0, 5)
        (two.startTime, two.endTime) = (15, 20)
        (added.startTime, added.endTime) = (5, 10)
        let lines = [SubtitleCue(start: 1, end: 3, text: "こんにちは"), SubtitleCue(start: 6, end: 8, text: "おしまい")]
        let before = snapshot([one, two], subtitles: lines)
        var moved = lines
        (moved[1].start, moved[1].end) = (11, 13)
        let after = snapshot([one, added, two], subtitles: moved)
        XCTAssertEqual(TrendFinisher.uncaptioned(in: after, since: before), [added.id])
        XCTAssertEqual(TrendFinisher.uncaptioned(in: after), [added.id])
        XCTAssertEqual(TrendFinisher.uncaptioned(in: before), [])
        XCTAssertEqual(TrendFinisher.uncaptioned(in: after, since: snapshot([one, two])), [])
        XCTAssertEqual(TrendFinisher.uncaptioned(in: before, since: before), [])
        // 元の動画の字幕が、場面と一緒に戻ってきた
        let known = snapshot([one, added, two], subtitles: moved + [SubtitleCue(start: 6, end: 9, text: "つづき")])
        XCTAssertEqual(TrendFinisher.uncaptioned(in: known, since: before), [])

        XCTAssertTrue(TrendFinisher.isCaptioned(after, talking: [one.id, two.id]))
        XCTAssertFalse(TrendFinisher.isCaptioned(after, talking: [one.id, added.id]))
        XCTAssertFalse(TrendFinisher.isCaptioned(after, talking: []))
    }

    /// 切れ目をまたいで隠してあっても、切った場面を戻せる。戻した場面も隠れている(前は、またいでいると戻せなかった)
    func testLengtheningKeepsFacesHidden() async throws {
        let source = clip("long", seconds: 30)
        var head = source, tail = source.duplicated()
        head.endTime = 10
        tail.startTime = 20
        var report = AutoEditReport(original: snapshot([source]),
                                    recipe: AutoEditReport.Recipe(settings: AutoEditSettings(), order: "", keeps: []))
        report.fillReasons(current: [head, tail])
        var current = snapshot([head, tail])
        // できあがりの 6〜14 秒(元の 6〜10 秒と 20〜24 秒)
        var mosaic = TextClip(text: "", start: 6, duration: 8)
        mosaic.mosaic = MosaicStyle()
        current.textClips = [mosaic]
        current.autoEditReport = report

        let made = try await AutoEditQuickEditor.expand(snapshot: current, change: .longer, seconds: .infinity)
        let result = try XCTUnwrap(made).snapshot
        XCTAssertEqual(CompositionBuilder.totalDuration(for: result), 30, accuracy: 0.5)
        let hidden = result.textClips.filter(\.isMosaic).map { (start: $0.start, end: $0.end) }
        XCTAssertTrue(EditorProject.subtracting(hidden, from: [(start: 6, end: 24)], minimumLength: 0.05).isEmpty, "\(hidden)")
        XCTAssertFalse(EditorProject.subtracting(hidden, from: [(start: 0, end: 5.5)], minimumLength: 0.05).isEmpty)
        XCTAssertFalse(EditorProject.subtracting(hidden, from: [(start: 24.5, end: 30)], minimumLength: 0.05).isEmpty)
    }

    // MARK: AI に頼むとき

    /// サーバー(quickCutPoints)と同じ値段
    func testPriceFollowsTheLengthOfTheFootage() {
        let table: [(seconds: Double, points: Int)] = [
            (5, 50), (60, 50), (60.4, 50), (61.5, 70), (180, 90), (300, 130), (600, 230), (900, 330), (1800, 630),
        ]
        for item in table {
            XCTAssertEqual(AICutEditor.price(seconds: item.seconds, base: 30, perMinute: 20), item.points, "\(item.seconds) 秒")
        }
        // 写真は長さに数えない
        var photo = clip("photo", seconds: 600)
        photo.stillImageURL = URL(fileURLWithPath: "/tmp/photo.jpg")
        XCTAssertEqual(AICutEditor.price(snapshot([clip("a", seconds: 30), photo])), AICutEditor.price(snapshot([clip("a", seconds: 30)])))
    }

    func testQuickRequestCarriesThePriceAndThePresentOrder() {
        let ids = [UUID(), UUID()]
        let input = AICutEditor.Input(clips: [["start": 0.0, "end": 40.0], ["start": 0.0, "end": 20.0]], frames: [], source: .quick, usesHeard: true)
        var wishes = AICutEditor.Wishes()
        wishes.order = "楽しく"
        wishes.automaticLength = true
        wishes.longest = 300
        wishes.current = [AutoEditShotHint(clipID: ids[1], start: 3.04, end: 9.96), AutoEditShotHint(clipID: UUID(), start: 0, end: 1)]
        let body = AICutEditor.payload(input, targetSeconds: 60, wishes: wishes, clipIDs: ids, price: 50)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
        XCTAssertEqual(body["plan"] as? String, "quick")
        XCTAssertEqual(body["mode"] as? String, "stills")
        XCTAssertEqual(body["price"] as? Int, 50)
        XCTAssertEqual(body["heard"] as? Bool, true)
        XCTAssertEqual(body["current"] as? [[Double]], [[1, 3, 10]])
        XCTAssertEqual(body["length"] as? String, "auto")
        XCTAssertEqual(body["longest"] as? Double, 300)
        XCTAssertEqual(body["seconds"] as? Double, 0)
        XCTAssertEqual(body["order"] as? String, "楽しく")
    }

    /// 動画まるごとのときは、いままでどおりの送り方(使った分だけ引く)
    func testWholeVideoRequestStaysAsItWas() {
        let id = UUID()
        let input = AICutEditor.Input(clips: [["start": 0.0, "end": 40.0]], frames: [], source: .video, usesHeard: true)
        var wishes = AICutEditor.Wishes()
        wishes.current = [AutoEditShotHint(clipID: id, start: 3, end: 9)]
        let body = AICutEditor.payload(input, targetSeconds: 30, wishes: wishes, clipIDs: [id], price: 50)
        XCTAssertEqual(body["mode"] as? String, "video")
        XCTAssertEqual(body["seconds"] as? Double, 30)
        for key in ["plan", "price", "heard", "current", "length", "longest"] { XCTAssertNil(body[key], key) }
    }

    /// 曲や字幕はアプリがするので、AI の「できない」をそのまま出さない
    func testAIAnswersDoNotDenyWhatTheAppDoes() {
        func item(_ text: String, _ result: AutoEditReport.Request.Result) -> AutoEditReport.Request {
            AutoEditReport.Request(request: text, result: result, note: "")
        }
        let shown = AutoEditFreeVerification.fromAI([
            item("字幕を付けて", .notMine), item("もっと楽しい曲", .notMine), item("ズームを入れて", .notMine), item("笑っている所を多めに", .done),
        ])
        XCTAssertEqual(shown.map(\.request), ["もっと楽しい曲", "ズームを入れて", "笑っている所を多めに"])
        XCTAssertEqual(shown.map(\.result), [.read, .notMine, .done])
    }

    func testHeardWordsBecomeLines() {
        func word(_ text: String, _ start: Double, _ end: Double) -> TimedToken { TimedToken(text: text, start: start, end: end) }
        let lines = SpokenReader.lines(from: [
            word("きれい", 3.5, 4), word("今日は", 0, 0.5), word("海に", 0.6, 1), word("来ました。", 1.1, 1.8), word("すごく", 2, 2.4), word(" ", 2.4, 2.5),
        ])
        XCTAssertEqual(lines, [SpokenLine(start: 0, end: 1.8, text: "今日は海に来ました。"), SpokenLine(start: 2, end: 2.4, text: "すごく"),
                               SpokenLine(start: 3.5, end: 4, text: "きれい")])
        // 続けて話していても、1 行は 40 文字ほどで区切る
        let long = SpokenReader.lines(from: (0..<30).map { word("あいうえ", Double($0) * 0.5, Double($0) * 0.5 + 0.4) })
        XCTAssertEqual(long.count, 3)
        XCTAssertTrue(long.allSatisfy { $0.text.count == 40 })
    }
}
