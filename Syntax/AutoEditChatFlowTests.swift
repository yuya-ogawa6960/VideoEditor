import SwiftUI
import UIKit
import XCTest
@testable import VideoEditor

/// おまかせ編集の会話を、本物の画面で最初から最後まで動かす(書く → できる → 直す → 元に戻す、AI に頼む)。
/// 動画は合成した短いもの(声なし。音声認識の許可を聞かれないように)。曲は付けない(通信しないように)。
/// AI のサーバーの代わりは AICutEditor.testServer(どこにも送らず、ポイントも使わない)
final class AutoEditChatFlowTests: XCTestCase {
    private static var files: [URL] = []

    private final class Found<Value> {
        var value: Result<Value, Error>?
    }

    /// 時間のかかる用意を、画面を止めずに待つ
    @MainActor
    static func waitFor<Value>(_ work: @escaping @MainActor () async throws -> Value) throws -> Value {
        let found = Found<Value>()
        Task { @MainActor in
            do {
                found.value = .success(try await work())
            } catch {
                found.value = .failure(error)
            }
        }
        let limit = Date().addingTimeInterval(600)
        while found.value == nil, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        return try XCTUnwrap(found.value, "用意できなかった").get()
    }

    /// 開いているおまかせ編集の画面と、その手と目
    @MainActor
    final class Talk {
        let project = EditorProject()
        let history = EditorHistory()
        let player = PlayerController()
        let probe = AutoEditChatProbe()
        private(set) var exports = 0
        /// 編集画面に出す一言
        private(set) var notes: [String] = []
        private var window: UIWindow?
        /// 一度終わらなかったら、そのあとは待たない(検査全体が何時間もかからないように)
        private var isStuck = false

        /// clip: このクリップだけを編集するとき
        init(_ snapshot: ProjectSnapshot, id: UUID? = nil, clip: UUID? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "画面が無い")
            project.restore(snapshot)
            AutoEditSheetView.probe = probe
            let sheet = AutoEditSheetView(project: project, player: player, history: history, recoveryProjectID: id, onlyClipID: clip,
                                          onExport: { [weak self] in self?.exports += 1 },
                                          onApplied: { [weak self] note in if let note { self?.notes.append(note) } })
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.rootViewController = UIHostingController(rootView: sheet.vmSkinRoot())
            window.isHidden = false
            self.window = window
            wait(file: file, line: line)
        }

        func close() {
            AutoEditSheetView.probe = nil
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }

        /// 作り終わる・直し終わるまで待つ
        func wait(file: StaticString = #filePath, line: UInt = #line) {
            let limit = Date().addingTimeInterval(isStuck ? 1 : 300)
            while !probe.waiting.isEmpty || probe.isBusy, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            isStuck = !probe.waiting.isEmpty || probe.isBusy
            XCTAssertFalse(isStuck, "終わらない: \(probe.chat.stage)", file: file, line: line)
        }

        func act(_ action: AutoEditChatAction, file: StaticString = #filePath, line: UInt = #line) {
            probe.waiting.append(action)
            wait(file: file, line: line)
            print("CHAT \(action) → \(probe.chat.stage) \(answers) \(String(format: "%.1f", seconds)) 秒")
        }

        func send(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
            act(.send(text), file: file, line: line)
        }

        /// 作り方のシートで選ぶ。makes: 「この作り方で作る」を押すか(押さなければ「完了」)
        func pick(_ style: TrendPick, makes: Bool, file: StaticString = #filePath, line: UInt = #line) {
            probe.styles = (pick: style, makes: makes)
            wait(file: file, line: line)
            print("CHAT シート \(String(describing: style.style)) → \(probe.chat.stage) \(answers) \(String(format: "%.1f", seconds)) 秒")
        }

        /// 「続きを作らなくていいですか？」への返事(true: 作らない)
        func giveUp(_ yes: Bool, file: StaticString = #filePath, line: UInt = #line) {
            probe.givesUp = yes
            wait(file: file, line: line)
        }

        /// 最後に頼んだあとに、アプリが言ったこと
        var answers: [String] {
            let lines = probe.chat.lines
            let last = lines.lastIndex { $0.speaker == .user } ?? -1
            return lines[(last + 1)...].filter { $0.speaker == .app || $0.speaker == .trouble }.map(\.text)
        }

        var seconds: Double { CompositionBuilder.totalDuration(for: project.snapshot()) }
        var stage: AutoEditChat.Stage { probe.chat.stage }
    }

    /// 縦の動画 2 本(14 秒と 16 秒)
    @MainActor
    private func sample() throws -> ProjectSnapshot {
        try Self.waitFor { try await AutoEditHarness.loadInput(urls: try await Self.footage(), bgmURL: nil).snapshot }
    }

    @MainActor
    private static func footage() async throws -> [URL] {
        if files.count == 2 { return files }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutoEditChatFlow", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var made: [URL] = []
        for (index, seconds) in [14.0, 16.0].enumerated() {
            let url = folder.appendingPathComponent("chat\(index).mov")
            let spec = SyntheticClipSpec(name: "chat\(index)", width: 360, height: 640, duration: seconds,
                                         visuals: [(.moving, 5), (.cuts, 6), (.moving, 4)],
                                         sounds: [(.silence, 4), (.tones, 3), (.silence, 3)], seed: UInt64(40 + index))
            try await SyntheticFootage.writeClip(spec, to: url)
            made.append(url)
        }
        files = made
        return made
    }

    @MainActor
    private func forgetDraft() { Self.forgetDraft() }

    @MainActor
    static func forgetDraft() {
        AutoEditDraft.order = ""
        AutoEditDraft.keeps = []
        AutoEditDraft.trend = TrendPick()
        AutoEditDraft.clipIDs = []
        AutoEditDraft.onlyClipID = nil
        AutoEditDraft.wish = nil
    }

    /// 吹き出しは短く(「文字が多い」と言われたので)
    @MainActor
    private func checkLinesAreShort(_ talk: Talk, file: StaticString = #filePath, line: UInt = #line) {
        let limit = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? 40 : 90
        for item in talk.probe.chat.lines where item.speaker != .user {
            XCTAssertLessThanOrEqual(item.text.count, limit, item.text, file: file, line: line)
        }
    }

    // MARK: 無料で

    @MainActor
    func testMakesFixesAndUndoesInOneConversation() throws {
        forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let talk = try Talk(sample())
        defer { talk.close() }
        let original = talk.project.snapshot()
        XCTAssertEqual(talk.stage, .start)
        XCTAssertTrue(talk.probe.chat.lines.isEmpty)

        // できないことだけを頼まれたら、黙って作り始めない
        talk.send("ズームを入れて")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers.count, 1)
        XCTAssertTrue(talk.answers[0].contains("ズーム"), talk.answers[0])
        XCTAssertNil(talk.probe.offer.price)
        XCTAssertEqual(talk.project.snapshot(), original)

        // 続けて書いたら、質問なしですぐできる
        talk.send("BGMなしで、もっと明るく")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers.count, 1)
        XCTAssertNotNil(talk.project.autoEditReport?.recipe)
        XCTAssertFalse(EditMusic.hasMusic(talk.project.snapshot()))
        XCTAssertTrue(talk.project.clips.allSatisfy { abs($0.filter.adjustments.exposure - 0.3) < 0.01 })
        XCTAssertEqual(talk.project.autoEditReport?.recipe?.looks, ["brighter"])
        XCTAssertNil(talk.probe.result?.aiPrice)
        XCTAssertEqual(talk.probe.result?.canUndo, true)
        XCTAssertEqual(talk.probe.result?.after ?? 0, talk.seconds, accuracy: 0.01)
        XCTAssertEqual(talk.probe.result?.before ?? 0, CompositionBuilder.totalDuration(for: original), accuracy: 0.1)

        // その場で終わる直し
        let made = talk.seconds
        talk.send("最初の1秒を切って")
        XCTAssertEqual(talk.answers, [String(localized: "切りました。")])
        XCTAssertEqual(talk.seconds, made - 1, accuracy: 0.15)
        talk.send("元に戻して")
        XCTAssertEqual(talk.answers, [String(localized: "元に戻しました。")])
        XCTAssertEqual(talk.seconds, made, accuracy: 0.01)

        talk.send("正方形にして、タイトルは「夏の思い出」")
        XCTAssertEqual(talk.project.canvas.aspect, .square)
        XCTAssertEqual(talk.project.titleCards.first { $0.start < 0.5 }?.title, "夏の思い出")
        XCTAssertEqual(talk.answers.count, 2)

        talk.send("もう少し短くして")
        XCTAssertEqual(talk.answers, [String(localized: "短くしました。")])
        XCTAssertLessThan(talk.seconds, made - 0.4)

        // AI にしか分からない頼み: 正直に言って、何も変えない
        let present = talk.project.snapshot()
        let laughing = AutoEditChat.quoted(AutoEditOrder.reading("笑っている所を多めに").scenes)
        talk.send("笑っている所を多めに")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers, [String(localized: "\(laughing)は、自動では探せません。")])
        XCTAssertEqual(talk.project.snapshot(), present)

        // 混ざっていたら、できることだけ先にする
        talk.send("もっと暗く。あと、笑っている所を多めに")
        XCTAssertEqual(talk.answers, [String(localized: "暗くしました。"), String(localized: "\(laughing)は、自動では探せません。")])
        XCTAssertTrue(talk.project.clips.allSatisfy { abs($0.filter.adjustments.exposure) < 0.01 })

        talk.send("どうやって保存するの?")
        XCTAssertEqual(talk.answers, [String(localized: "質問には答えられません。したい編集を書いてください。")])
        talk.send("ありがとう")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.exports, 0)
        talk.send("書き出して")
        XCTAssertEqual(talk.exports, 1)
        checkLinesAreShort(talk)

        // この画面でしたことは、作る前まで 1 つずつ戻せる
        for _ in 0..<12 where talk.stage == .result { talk.act(.undo) }
        XCTAssertEqual(talk.stage, .start)
        XCTAssertEqual(talk.project.snapshot(), original)
        talk.act(.undo)
        XCTAssertEqual(talk.answers, [String(localized: "これ以上は戻せません。")])
        XCTAssertEqual(talk.project.snapshot(), original)
    }

    /// 「もう少し短く」は、声の無い所がもう無くても断らない。長くするときは、前の回に切った場面も、元の動画から戻す
    @MainActor
    func testShortensAgainAndGrowsBackToTheFirstVideo() throws {
        forgetDraft()
        // 元の動画から作り直す前に控えを取るので、作品に名前が要る
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let whole = talk.seconds
        // 数字で頼まれた長さは、超えない(前は 16 秒でもできたことにしていた)
        talk.send("BGMなしで15秒に")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertLessThanOrEqual(talk.seconds, 15.04)
        XCTAssertGreaterThan(talk.seconds, 12)

        for _ in 0..<2 {
            let before = talk.seconds
            talk.act(.quick(.shorter))
            XCTAssertEqual(talk.stage, .result)
            XCTAssertEqual(talk.answers, [String(localized: "短くしました。")])
            XCTAssertLessThan(talk.seconds, before - 0.4)
        }

        talk.send("全部使って")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.seconds, whole, accuracy: 3)

        // 2 回続けて短く作り直すと、いまの回の記録には 15 秒分しか無い
        // 静かな所だけでは足りないときは、少し長いままのことがある(8% まで)
        for wanted in [15.0, 7] {
            talk.send("\(Int(wanted))秒にして")
            print("CHAT length \(wanted): \(talk.seconds)")
            XCTAssertLessThanOrEqual(talk.seconds, wanted * 1.08 + 0.05)
            XCTAssertGreaterThan(talk.seconds, wanted * 0.75)
        }
        talk.project.textClips.append(TextClip(text: "手で足した文字", start: 1))
        let present = talk.project.snapshot()

        // 元の動画から作ると、手で直した所が消える。先に言って、待つ
        talk.send("25秒にして")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers, [String(localized: "手で直した所は、作り直しになります。")])
        XCTAssertNil(talk.probe.offer.price)
        XCTAssertTrue(talk.probe.offer.canForget)
        XCTAssertEqual(talk.project.snapshot(), present)
        // ボタンの代わりに書いてもよい。どちらとも取れる返事では進めない
        talk.send("いいです")
        XCTAssertEqual(talk.answers, [String(localized: "下のボタンで選んでください。")])
        XCTAssertEqual(talk.stage, .offer)
        talk.send("いいえ")
        XCTAssertEqual(talk.answers, [String(localized: "キャンセルしました。")])
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.project.snapshot(), present)

        talk.send("25秒にして")
        XCTAssertEqual(talk.stage, .offer)
        talk.send("はい、作って")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.seconds, 25, accuracy: 4)
        XCTAssertFalse(talk.project.textClips.contains { $0.text == "手で足した文字" })

        // 長くしたあとでも短くできる。「テンポよく」も、無言の所がもう無いからと断らない
        for change in [AutoEditTalk.QuickChange.longer, .shorter, .faster, .faster] {
            let before = talk.seconds
            talk.act(.quick(change))
            XCTAssertEqual(talk.answers, [AutoEditChat.done(change)])
            XCTAssertTrue(change.addsFootage ? talk.seconds > before + 0.4 : talk.seconds < before - 0.2, "\(before) → \(talk.seconds)")
        }

        // 元の動画より長くはできない: できるだけ長くして、足りなかったと言う
        talk.send("2分にして")
        XCTAssertEqual(talk.seconds, whole, accuracy: 3)
        let short = try XCTUnwrap(AutoEditChat.shortfall(asked: 120, actual: talk.seconds))
        XCTAssertTrue(talk.answers.contains(short), talk.answers.description)
        checkLinesAreShort(talk)
    }

    /// 「もう少し長く」を選んでもらっている間に、ほかの直しをしても、その頼みを忘れない(前は、黙って消えた)
    @MainActor
    func testAWaitingLongerIsAskedAgain() throws {
        forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        talk.send("BGMなしで15秒に")
        talk.send("7秒にして")
        XCTAssertEqual(talk.stage, .result)
        talk.project.textClips.append(TextClip(text: "手で足した文字", start: 1))
        // 前の回に切った場面は、元の動画にしか無い
        for _ in 0..<6 where talk.stage == .result { talk.act(.quick(.longer)) }
        let loss = String(localized: "手で直した所は、作り直しになります。")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers.last, loss)
        let before = talk.seconds
        talk.send("もっと明るく")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers, [String(localized: "明るくしました。"), loss])
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertGreaterThan(talk.seconds, before + 0.4)
        XCTAssertTrue(talk.project.clips.allSatisfy { abs($0.filter.adjustments.exposure - 0.3) < 0.01 })
        XCTAssertEqual(talk.probe.text, "")
        checkLinesAreShort(talk)
    }

    /// 「もう少し長く」だけを選んでもらっている間に「元に戻して」と頼まれたら、その頼みは入力欄に戻す(前は、黙って消えた)
    @MainActor
    func testAWaitingLongerComesBackAfterUndo() throws {
        forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        talk.send("BGMなしで15秒に")
        talk.send("7秒にして")
        XCTAssertEqual(talk.stage, .result)
        talk.project.textClips.append(TextClip(text: "手で足した文字", start: 1))
        for _ in 0..<6 where talk.stage == .result { talk.act(.quick(.longer)) }
        XCTAssertEqual(talk.stage, .offer)
        talk.send("元に戻して")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.probe.text, AutoEditTalk.QuickChange.longer.label)
        checkLinesAreShort(talk)
    }

    /// サインインしていない人にも、AI で作れることと使うポイントを見せて、押したときにサインインをすすめる。無料ではすぐ作れる
    @MainActor
    func testSomeoneNotSignedInSeesThePriceAndCanStillMakeItFree() throws {
        try XCTSkipIf(AccountService.shared.isSignedIn, "サインインしてある")
        forgetDraft()
        let talk = try Talk(sample())
        defer { talk.close() }
        let original = talk.project.snapshot()
        talk.send("BGMなしで、笑っている所を多めに")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.probe.offer.price, String(localized: "\(50.formatted())ポイント"))
        XCTAssertTrue(talk.probe.offer.canMakeFree)
        // 無料で作ると何が入らないかも、押す前に分かる
        let missed = AutoEditChat.quoted(AutoEditOrder.reading("笑っている所を多めに").scenes)
        XCTAssertFalse(missed.isEmpty)
        XCTAssertEqual(talk.probe.offer.freeNote, String(localized: "\(missed)は入りません。"))
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .trouble(.signIn, offersFree: true))
        XCTAssertEqual(talk.answers.last, String(localized: "サインインが必要です。"))
        XCTAssertEqual(talk.project.snapshot(), original)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.project.autoEditReport?.usedAI, false)
        checkLinesAreShort(talk)
    }

    /// 編集画面の「5分に収める」から開くと、その頼みをすぐ送る(書きかけの文は残す)。
    /// 少しだけ短くするときは、残した場面はそのままで、静かな所を詰めて、ちょうどの長さにする
    @MainActor
    func testAWaitingWishIsSentOnOpeningAndASmallCutIsExact() throws {
        forgetDraft()
        AutoEditDraft.wish = "BGMなしで15秒に"
        let first = try Talk(sample())
        XCTAssertNil(AutoEditDraft.wish)
        XCTAssertEqual(first.stage, .result)
        XCTAssertEqual(first.seconds, 15, accuracy: 3)
        let made = first.project.snapshot()
        let length = Int((first.seconds + 0.05).rounded(.down)) - 1
        first.close()

        AutoEditDraft.wish = "\(length)秒にして"
        AutoEditDraft.order = "もっと明るく"
        AutoEditDraft.clipIDs = Set(made.clips.map(\.id))
        let again = try Talk(made)
        defer { again.close() }
        XCTAssertNil(AutoEditDraft.wish)
        XCTAssertEqual(again.probe.chat.lines.first?.speaker, .user)
        XCTAssertEqual(again.probe.text, "もっと明るく")
        XCTAssertEqual(again.stage, .result)
        XCTAssertEqual(again.answers, [AutoEditChat.fitted(Double(length))])
        XCTAssertLessThanOrEqual(again.seconds, Double(length) + 0.0051)
        XCTAssertGreaterThan(again.seconds, Double(length) - 0.31)
        // 次の直しで、元の長さに戻らない
        XCTAssertEqual(again.project.autoEditReport?.recipe?.settings.targetDuration ?? 0, again.seconds, accuracy: 0.01)
        XCTAssertTrue(Set(made.clips.map(\.id)).isSubset(of: again.project.clips.map(\.id)))
        XCTAssertFalse(HandEdits.exist(in: again.project.snapshot()))
        // 一度で戻せる
        again.act(.undo)
        XCTAssertEqual(again.project.snapshot().clips, made.clips)
        checkLinesAreShort(again)
    }

    /// 5 分 30 秒・5 分 4 秒の動画で「5分に収めて」: 無料のまま書き出せる長さでできあがる
    /// (前は、ほんの少しだけ長い動画だと、ほとんど同じ長さなので全部使ってよいことになり、書き出せないままだった)
    @MainActor
    func testFitsTheLengthOfThePlan() throws {
        let limit = try XCTUnwrap(PlanStore.shared.exportLimit)
        for over in [30.0, 4] {
            forgetDraft()
            var long = try sample()
            let pair = long.clips
            long.clips = (0..<Int(limit / 30) + 1).flatMap { _ in pair.map { $0.duplicated() } }
            while let last = long.clips.last, CompositionBuilder.totalDuration(for: long) - last.outputDuration >= limit + over { long.clips.removeLast() }
            long.clips[long.clips.count - 1].endTime -= max(0, CompositionBuilder.totalDuration(for: long) - limit - over)
            XCTAssertEqual(CompositionBuilder.playbackDuration(for: long), limit + over, accuracy: 0.05)
            AutoEditDraft.wish = PlanLengthFit.wish(Int(limit / 60))
            let started = Date()
            let talk = try Talk(long)
            defer { talk.close() }
            XCTAssertEqual(talk.stage, .result)
            let length = CompositionBuilder.playbackDuration(for: talk.project.snapshot())
            print("LAB plan +\(over): \(length) s, made in \(Date().timeIntervalSince(started)) s")
            XCTAssertGreaterThan(length, limit * 0.8)
            XCTAssertNil(PlanStore.shared.exportBlock(resolution: .hd720, duration: length), "\(length) 秒")
            // 頼んだ長さは、頼んだとおりに覚えている
            XCTAssertEqual(talk.project.autoEditReport?.recipe?.settings.targetDuration, limit)
        }
    }

    /// 「◯分以内に」: もう短ければ長くしない(前は、その長さまで長くしていた)。あとの直しでも、AI で作り直しても、超えない
    @MainActor
    func testAnUpperLimitHoldsInTheWholeConversation() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        var sent: [[String: Any]] = []
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { body in
            sent.append(body)
            return Self.plan
        }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        func most() -> Double? { talk.project.autoEditReport?.recipe?.settings.most }

        talk.send("BGMなしで、インスタに上げるから15秒以内で")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertLessThanOrEqual(talk.seconds, 15.04)
        XCTAssertGreaterThan(talk.seconds, 9)
        XCTAssertEqual(most(), 15)

        // もう収まっている: 動画は変えないで、上限だけを覚える
        let clips = talk.project.clips
        talk.send("20秒以内にして")
        XCTAssertEqual(talk.answers, [String(localized: "もう、そうしてあります。")])
        XCTAssertEqual(talk.project.clips, clips)
        XCTAssertEqual(most(), 20)
        XCTAssertFalse(HandEdits.exist(in: talk.project.snapshot()))

        // 少しだけ短く
        let length = Double(Int(talk.seconds.rounded(.down)) - 1)
        talk.send("\(Int(length))秒以内にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertLessThanOrEqual(talk.seconds, length + 0.04)
        XCTAssertEqual(most(), length)
        // 長さを言わない作り直しでも、長くならない
        talk.send("撮った順に並べて")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertLessThanOrEqual(talk.seconds, length + 0.04)
        // 「AIで作り直す」にも、短くした長さと上限を渡す(前は、直す前の長さで頼んでいた)
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(sent.count, 1)
        XCTAssertLessThanOrEqual(try XCTUnwrap(sent.first?["seconds"] as? Double), length + 0.04)
        XCTAssertEqual(sent.first?["longest"] as? Double, length)

        // もっと長くと頼まれたら、上限を忘れる。AI が選んだ場面はそのままで、切った場面を戻して、頼まれた長さにする
        // (前は、つなぎの効果がある所に戻せず、20 秒のまま「長くしました」と言っていた)
        let chosen = talk.project.clips
        talk.send("25秒にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers, [AutoEditChat.done(.longer)])
        XCTAssertEqual(talk.seconds, 25, accuracy: 1.1)
        XCTAssertNil(most())
        XCTAssertEqual(talk.project.autoEditReport?.isFromAI, true)
        for clip in chosen {
            let kept = talk.project.clips.first { $0.id == clip.id }
            XCTAssertEqual(kept?.startTime, clip.startTime)
            XCTAssertEqual(kept?.endTime, clip.endTime)
        }
        XCTAssertEqual(sent.count, 1)
        checkLinesAreShort(talk)
    }

    /// AI に頼むか選んでもらっている間に続けて書いた長さは、先に頼まれた長さから数える。
    /// 何も書かずに送っても、選んでもらっている頼みは AI に届く(前は、ポイントだけ使って、頼みが届かなかった)
    @MainActor
    func testWhatIsWrittenAfterAnOpenWish() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        var sent: [[String: Any]] = []
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { body in
            sent.append(body)
            return Self.plan
        }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        func most() -> Double? { talk.project.autoEditReport?.recipe?.settings.most }
        let open = "弟の笑っている所だけ使って"
        /// 会話では、短い名前で言う
        let name = "弟の笑っている所"
        talk.send("BGMなしで20秒に")
        XCTAssertEqual(talk.stage, .result)
        let first = talk.seconds

        // 15 秒 → 12 秒
        talk.send("15秒にして、" + open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("3秒短くして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains(name), "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 12, accuracy: 0.6)
        while abs(talk.seconds - first) > 0.05, talk.probe.result?.canUndo == true { talk.act(.undo) }
        XCTAssertEqual(talk.seconds, first, accuracy: 0.05)

        // 上限のあとの、はっきりした長さ
        talk.send("30秒以内で、" + open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.send("16秒にして")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.act(.makeFree)
        XCTAssertEqual(talk.seconds, 16, accuracy: 0.6, "\(talk.answers)")
        XCTAssertEqual(most(), 30)
        while abs(talk.seconds - first) > 0.05, talk.probe.result?.canUndo == true { talk.act(.undo) }

        // 「こだわり設定」で選んだ長さは、何も書かずに送っても・すぐボタンを押しても使う
        talk.send(open)
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        talk.probe.length = 13
        talk.wait()
        XCTAssertEqual(talk.stage, .offer)
        talk.send("")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        XCTAssertTrue(talk.answers.joined().contains(name), "\(talk.answers)")
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue((sent.first?["order"] as? String)?.contains(open) == true, "\(String(describing: sent.first?["order"]))")
        XCTAssertEqual(sent.first?["seconds"] as? Double, 13)
        XCTAssertTrue(talk.project.autoEditReport?.recipe?.order.contains(open) == true)
        checkLinesAreShort(talk)
    }

    /// もう頼まれた長さの動画は、作り直さない(前は、作り直して、かえって短くなることがあった)。
    /// 1 秒だけ長くするときも、切った場面を戻す
    @MainActor
    func testTheAskedLengthIsAlreadyThere() throws {
        forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let already = String(localized: "もう、その長さになっています。")
        talk.send("BGMなしで15秒に")
        let length = Int(talk.seconds.rounded(.down)) - 1
        talk.send("\(length)秒にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, Double(length), accuracy: 0.3, "\(talk.answers)")
        let present = talk.project.snapshot()
        talk.send("\(length)秒にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers, [already])
        XCTAssertEqual(talk.project.snapshot(), present)
        // ほかの直しと一緒でも、動画は切り直さない
        talk.send("もっと明るくして、\(length)秒にして")
        XCTAssertEqual(talk.answers.last, already, "\(talk.answers)")
        XCTAssertEqual(talk.project.clips.map(\.startTime), present.clips.map(\.startTime))
        talk.send("\(length + 1)秒にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.answers, [AutoEditChat.done(.longer)])
        XCTAssertEqual(talk.seconds, Double(length + 1), accuracy: 0.4)
        // 「倍の長さに」は、数字で言っていなくても、長くする頼み
        talk.send("倍の長さにして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertGreaterThan(talk.seconds, Double(length) * 1.6, "\(talk.answers)")
        checkLinesAreShort(talk)
    }

    /// 頼まれた長さにできないとき(元の動画を使いきっている・これより短くできない)は、そう伝える。前は「もう、その長さになっています。」と言っていた
    @MainActor
    func testALengthThatCannotBeReachedIsSaid() throws {
        forgetDraft()
        AICutEditor.isClosedForTest = true
        defer { AICutEditor.isClosedForTest = false }
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        talk.send("BGMなしで全部使って")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertGreaterThan(talk.seconds, 29)
        let whole = talk.project.snapshot()
        let short = try XCTUnwrap(AutoEditChat.shortfall(asked: 60, actual: talk.seconds))
        talk.send("1分にして")
        XCTAssertEqual(talk.answers, [short])
        talk.send("10秒長くして")
        XCTAssertEqual(talk.answers, [AutoEditChat.cannot(.longer)])
        XCTAssertEqual(talk.project.snapshot(), whole)
        talk.send("5秒にして")
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 5, accuracy: 0.6)
        let smallest = talk.project.snapshot()
        talk.send("3秒にして")
        XCTAssertEqual(talk.answers, [AutoEditChat.cannot(.shorter)])
        XCTAssertEqual(talk.project.snapshot(), smallest)
        checkLinesAreShort(talk)
    }

    /// 選んでもらっている間に「こだわり設定」で選んだ長さが、書いた長さより先。✗ で、書いた長さに戻る
    @MainActor
    func testALengthPickedWhileAWishWaits() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in throw AICutError.connectionLost }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        func pick(_ seconds: Double) {
            talk.probe.length = seconds
            talk.wait()
            XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        }
        // 新しく作る頼み
        talk.send("1分で、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        pick(18)
        XCTAssertEqual(talk.probe.settings.targetDuration, 18)
        talk.act(.removePick(.length))
        XCTAssertEqual(talk.probe.settings.targetDuration, 60)
        pick(18)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, 18, accuracy: 2)
        // 1 分に届かなかったとは言わない
        let short = try XCTUnwrap(AutoEditChat.shortfall(asked: 60, actual: talk.seconds))
        XCTAssertFalse(talk.answers.contains(short), "\(talk.answers)")

        // できあがりへの直し: いまの長さをもう一度選んでも、書いた長さではなく、選んだ長さにする
        let before = talk.seconds
        talk.send("25秒にして、弟の技だけ使って")
        XCTAssertEqual(talk.stage, .offer, "\(talk.answers)")
        pick(talk.probe.settings.targetDuration)
        talk.act(.makeFree)
        XCTAssertEqual(talk.stage, .result, "\(talk.answers)")
        XCTAssertEqual(talk.seconds, before, accuracy: 2, "\(talk.answers)")
        checkLinesAreShort(talk)
    }

    /// 「〜しないで」で、反対のことをしない。切らないでと言われた所は、そのあとの直しでも切らない
    @MainActor
    func testRefusalsLeaveTheMovieAlone() throws {
        forgetDraft()
        let talk = try Talk(sample())
        defer { talk.close() }
        talk.send("BGMは入れないで、20秒に")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertFalse(EditMusic.hasMusic(talk.project.snapshot()))
        talk.send("タイトルは「忘れないで」")
        XCTAssertEqual(talk.project.titleCards.first?.title, "忘れないで")

        let present = talk.project.snapshot()
        for text in ["タイトルは消さないで", "字幕は付けないで", "もっと明るくしないで"] {
            talk.send(text)
            XCTAssertEqual(talk.stage, .result, text)
            XCTAssertEqual(talk.answers.count, 1, text)
            XCTAssertEqual(talk.project.snapshot(), present, text)
        }
        talk.send("最初の6秒は切らないで")
        XCTAssertEqual(talk.answers, [String(localized: "そのままにします。")])
        XCTAssertEqual(talk.project.clips, present.clips)

        let asked = AutoEditChat.hints(for: [.first(6)], in: present, keeps: true)
        for _ in 0..<2 {
            talk.act(.quick(.shorter))
            let left = AutoEditScenes.outputRanges(of: asked, originals: present.clips, in: talk.project.snapshot())
            XCTAssertEqual(left.reduce(0) { $0 + $1.end - $1.start }, 6, accuracy: 0.5)
        }
        XCTAssertLessThan(talk.seconds, CompositionBuilder.totalDuration(for: present) - 1)
        checkLinesAreShort(talk)
    }

    // MARK: AI で

    private static let plan = AICutPlan(keep: [.init(clip: 0, start: 2, end: 7, part: "intro", reason: ""),
                                               .init(clip: 1, start: 3, end: 9, part: "ending", reason: "")])

    /// AI に頼めるようにした所(送ることに同意してあり、作品に名前がある)。leave で元に戻す
    @MainActor
    final class AIPlace {
        private let consent = "cloudAI.consent.cutPhotos"
        private let agreed: Bool
        /// 前からあった作品
        let known: Set<UUID>
        let id: UUID

        init() {
            agreed = UserDefaults.standard.bool(forKey: consent)
            UserDefaults.standard.set(true, forKey: consent)
            known = Set(ProjectLibrary.shared.projects.map(\.id))
            id = ProjectLibrary.shared.create(name: "会話のテスト").id
        }

        func leave() {
            AICutEditor.testServer = nil
            UserDefaults.standard.set(agreed, forKey: consent)
            for item in ProjectLibrary.shared.projects where !known.contains(item.id) { ProjectLibrary.shared.delete(id: item.id) }
        }
    }

    /// AI が残した見どころを、できあがりで言う。押すと、そこから再生する。切った所のことは言わない
    @MainActor
    func testKeptMomentsAreNamedAndPlayed() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        var plan = Self.plan
        plan.moments = [.init(clip: 1, start: 4, end: 8, words: "最後の笑顔を残しました"),
                        .init(clip: 0, start: 3, end: 6, words: "箱を開けた所を残しました"),
                        .init(clip: 0, start: 10, end: 13, words: "切った所")]
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in plan }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }

        talk.send("BGMなしで、笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result)
        let card = try XCTUnwrap(talk.probe.result)
        XCTAssertEqual(card.moments.map(\.text), ["箱を開けた所を残しました", "最後の笑顔を残しました"])
        XCTAssertFalse(card.rows.contains { $0.result == .done })
        let last = try XCTUnwrap(card.moments.last)
        talk.act(.play(last.time))
        XCTAssertGreaterThan(talk.player.currentTime, last.time - 1)
        XCTAssertEqual(talk.stage, .result)
        talk.player.pause()

        // その場の直し・元に戻すのあとも、いまの動画に合わせる
        talk.act(.quick(.shorter))
        let after = try XCTUnwrap(talk.probe.result)
        XCTAssertEqual(after.moments, Array((talk.project.autoEditReport?.shownMoments(in: talk.project.snapshot()) ?? []).prefix(2)))
        XCTAssertTrue(after.moments.allSatisfy { $0.time < talk.seconds })
        talk.act(.undo)
        XCTAssertEqual(talk.probe.result?.moments, card.moments)

        // 「もう少し長く」は、AI が選んだ場面を残したまま、少しだけ
        let present = talk.seconds
        talk.act(.quick(.longer))
        XCTAssertEqual(talk.stage, .result)
        XCTAssertGreaterThan(talk.seconds, present * 1.15)
        XCTAssertLessThan(talk.seconds, present * 1.6)
        XCTAssertEqual(talk.probe.result?.moments.map(\.text), card.moments.map(\.text))
        talk.act(.undo)
        XCTAssertEqual(talk.seconds, present, accuracy: 0.01)
        checkLinesAreShort(talk)
    }

    /// 答えが届かないままポイントが引かれていたら、「もう一度」は無料。同じものを同じ印で送り直す(サーバーは二重に引かない)
    @MainActor
    func testALostAnswerIsNotPaidTwice() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        var marks: [String?] = []
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { body in
            marks.append(body["request-id"] as? String)
            guard marks.count == 1 else { return Self.plan }
            AICutEditor.testServer?.points -= 50
            throw AICutError.connectionLost
        }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let price = String(localized: "\(50.formatted())ポイント")

        talk.send("BGMなしで、笑っている所を多めに")
        XCTAssertEqual(talk.probe.offer.price, price)
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .trouble(.retry, offersFree: true))
        XCTAssertTrue(says(String(localized: "続きは、ポイントなしで作れます。"), in: talk))
        XCTAssertNil(talk.probe.retryPrice)
        talk.send("もう一度")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(marks.count, 2)
        XCTAssertNotNil(marks[0])
        XCTAssertEqual(marks[0], marks[1])
        XCTAssertEqual(AICutEditor.testServer?.points, 450)
        XCTAssertEqual(talk.project.autoEditReport?.usedAI, true)

        // 引かれていなければ、「もう一度」にポイントを出す。それでも、同じ頼みは同じ印で送る
        AICutEditor.testServer?.answer = { body in
            marks.append(body["request-id"] as? String)
            throw AICutError.connectionLost
        }
        talk.send("笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertTrue(says(String(localized: "ポイントは使っていません。"), in: talk))
        XCTAssertEqual(talk.probe.retryPrice, price)
        XCTAssertFalse(talk.probe.continues)
        // 値段が出ているときは、「もう一度」と書いただけでは引かない
        talk.send("もう一度")
        XCTAssertEqual(talk.answers, [String(localized: "下のボタンで選んでください。")])
        XCTAssertEqual(marks.count, 3)
        talk.act(.retry)
        XCTAssertEqual(marks.count, 4)
        XCTAssertNotEqual(marks[2], marks[0])
        XCTAssertEqual(marks[3], marks[2])
        // 頼みを足したら、別のものとして送る
        talk.send("転んだ所を多めに")
        talk.act(.makeWithAI)
        XCTAssertEqual(marks.count, 5)
        XCTAssertNotEqual(marks[4], marks[3])
        // 「AIで」と書いたら、ボタンと同じ
        talk.send("AIで")
        XCTAssertEqual(marks.count, 6)
        XCTAssertEqual(marks[5], marks[4])
        XCTAssertEqual(AICutEditor.testServer?.points, 450)

        // 引かれたまま長く放っておいたら、サーバーの控えが無い。ボタンに値段を出し直すまで、もう一度は引かない
        AICutEditor.testServer?.answer = { body in
            marks.append(body["request-id"] as? String)
            AICutEditor.testServer?.points -= 50
            throw AICutError.connectionLost
        }
        talk.act(.retry)
        XCTAssertTrue(says(String(localized: "続きは、ポイントなしで作れます。"), in: talk))
        XCTAssertNil(talk.probe.retryPrice)
        let count = marks.count
        AICutEditor.testServer?.hasForgotten = true
        talk.act(.retry)
        XCTAssertEqual(marks.count, count)
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers.last, String(localized: "時間がたったので、もう一度ポイントが必要です。"))
        XCTAssertEqual(talk.probe.offer.price, price)
        XCTAssertEqual(AICutEditor.testServer?.points, 400)
        checkLinesAreShort(talk)
    }

    /// 引かれたポイントの続きが残っている間は、ほかの頼みで消さない(書いた文は、入力欄に残す)。作らないときは、先に確かめる
    @MainActor
    func testAPaidRestIsNotLostByAnotherWish() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        var count = 0
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in
            count += 1
            guard count != 1, count != 3 else {
                AICutEditor.testServer?.points -= 50
                throw AICutError.connectionLost
            }
            return Self.plan
        }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let first = String(localized: "先に、続きを作ってください。ポイントはかかりません。")
        let trouble = AutoEditChat.Stage.trouble(.retry, offersFree: true)

        talk.send("BGMなしで、笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertTrue(says(String(localized: "続きは、ポイントなしで作れます。"), in: talk))
        XCTAssertTrue(talk.probe.continues)
        for action in [AutoEditChatAction.pickStyle, .details, .restart, .makeFree, .send("もっと短くして")] {
            talk.act(action)
            XCTAssertEqual(talk.probe.chat.lines.last?.text, first, "\(action)")
            XCTAssertEqual(talk.stage, trouble)
            XCTAssertTrue(talk.probe.continues)
        }
        XCTAssertEqual(talk.probe.text, "もっと短くして")

        // やめるときは確かめる。「戻る」なら、続きは残る
        talk.act(.forget)
        XCTAssertTrue(talk.probe.asksToGiveUp)
        XCTAssertEqual(talk.stage, trouble)
        talk.giveUp(false)
        XCTAssertFalse(talk.probe.asksToGiveUp)
        XCTAssertTrue(talk.probe.continues)
        talk.send("続きを作って")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(AICutEditor.testServer?.points, 450)
        XCTAssertFalse(talk.probe.continues)

        // 「作らない」なら、いまのできあがりのまま
        let present = talk.project.snapshot()
        talk.send("笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertTrue(says(String(localized: "続きは、ポイントなしで作れます。"), in: talk))
        talk.send("やめて")
        XCTAssertTrue(talk.probe.asksToGiveUp)
        XCTAssertEqual(talk.probe.text, "")
        talk.giveUp(true)
        XCTAssertEqual(talk.answers.last, String(localized: "キャンセルしました。"))
        XCTAssertEqual(talk.stage, .result)
        XCTAssertFalse(talk.probe.continues)
        XCTAssertEqual(talk.project.snapshot(), present)
        XCTAssertEqual(count, 3)
        checkLinesAreShort(talk)
    }

    /// 会話で切った場面は、長くしても・作り直しても出さない。「全部使って」と言われたら戻す
    @MainActor
    func testASceneCutInTheChatStaysOut() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let whole = talk.seconds
        talk.send("BGMなしで20秒に")
        talk.send("3秒から6秒を切って")
        XCTAssertEqual(talk.answers, [String(localized: "切りました。")])
        let report = try XCTUnwrap(talk.project.autoEditReport)
        let gone = try XCTUnwrap(report.recipe?.askedCuts)
        let original = try XCTUnwrap(report.firstOriginal)
        XCTAssertGreaterThan(gone.reduce(0) { $0 + $1.end - $1.start }, 1)
        /// 切ってもらった場面が、いま何秒映っているか
        func shown() -> Double {
            let hidden = EditKeeps.unseen(gone, originals: original.clips, in: talk.project.clips)
            return gone.reduce(0) { $0 + $1.end - $1.start } - hidden.reduce(0) { $0 + $1.end - $1.start }
        }
        XCTAssertLessThan(shown(), 0.1)

        for text in ["もっと長く", "10秒にして", "25秒にして"] {
            talk.send(text)
            XCTAssertEqual(talk.stage, .result, text)
            XCTAssertLessThan(shown(), 0.1, "切ってもらった場面が戻った: \(text)")
        }
        XCTAssertEqual(talk.seconds, 25, accuracy: 4)
        talk.send("全部使って")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.seconds, whole, accuracy: 3)
        XCTAssertGreaterThan(shown(), 1)
        checkLinesAreShort(talk)
    }

    /// ボタンに出したポイントだけで頼む。足りない・通信が切れたときは、何も変えずに理由と使ったポイントを言う
    @MainActor
    func testAsksTheAIForTheShownPriceAndSurvivesFailures() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        let known = place.known
        var sent: [[String: Any]] = []
        let plan = Self.plan
        AICutEditor.testServer = AICutEditor.FakeServer(points: 40) { body in
            sent.append(body)
            return plan
        }
        let talk = try Talk(sample(), id: place.id)
        defer { talk.close() }
        let original = talk.project.snapshot()
        let price = String(localized: "\(50.formatted())ポイント")
        let laughing = AutoEditChat.quoted(AutoEditOrder.reading("笑っている所を多めに").scenes)

        // 値段を見せて、選んでもらう
        talk.send("BGMなしで、笑っている所を多めに")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers, [String(localized: "\(laughing)は、AIに頼むと探せます。")])
        XCTAssertEqual(talk.probe.offer.price, price)
        XCTAssertTrue(talk.probe.offer.canMakeFree)
        // 「はい」だけでは、ポイントを使わない
        talk.send("はい")
        XCTAssertEqual(talk.answers, [String(localized: "下のボタンで選んでください。")])
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertTrue(sent.isEmpty)

        // ポイントが足りない: 送らない
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .trouble(.points, offersFree: true))
        XCTAssertEqual(talk.answers.last, String(localized: "あと\(10.formatted())ポイント必要です。"))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(talk.project.snapshot(), original)

        // 足りるようになった
        AICutEditor.testServer?.points = 500
        talk.act(.retry)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["price"] as? Int, 50)
        XCTAssertEqual(sent.first?["plan"] as? String, "quick")
        XCTAssertNil(sent.first?["current"])
        XCTAssertGreaterThanOrEqual((sent.first?["frames"] as? [[String: Any]])?.count ?? 0, 6)
        XCTAssertEqual(talk.project.autoEditReport?.usedAI, true)
        XCTAssertEqual(talk.seconds, 11, accuracy: 3)
        XCTAssertNil(talk.probe.result?.aiPrice)

        // その場で終わる直しは、AI に頼まない
        talk.send("もっと明るく")
        XCTAssertEqual(talk.answers, [String(localized: "明るくしました。")])
        XCTAssertEqual(sent.count, 1)

        // 通信が切れた: 何も変えず、ポイントのことも言う
        let present = talk.project.snapshot()
        AICutEditor.testServer?.answer = { _ in throw AICutError.connectionLost }
        talk.send("笑っている所を多めに")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertFalse(talk.probe.offer.canMakeFree)
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .trouble(.retry, offersFree: false))
        XCTAssertEqual(talk.answers.first { $0 == AICutError.connectionLost.errorDescription }, AICutError.connectionLost.errorDescription)
        XCTAssertTrue(says(String(localized: "ポイントは使っていません。"), in: talk))
        XCTAssertEqual(talk.project.snapshot(), present)

        // 頼むのをやめると、いまのできあがりに戻る
        talk.act(.forget)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.project.snapshot(), present)

        // AI の直しは元の動画から作り直すが、前に頼んだ明るさは消えない。作り直す前の控えも残る
        AICutEditor.testServer?.answer = { body in
            sent.append(body)
            return plan
        }
        talk.send("笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(sent.count, 2)
        XCTAssertFalse((sent.last?["current"] as? [[Double]] ?? []).isEmpty)
        XCTAssertTrue(talk.project.clips.allSatisfy { abs($0.filter.adjustments.exposure - 0.3) < 0.01 })
        XCTAssertGreaterThan(ProjectLibrary.shared.projects.filter { !known.contains($0.id) }.count, 1)
        XCTAssertEqual(talk.project.autoEditReport?.firstOriginal?.clips.count, original.clips.count)

        // AI が選んだ場面を捨てて作り直すことになるときは、先に言って、AI に頼むときのポイントも見せる
        talk.send("7秒にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.project.autoEditReport?.usedAI, false)
        XCTAssertEqual(talk.project.autoEditReport?.isFromAI, true)
        talk.send("25秒にして")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers, [String(localized: "AIが選んだ場面は、選び直しになります。")])
        XCTAssertEqual(talk.probe.offer.price, price)
        XCTAssertTrue(talk.probe.offer.canMakeFree)
        talk.send("無料で")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(talk.project.autoEditReport?.isFromAI, false)
        XCTAssertEqual(talk.seconds, 25, accuracy: 4)
        checkLinesAreShort(talk)
    }

    /// 元の動画から作り直しても、付けたタイトルは消えず、消した字幕は戻らない
    @MainActor
    func testRemakesKeepTheTitleAndLeaveDeletedCaptionsOut() throws {
        forgetDraft()
        let place = AIPlace()
        defer { place.leave() }
        AICutEditor.testServer = AICutEditor.FakeServer(points: 500) { _ in Self.plan }
        var start = try sample()
        start.subtitles = stride(from: 0.0, to: 28, by: 4).map { SubtitleCue(start: $0 + 0.5, end: $0 + 3, text: "字幕\(Int($0))") }
        let talk = try Talk(start, id: place.id)
        defer { talk.close() }
        func titles() -> [String] { talk.project.titleCards.filter { $0.start < 0.05 }.map(\.title) }

        talk.send("BGMなしで15秒に。タイトルは「夏の思い出」")
        XCTAssertEqual(titles(), ["夏の思い出"])
        XCTAssertFalse(talk.project.subtitles.isEmpty)
        talk.send("字幕を消して")
        XCTAssertEqual(talk.answers, [String(localized: "字幕を消しました。")])
        // 手で直した所を守る作り直し
        talk.send("8秒にして")
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(titles(), ["夏の思い出"])
        XCTAssertTrue(talk.project.subtitles.isEmpty)
        // 元の動画からの作り直し
        talk.send("笑っている所を多めに")
        talk.act(.makeWithAI)
        XCTAssertEqual(talk.stage, .result)
        XCTAssertEqual(talk.project.autoEditReport?.usedAI, true)
        XCTAssertEqual(titles(), ["夏の思い出"])
        XCTAssertTrue(talk.project.subtitles.isEmpty)
        // 作り直しと一緒に、題名を替える
        talk.send("タイトルは「海の日」で10秒にして")
        XCTAssertEqual(titles(), ["海の日"])
        // 始まりを切っても、題名は始まりに出す
        let length = talk.project.titleCards.first?.duration
        talk.send("最初の2秒を切って")
        XCTAssertEqual(titles(), ["海の日"])
        XCTAssertEqual(talk.project.titleCards.first?.duration, length)
        checkLinesAreShort(talk)
    }

    /// 遅れて出る一言(残りのポイントを確かめたあと)を待つ
    @MainActor
    private func says(_ text: String, in talk: Talk) -> Bool {
        let limit = Date().addingTimeInterval(10)
        while !talk.answers.contains(text), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return talk.answers.contains(text)
    }

    // MARK: クリップ 1 つ

    /// 選んだクリップだけを短くする。ほかのクリップ・曲・題名は変えない。できないことを頼まれたら、作る前に言う
    @MainActor
    func testShortensOnlyTheChosenClip() throws {
        forgetDraft()
        let snapshot = try sample()
        let chosen = snapshot.clips[0], other = snapshot.clips[1]
        let talk = try Talk(snapshot, clip: chosen.id)
        defer { talk.close() }
        /// 選んだクリップの、いまの長さ。ほかのものが変わっていないことも確かめる
        func length(file: StaticString = #filePath, line: UInt = #line) -> Double {
            let now = talk.project.snapshot()
            let rest = now.clips.filter { $0.url == other.url }
            XCTAssertEqual(rest.count, 1, file: file, line: line)
            XCTAssertEqual(rest.first?.startTime, other.startTime, file: file, line: line)
            XCTAssertEqual(rest.first?.endTime, other.endTime, file: file, line: line)
            XCTAssertEqual(now.audio, snapshot.audio, file: file, line: line)
            XCTAssertEqual(now.titleCards, snapshot.titleCards, file: file, line: line)
            XCTAssertTrue(now.subtitles.isEmpty, file: file, line: line)
            let seconds = now.clips.filter { $0.url == chosen.url }.reduce(0) { $0 + $1.outputDuration }
            print("CLIP \(String(format: "%.1f", chosen.outputDuration)) → \(String(format: "%.1f", seconds)) 秒 \(talk.notes)")
            return seconds
        }
        XCTAssertEqual(talk.stage, .start)

        // 編集画面でしかできないこと: 作らずに、そう言って待つ
        talk.send("字幕をつけて、半分に")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertEqual(talk.answers, [String(localized: "「\("字幕をつけて")」は、編集画面でできます。")])
        XCTAssertNil(talk.probe.offer.price)
        XCTAssertEqual(talk.project.snapshot(), snapshot)
        // そのまま作ると、読めた分だけをする
        talk.act(.makeFree)
        XCTAssertEqual(length(), chosen.outputDuration / 2, accuracy: 2.5)
        XCTAssertEqual(talk.notes.count, 1)
        XCTAssertEqual(talk.probe.chat.lines.last?.text, talk.notes.first)
        talk.history.undo(talk.project)
        XCTAssertEqual(talk.project.snapshot(), snapshot)

        // 中身を見ないと選べない場面: 自分で選べる
        talk.send("笑っている所を多めに")
        XCTAssertEqual(talk.stage, .offer)
        XCTAssertTrue(talk.probe.offer.canPickKeeps)
        // 全部使うなら、することは無い
        talk.send("やっぱり全部使って")
        XCTAssertEqual(talk.stage, .start)
        XCTAssertEqual(talk.answers.last, String(localized: "全部使うなら、このままで大丈夫です。"))
        XCTAssertEqual(talk.project.snapshot(), snapshot)

        // 押すだけの頼み。短いクリップでも、どこかを詰める
        talk.act(.suggest(.automatic))
        XCTAssertEqual(length(), AutoEditSettings.clipTarget(footage: chosen.outputDuration, vertical: true), accuracy: 2.5)
        XCTAssertLessThan(length(), chosen.outputDuration - 1)
        talk.history.undo(talk.project)
        talk.act(.suggest(.half))
        XCTAssertEqual(length(), chosen.outputDuration / 2, accuracy: 2.5)
        talk.history.undo(talk.project)
        talk.send("3秒にして")
        XCTAssertLessThan(length(), 6)
        XCTAssertEqual(talk.notes.count, 4)
        checkLinesAreShort(talk)
    }

    // MARK: 開き直す

    /// できあがった動画で開くと、そのできあがりから始まる。「はじめから作り直す」は、作るまで何も変えない
    @MainActor
    func testReopeningStartsFromTheResult() throws {
        forgetDraft()
        let first = try Talk(sample())
        first.send("BGMなしで")
        XCTAssertEqual(first.stage, .result)
        let made = first.project.snapshot()
        first.close()

        let again = try Talk(made)
        defer { again.close() }
        XCTAssertEqual(again.stage, .result)
        XCTAssertEqual(again.answers, [])
        // 開く前にしたことは、ここでは戻せない
        XCTAssertEqual(again.probe.result?.canUndo, false)
        XCTAssertEqual(again.project.snapshot(), made)

        again.act(.restart)
        XCTAssertEqual(again.stage, .start)
        XCTAssertTrue(again.probe.chat.lines.isEmpty)
        XCTAssertEqual(again.project.snapshot(), made)
    }
}
