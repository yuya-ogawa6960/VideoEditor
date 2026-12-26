import XCTest
import CoreGraphics
@testable import VideoEditor

// =====================================================================
// おまかせ編集の「編集の提案」(EditProposal)と、「切るか迷って残した所」(AutoEditReport.Doubt)の検査。
// 例文・時刻は作ったもの。動画・音声認識・通信は使わない。
// =====================================================================

final class EditConsultTests: XCTestCase {

    // MARK: 部品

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

    private func scenes(of clips: [Clip], _ list: [(clip: Int, start: Double, end: Double, text: String)]) -> [AutoEditScene] {
        list.map { AutoEditScene(clipIndex: $0.clip, clipID: clips[$0.clip].id, start: $0.start, end: $0.end, text: $0.text) }
    }

    /// サーバーの答えの形(autoEditAsk.js の proposal)
    private func answer(_ scenes: [[String: Any]], summary: String = "焼き上がる所は最後まで残す", extra: [String: Any] = [:]) throws -> Data {
        var plan: [String: Any] = ["summary": summary, "scenes": scenes]
        plan.merge(extra) { $1 }
        return try JSONSerialization.data(withJSONObject: ["proposal": plan])
    }

    // MARK: 提案を読む

    func testProposalKeepsOnlyScenesWithProof() throws {
        let clips = [clip("a", seconds: 60, from: 5), clip("b", seconds: 40)]
        let list = scenes(of: clips, [(0, 5, 15, "今日はパンを焼いてみます"), (0, 15, 30, "生地がふくらんできました"),
                                      (1, 0, 12, ""), (1, 12, 20, "失敗したかもしれない")])
        let data = try answer([
            ["action": "keep", "shots": ["s1"], "quote": "ふくらんで"],
            ["action": "keep", "shots": ["s0"], "quote": "話していない言葉"],
            ["action": "keep", "shots": ["s2"], "quote": "", "seen": "Bread"],
            ["action": "keep", "shots": ["s9"], "quote": "ふくらんで"],
            ["action": "keep", "shots": ["s0", "s1"], "quote": "パンを焼いて"],
            ["action": "shorten", "shots": ["s3"], "quote": "失敗したかも"],
            ["action": "shorten", "shots": ["s1"], "quote": "生地が"]
        ], extra: ["seconds": 90, "style": "vlog", "pace": "slow", "music": "off", "transitions": "on", "look": "as_is"])
        let plan = try XCTUnwrap(AutoEditTalk.Proposal.read(data, scenes: list, labels: [[], [], ["bread", "table"], []]))
        XCTAssertEqual(plan.moments.map(\.id), ["s1", "s2", "s3"], "根拠の無い候補・知らない番号・重なりは出さない")
        XCTAssertEqual(plan.moments.map(\.shorten), [false, false, true])
        XCTAssertEqual(plan.moments[0].hint, AutoEditShotHint(clipID: clips[0].id, start: 15, end: 30))
        XCTAssertEqual(plan.moments[1].quote, "")
        XCTAssertFalse(plan.moments.contains { $0.local })
        XCTAssertEqual(plan.seconds, 90)
        XCTAssertEqual(plan.style, .vlog)
        XCTAssertEqual(plan.pace, .slow)
        XCTAssertEqual(plan.music, false)
        XCTAssertEqual(plan.transitions, true)
        XCTAssertEqual(plan.look, false)

        // 写っているものは、端末で見たものと同じときだけ
        let unseen = try XCTUnwrap(AutoEditTalk.Proposal.read(data, scenes: list, labels: []))
        XCTAssertEqual(unseen.moments.map(\.id), ["s1", "s3"])
        // 分からない値は使わない・文が無い答えは使わない
        let odd = try answer([], extra: ["seconds": 2, "style": "movie", "pace": "warp", "music": "loud", "look": "x"])
        let plain = try XCTUnwrap(AutoEditTalk.Proposal.read(odd, scenes: list))
        XCTAssertNil(plain.seconds)
        XCTAssertNil(plain.style)
        XCTAssertTrue(plain.advice(allowsMusic: true).isEmpty)
        XCTAssertNil(AutoEditTalk.Proposal.read(try answer([], summary: "  "), scenes: list))
        XCTAssertNil(AutoEditTalk.Proposal.read(try answer([], summary: String(repeating: "あ", count: 401)), scenes: list))
        XCTAssertNil(AutoEditTalk.Proposal.read(Data("{}".utf8), scenes: list))
    }

    /// 端末の中で見つけた候補は、空いている所にだけ足して、時刻の順に並べる
    func testLocalScenesFillTheGaps() throws {
        let clips = [clip("a", seconds: 90)]
        func moment(_ id: String, _ start: Double, _ end: Double, local: Bool) -> AutoEditTalk.Proposal.Moment {
            .init(id: id, hint: AutoEditShotHint(clipID: clips[0].id, start: start, end: end), clipIndex: 0,
                  quote: id, shorten: false, local: local)
        }
        let plan = AutoEditTalk.Proposal(summary: "文", moments: [moment("a", 20, 30, local: false)])
        let more = plan.adding([moment("b", 25, 35, local: true), moment("c", 0, 10, local: true),
                                moment("d", 40, 50, local: true)])
        XCTAssertEqual(more.moments.map(\.id), ["c", "a", "d"])
        let many = plan.adding((0..<10).map { moment("m\($0)", 30 + Double($0) * 5, 35 + Double($0) * 5, local: true) })
        XCTAssertEqual(many.moments.count, AutoEditTalk.Proposal.maxMoments)
    }

    // MARK: AI に渡す文

    func testNoteTellsOnlyWhatWasChosen() throws {
        let clips = [clip("a", seconds: 60, from: 10), clip("b", seconds: 40)]
        func moment(_ id: String, _ clip: Int, _ start: Double, _ end: Double, local: Bool = false,
                    shorten: Bool = false) -> AutoEditTalk.Proposal.Moment {
            .init(id: id, hint: AutoEditShotHint(clipID: clips[clip].id, start: start, end: end), clipIndex: clip,
                  quote: "ひみつの言葉", shorten: shorten, local: local)
        }
        let plan = AutoEditTalk.Proposal(summary: "文", moments: [
            moment("s0", 0, 12, 20), moment("s1", 0, 20, 30), moment("s2", 1, 0, 8, shorten: true),
            moment("s3", 1, 8, 16, local: true), moment("s4", 1, 16, 24)
        ])
        // 選ばないうちは、AI の候補だけを伝える(短くする候補・端末で見つけた候補は伝えない)
        let quiet = plan.note(text: " 焼き上がりを大事に ", choices: [:], protected: [], clips: clips)
        XCTAssertTrue(quiet.contains("焼き上がりを大事に"))
        XCTAssertTrue(quiet.contains("[clip 0: 12.0-20.0s] [clip 0: 20.0-30.0s] [clip 1: 16.0-24.0s]"), quiet)
        XCTAssertFalse(quiet.contains("0.0-8.0s"))
        XCTAssertFalse(quiet.contains("8.0-16.0s"))
        XCTAssertFalse(quiet.contains("ひみつの言葉"), "端末の中で読んだ言葉を送っている")
        XCTAssertEqual(quiet.split(separator: "\n").count, 2)
        // 画面では、候補の行と同じ時刻(元素材の秒)で見せる
        let shown = plan.note(text: "", choices: [:], protected: [], clips: clips, forDisplay: true)
        XCTAssertTrue(shown.contains("1. 0:12–0:20 / 1. 0:20–0:30 / 2. 0:16–0:24"), shown)
        XCTAssertFalse(shown.contains("clip"))

        // 選んだものは、そのとおりに。「残す」は文ではなく区間で渡す。必ず残す場面と重なる候補は、短く・外すと言わない
        let choices: [String: ProposalChoice] = ["s0": .keep, "s1": .omit, "s2": .shorten, "s3": .omit, "s4": .omit]
        let locked = [AutoEditShotHint(clipID: clips[1].id, start: 20, end: 22)]
        let note = plan.note(text: "", choices: choices, protected: locked, clips: clips)
        XCTAssertEqual(plan.keeps(choices), [AutoEditShotHint(clipID: clips[0].id, start: 12, end: 20)])
        XCTAssertFalse(note.contains("12.0-20.0s"))
        XCTAssertTrue(note.contains("[clip 1: 0.0-8.0s]"), note)
        XCTAssertTrue(note.contains("[clip 0: 20.0-30.0s] [clip 1: 8.0-16.0s]"), note)
        XCTAssertFalse(note.contains("16.0-24.0s"), "必ず残す場面を外すと言っている")
        XCTAssertEqual(plan.note(text: "", choices: ["s0": .keep, "s1": .keep, "s4": .keep], protected: [], clips: clips), "")
        // クリップを入れ替えたあとの古い候補は伝えない
        XCTAssertEqual(plan.note(text: "", choices: [:], protected: [], clips: [clips[1], clips[0]]), "")
    }

    /// 文に書いた場面の時刻(元素材の秒)は、送るときの見せ方に合わせる。写真に替えて送り直しても、同じ場面を指す
    func testSceneTimesFollowWhatIsSent() {
        let text = "残す候補 [clip 0: 12.0-20.0s] [clip 1: 16.0-24.0s]\n寄り道は? → 切る [remove clip 0: 5.0-14.5s, clip 2: 1.0-2.0s]"
        let stills: [[String: Any]] = [["start": 10.0, "end": 50.0], ["start": 0.0, "end": 40.0], ["start": 0.5, "end": 9.0]]
        XCTAssertEqual(AICutEditor.order(text, for: stills), text, "写真で見せるときは元素材の秒のまま")
        var video = stills
        video[0]["video"] = "file-a"
        video[2]["video"] = "file-b"
        XCTAssertEqual(AICutEditor.order(text, for: video),
                       "残す候補 [clip 0: 2.0-10.0s] [clip 1: 16.0-24.0s]\n寄り道は? → 切る [remove clip 0: 0.0-4.5s, clip 2: 0.5-1.5s]")
        // 途中で切れた印は消し、ほかの行は残す。知らない番号・人が書いた似た文では何も起きない
        XCTAssertEqual(AICutEditor.order("候補 [clip 0: 12.0-20.0s] [clip 0: 30.0-4\n短めに", for: video), "候補 [clip 0: 2.0-10.0s]\n短めに")
        for odd in ["clip 9: 1.0-2.0s", "clip 99999999999999999999: 1.0-2.0s", "[clip art] を使う", "clip 0: 12-20s", ""] {
            XCTAssertEqual(AICutEditor.order(odd, for: video), odd)
        }
    }

    /// 声から探せなかったとき、見つからなかったのか、読めなかったのかを分けて伝える
    func testVoiceSearchTellsWhyNothingWasFound() {
        func result(_ trouble: SpokenReader.Trouble?, _ quotes: [Int: String] = [:]) -> SpokenReader.Excerpts {
            .init(quotes: quotes, trouble: trouble)
        }
        let none = result(nil).notice
        XCTAssertNotNil(none)
        XCTAssertNil(result(nil, [0: "いただきます"]).notice)
        for trouble in [SpokenReader.Trouble.permission, .preparing, .failed, .partial, .unsupported] {
            XCTAssertNotNil(result(trouble).notice)
            XCTAssertNotEqual(result(trouble).notice, none, "読めていないのに「見つからなかった」と言っている")
        }
        XCTAssertTrue(result(.permission).canRetry && result(.preparing).canRetry && result(.failed).canRetry)
        XCTAssertFalse(result(nil).canRetry || result(.partial).canRetry || result(.unsupported).canRetry)
    }

    // MARK: おすすめの設定

    func testAdviceIsAppliedAndUndoneAsOneSet() {
        var settings = AutoEditSettings()
        settings.styleIsExplicit = false
        settings.pace = .fast
        settings.applyLook = true
        let start = settings
        let plan = AutoEditTalk.Proposal(summary: "文", style: .vlog, pace: .slow, music: false, transitions: false, look: false)
        XCTAssertEqual(plan.advice(allowsMusic: true).map(\.id), ["style", "pace", "music", "transitions", "look"])
        XCTAssertEqual(plan.advice(allowsMusic: false).map(\.id), ["style", "pace", "transitions", "look"])
        let advice = plan.advice(allowsMusic: true)
        XCTAssertFalse(advice.contains { $0.isApplied(settings) })
        for item in advice { item.apply(to: &settings) }
        XCTAssertTrue(advice.allSatisfy { $0.isApplied(settings) })
        XCTAssertEqual(settings.style, .vlog)
        XCTAssertTrue(settings.styleIsExplicit)
        XCTAssertEqual(settings.wantsMusic, false)
        XCTAssertFalse(settings.addTransitions)
        // 長さは、まとめて入れない
        XCTAssertEqual(settings.targetDuration, start.targetDuration)
        settings.cutLookups = true
        for item in advice { item.restore(from: start, in: &settings) }
        var expected = start
        expected.cutLookups = true
        XCTAssertEqual(settings, expected, "提案した項目だけを元に戻す")
    }

    func testRequestWordsForTheSearch() {
        let noodles = SpokenReader.searchTerms("ラーメン食べるところ")
        XCTAssertTrue(noodles.contains("ラーメン"), "\(noodles)")
        XCTAssertTrue(noodles.contains("食"), "\(noodles)")
        XCTAssertFalse(noodles.contains("ところ"))
        XCTAssertTrue(SpokenReader.searchTerms("いい感じにまとめてください").isEmpty, "\(SpokenReader.searchTerms("いい感じにまとめてください"))")
        XCTAssertTrue(SpokenReader.searchTerms("").isEmpty)
    }

    // MARK: AI が「詰めずに残す」と選んだ間

    func testPausesFromTheCuttingAI() throws {
        let clips = [clip("a", seconds: 60, from: 10, to: 50), clip("b", seconds: 40)]
        let json = """
        {"keep":[{"clip":0,"start":12,"end":40,"part":"intro","reason":"x"}],"parts":[],"removed":[],
         "pauses":[{"clip":0,"start":8,"end":14},{"clip":0,"start":30,"end":30.1},{"clip":7,"start":1,"end":5},{"clip":1,"start":6,"end":4}]}
        """
        let plan = try JSONDecoder().decode(AICutPlan.self, from: Data(json.utf8))
        XCTAssertEqual(AICutEditor.pauses(from: plan, clips: clips),
                       [AutoEditShotHint(clipID: clips[0].id, start: 10, end: 14), AutoEditShotHint(clipID: clips[1].id, start: 4, end: 6)])
        // 前の版のサーバーの答え(欄が無い)でも読める
        let old = try JSONDecoder().decode(AICutPlan.self, from: Data(#"{"keep":[],"parts":[]}"#.utf8))
        XCTAssertTrue(AICutEditor.pauses(from: old, clips: clips).isEmpty)
    }

    // MARK: 聞き直して見つけた言い直し

    func testListeningAgainJoinsTheCutsInside() {
        var plan = TalkCleanupPlan()
        plan.cuts = [TalkCleanupPlan.Cut(start: 2, end: 3, reason: .nonSpeech), TalkCleanupPlan.Cut(start: 6, end: 8.85, reason: .nonSpeech),
                     TalkCleanupPlan.Cut(start: 20, end: 22, reason: .nonSpeech)]
        plan.add([(start: 3.1, end: 8.85)], reason: .retake)
        XCTAssertEqual(plan.cuts.map { $0.reason }, [.nonSpeech, .retake, .nonSpeech])
        XCTAssertEqual(plan.cuts.map { $0.start }, [2, 3, 20], "0.2 秒も無い切れ端は残さない")
        XCTAssertEqual(plan.cuts.map { $0.end }, [3, 8.85, 22])
        XCTAssertTrue(plan.cuts[1].spoken)
        let before = plan.cuts
        plan.add([], reason: .retake)
        XCTAssertEqual(plan.cuts, before)
    }

    /// 前の回に「外す」を選んだ所は、言い直しとは数えず、選んだ所として並べる
    func testChosenPlacesAreNotCalledRetakes() {
        let (original, built) = editedTalk()
        var plan = TalkCleanupPlan()
        plan.add([(start: 12, end: 21)], reason: .chosen)
        XCTAssertEqual(plan.retakeCount, 0)
        XCTAssertNil(plan.summaryText)
        plan.limit(to: CompositionBuilder.totalDuration(for: built))
        XCTAssertEqual(plan.cuts.count, 1)
        let reasons = AutoEditReport.reasons(for: plan, built: built, originals: original.clips)
        XCTAssertEqual(Set(reasons.map(\.kind)), ["choice"])
        XCTAssertEqual(Set(reasons.map(\.text)), [String(localized: "「外す」を選んだ所")])
    }

    // MARK: 声の区間の端

    func testSoundEdgesReachTheEndOfAWord() {
        // 1 秒 20 マス。10〜19 が声と決まった所。v: 声らしい音、n: それ以外の音、.: 音が無い
        let head = String(repeating: ".", count: 10)
        let tail = String(repeating: ".", count: 30)
        let voice = "vvvvvvvvvv"
        func check(_ pattern: String, _ first: Int, _ last: Int, _ note: String = "", line: UInt = #line) {
            let found = HighlightAnalyzer.widened(first: 10, last: 19, loud: pattern.map { $0 != "." },
                                                  voiceLike: pattern.map { $0 == "v" }, windowsPerSecond: 20)
            XCTAssertEqual(found.first, first, note, line: line)
            XCTAssertEqual(found.last, last, note, line: line)
        }
        check(head + voice + tail, 10, 19)
        check(head + voice + "nnnn" + tail, 10, 23, "消え入る語尾は、続いていれば入れる")
        // 0.15 秒の切れ目は越える。0.25 秒の切れ目は、その先に声らしい音があるときだけ
        check(head + voice + "...nn" + tail, 10, 24)
        check(head + voice + ".....vvv" + tail, 10, 27)
        check(head + voice + ".....nnn" + tail, 10, 19, "物音まで声に入れた")
        check(head + voice + ".....v" + tail, 10, 19, "一瞬の音")
        check(head + voice + ".......vvv" + tail, 10, 19, "0.35 秒あいたら別の音")
        // その先が鳴り続ける(曲など)ときは越えない。続いている音は 0.8 秒まで
        check(head + voice + "....." + String(repeating: "v", count: 40), 10, 19, "曲までつないだ")
        check(head + String(repeating: "v", count: 50), 10, 35)
        // 頭の側も同じ
        check("...vv....." + voice + tail, 3, 19)
    }

    // MARK: 切るか迷って残した所

    /// 元の 60 秒のうち 5〜20 秒・24〜50 秒を使った、2 つの切れ端の作品
    private func editedTalk() -> (original: ProjectSnapshot, built: ProjectSnapshot) {
        let whole = clip("talk", seconds: 60)
        var first = whole
        first.startTime = 5
        first.endTime = 20
        var second = clip("talk", seconds: 60)
        second.startTime = 24
        second.endTime = 50
        return (snapshot([whole]), snapshot([first, second]))
    }

    func testDoubtsAreKeptInSourceSeconds() throws {
        let (original, built) = editedTalk()
        let found = [SpokenCheck.Doubt(kind: .search, start: 3, end: 8), SpokenCheck.Doubt(kind: .again, start: 12, end: 21)]
        let doubts = AutoEditReport.doubts(found, built: built, originals: original.clips)
        XCTAssertEqual(doubts.map(\.clip), [0, 0])
        XCTAssertEqual(doubts.map(\.kind), ["search", "again"])
        for (item, want) in zip(doubts, [(8.0, 13.0), (17.0, 30.0)]) {
            XCTAssertEqual(item.start, want.0, accuracy: 0.01)
            XCTAssertEqual(item.end, want.1, accuracy: 0.01)
        }
        // 短すぎる所・別のクリップへまたがる所・頭の見せ場の写しは聞かない
        XCTAssertTrue(AutoEditReport.doubts([.init(kind: .search, start: 3, end: 3.3)], built: built, originals: original.clips).isEmpty)
        let other = clip("other", seconds: 30)
        let two = snapshot([built.clips[0], other])
        XCTAssertTrue(AutoEditReport.doubts([.init(kind: .again, start: 12, end: 18)], built: two,
                                            originals: [original.clips[0], other]).isEmpty)
        var copy = clip("talk", seconds: 60)
        copy.startTime = 8
        copy.endTime = 13
        let hooked = snapshot([copy] + built.clips)
        XCTAssertEqual(AutoEditReport.doubts([.init(kind: .search, start: 0, end: 5), .init(kind: .search, start: 8, end: 13)],
                                             built: hooked, originals: original.clips).count, 1)
    }

    func testRemovingADoubtCanBeUndoneFromTheList() throws {
        let (original, built) = editedTalk()
        let project = EditorProject()
        project.restore(built)
        var report = AutoEditReport(original: original, reasons: [.init(clip: 0, start: 20, end: 24, text: "話していない所")])
        report.doubts = [.init(clip: 0, start: 17, end: 30, kind: "again"), .init(clip: 0, start: 40, end: 44, kind: "search")]
        report.recipe = .init(settings: AutoEditSettings(), order: "", keeps: [], editableClipIDs: [built.clips[1].id])
        project.autoEditReport = report
        let open = report.openDoubts(in: project.snapshot())
        XCTAssertEqual(open.count, 2)
        XCTAssertEqual(open[0].start, 12, accuracy: 0.01)
        XCTAssertEqual(open[0].end, 21, accuracy: 0.01)
        XCTAssertEqual(open[1].start, 31, accuracy: 0.01)

        let before = CompositionBuilder.totalDuration(for: project.snapshot())
        let done = try XCTUnwrap(project.removeDoubt(open[0].doubt))
        XCTAssertEqual(done.time, 12, accuracy: 0.01)
        XCTAssertEqual(done.seconds, 9, accuracy: 0.02)
        XCTAssertEqual(before - CompositionBuilder.totalDuration(for: project.snapshot()), 9, accuracy: 0.02)
        // 外した所は残っていない。もう 1 つの所は、詰まった先の時刻で聞く
        for clip in project.clips {
            XCTAssertLessThanOrEqual(min(clip.endTime, 30) - max(clip.startTime, 17), 0.02)
        }
        let after = try XCTUnwrap(project.autoEditReport)
        XCTAssertEqual(after.doubts?.first?.removed, true)
        XCTAssertNil(after.doubts?.first?.isAutomatic)
        XCTAssertEqual(after.recipe?.editableClipIDs, [built.clips[1].id], "分かれていないのに、直せるクリップが変わった")
        let rest = after.openDoubts(in: project.snapshot())
        XCTAssertEqual(rest.map(\.doubt.kind), ["search"])
        XCTAssertEqual(rest.first?.start ?? 0, 22, accuracy: 0.02)
        // もう一度押しても、別の所を切らない
        XCTAssertNil(project.removeDoubt(open[0].doubt))

        // 「カットした場面」に理由つきで並び、戻せる
        let cuts = after.cutScenes(current: project.clips)
        let mine = cuts.filter { $0.reason == String(localized: "「外す」を選んだ所") }
        XCTAssertFalse(mine.isEmpty, "\(cuts.map { ($0.reason, $0.scene.start, $0.scene.end) })")
        XCTAssertFalse(mine.contains { $0.isManual })
        XCTAssertNotNil(project.restoreCutScene(mine[0].scene, from: after))
        // 戻したら、作り直しても外さない
        var changed = after
        changed.rememberRestoredScene(mine[0].scene)
        XCTAssertEqual(changed.doubts?.map(\.removed), [false, nil])

        // 「そのまま」を選ぶと、もう聞かない(作品は変わらない)
        let clips = project.clips
        project.keepDoubt(rest[0].doubt)
        XCTAssertEqual(project.clips, clips)
        XCTAssertEqual(project.autoEditReport?.doubts?.last?.removed, false)
        XCTAssertTrue(project.autoEditReport?.openDoubts(in: project.snapshot()).isEmpty == true)
    }

    /// 「聞かずに外す」を選んであるとき。できあがりに無い所は外さず、数にも入れない
    func testDoubtsAreRemovedWithoutAsking() {
        let (original, built) = editedTalk()
        let project = EditorProject()
        project.restore(built)
        let before = CompositionBuilder.totalDuration(for: project.snapshot())
        let done = project.removeDoubts([.init(clip: 0, start: 17, end: 30, kind: "again"), .init(clip: 0, start: 21, end: 23, kind: "search")],
                                        originals: original.clips)
        XCTAssertEqual(done.map(\.removed), [true, nil])
        XCTAssertEqual(done.map(\.isAutomatic), [true, nil])
        XCTAssertNotEqual(done[0].reason.text, String(localized: "「外す」を選んだ所"), "選んでいないのに、選んだと書いている")
        XCTAssertEqual(before - CompositionBuilder.totalDuration(for: project.snapshot()), 9, accuracy: 0.02)
        XCTAssertEqual(done[0].reason.kind, "choice")
        XCTAssertEqual(done[0].reason.start, 17)

        let saved = UserDefaults.standard.string(forKey: DoubtTaste.key)
        defer { UserDefaults.standard.set(saved, forKey: DoubtTaste.key) }
        UserDefaults.standard.removeObject(forKey: DoubtTaste.key)
        XCTAssertEqual(DoubtTaste.current, .ask)
        UserDefaults.standard.set("remove", forKey: DoubtTaste.key)
        XCTAssertEqual(DoubtTaste.current, .remove)
        UserDefaults.standard.set("unknown", forKey: DoubtTaste.key)
        XCTAssertEqual(DoubtTaste.current, .ask)
    }

    /// 作り直すときは、前に選んだ答えだけを、今回の元の作品の番号に直して使う
    func testAnswersAreCarriedToTheNextEdit() {
        let (original, _) = editedTalk()
        var report = AutoEditReport(original: original)
        report.doubts = [.init(clip: 0, start: 17, end: 30, kind: "again", removed: true),
                         .init(clip: 0, start: 40, end: 44, kind: "search", removed: false),
                         .init(clip: 0, start: 50, end: 55, kind: "search")]
        XCTAssertTrue(AutoEditReport.answeredDoubts(nil, originals: original.clips).isEmpty)
        XCTAssertEqual(AutoEditReport.answeredDoubts(report, originals: original.clips).map(\.removed), [true, false])
        // 「聞かずに外す」で外した所は、選んだ答えではない。戻したら、そのまま残すと選んだことになる
        var automatic = report
        automatic.doubts?[0].isAutomatic = true
        XCTAssertEqual(AutoEditReport.answeredDoubts(automatic, originals: original.clips).map(\.removed), [false])
        automatic.rememberRestoredScene(AutoEditScene(clipIndex: 0, clipID: original.clips[0].id, start: 17, end: 30))
        XCTAssertEqual(AutoEditReport.answeredDoubts(automatic, originals: original.clips).map(\.removed), [false, false])
        let other = clip("other", seconds: 20)
        let moved = AutoEditReport.answeredDoubts(report, originals: [other, original.clips[0]])
        XCTAssertEqual(moved.map(\.clip), [1, 1])
        XCTAssertEqual(moved.first?.hint(in: [other, original.clips[0]]), AutoEditShotHint(clipID: original.clips[0].id, start: 17, end: 30))
        XCTAssertTrue(AutoEditReport.answeredDoubts(report, originals: [other]).isEmpty)
    }

    /// 途中を外して 2 つに分かれたクリップは、うしろ側も「もう少し短く」などで直せる
    func testTheRestOfASplitClipStaysEditable() throws {
        let whole = clip("talk", seconds: 60)
        let added = clip("added", seconds: 20)
        let project = EditorProject()
        project.restore(snapshot([whole, added]))
        var report = AutoEditReport(original: snapshot([whole]))
        report.doubts = [.init(clip: 0, start: 20, end: 30, kind: "again")]
        report.recipe = .init(settings: AutoEditSettings(), order: "", keeps: [], editableClipIDs: [whole.id])
        project.autoEditReport = report
        XCTAssertNotNil(project.removeDoubt(report.doubts![0]))
        XCTAssertEqual(project.clips.count, 3)
        XCTAssertEqual(project.autoEditReport?.recipe?.editableClipIDs, [project.clips[0].id, project.clips[1].id],
                       "分かれたうしろ側が入っていない、または、あとから足したクリップまで入れている")
        // あとから足したクリップが分かれても、自動で短くしてよいことにはしない
        var other = try XCTUnwrap(project.autoEditReport?.recipe)
        let known = Set(project.clips.map(\.id))
        other.followSplits(in: project.clips + [added.duplicated()], before: known)
        XCTAssertEqual(other.editableClipIDs, project.autoEditReport?.recipe?.editableClipIDs)
    }

    func testDoubtsSurviveSaveAndReopen() throws {
        let url = MediaStore.mediaDirectory.appendingPathComponent("doubt-test-\(UUID().uuidString).mov")
        try FileManager.default.createDirectory(at: MediaStore.mediaDirectory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let whole = Clip(url: url, duration: 30, naturalSize: CGSize(width: 1080, height: 1920), preferredTransform: .identity,
                         hasAudio: true, thumbnail: nil, name: "a")
        for doubts in [nil, [AutoEditReport.Doubt(clip: 0, start: 3, end: 9, kind: "again", removed: false),
                             AutoEditReport.Doubt(clip: 0, start: 12, end: 15, kind: "search")]] {
            var saved = snapshot([whole])
            var report = AutoEditReport(original: saved, reasons: [], usedAI: true)
            report.doubts = doubts
            saved.autoEditReport = report
            let id = UUID()
            XCTAssertTrue(ProjectStore.saveNow(saved, projectID: id))
            guard case .loaded(let opened, _) = ProjectStore.open(projectID: id) else { return XCTFail("開けない") }
            XCTAssertEqual(opened.autoEditReport?.doubts, doubts)
        }
    }
}
