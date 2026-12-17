import XCTest
@testable import VideoEditor

// =====================================================================
// おまかせ編集の会話(質問の選び方・AI に渡す文・できあがったあとの直し)の検査。
// =====================================================================

final class AutoEditTalkTests: XCTestCase {

    private func questions(usesAI: Bool = false, footage: Double = 300, clips: Int = 3, knowsLength: Bool = false,
                           knowsPace: Bool = false, knowsOrder: Bool = false) -> [AutoEditTalk.Question] {
        AutoEditTalk.fixedQuestions(footage: footage, vertical: true, clipCount: clips, usesAI: usesAI, automaticTarget: 60,
                                    knowsLength: knowsLength, knowsPace: knowsPace, knowsOrder: knowsOrder)
    }

    func testAsksAtMostThreeAndNothingAlreadyKnown() {
        XCTAssertEqual(questions().map(\.id), [AutoEditTalk.lengthID, AutoEditTalk.paceID, AutoEditTalk.orderID])
        XCTAssertEqual(questions(clips: 1).map(\.id), [AutoEditTalk.lengthID, AutoEditTalk.paceID])
        XCTAssertEqual(questions(usesAI: true).map(\.id), [AutoEditTalk.lengthID])
        XCTAssertTrue(questions(knowsLength: true, knowsPace: true, knowsOrder: true).isEmpty)
    }

    func testLengthChoicesFitTheFootage() {
        let effects = questions(footage: 40)[0].choices.map(\.effect)
        XCTAssertEqual(effects, [.automaticLength, .length(15), .length(30), .length(0)])
    }

    func testPhases() {
        var talk = AutoEditTalk(request: "旅行")
        XCTAssertEqual(talk.phase, .request)
        talk.isStarted = true
        talk.isThinking = true
        XCTAssertEqual(talk.phase, .thinking)
        talk.questions = questions(clips: 1)
        XCTAssertEqual(talk.phase, .asking)
        talk.answers = talk.questions.map { AutoEditTalk.Answer(question: $0, text: "x") }
        XCTAssertEqual(talk.phase, .thinking)
        talk.isThinking = false
        XCTAssertEqual(talk.phase, .summary)
        talk.answers = []
        talk.isSkipped = true
        XCTAssertEqual(talk.phase, .summary)
    }

    func testAnswersBecomeOrderAndKeeps() {
        let a = UUID(), b = UUID()
        let kept = AutoEditShotHint(clipID: a, start: 2, end: 6)
        let dropped = AutoEditShotHint(clipID: b, start: 10, end: 15)
        var talk = AutoEditTalk(request: "オチは残して")
        talk.answers = [
            .init(question: .init(id: AutoEditTalk.lengthID, text: "長さは?", choices: []), text: "30 秒", effect: .length(30)),
            .init(question: .init(id: "ai0", text: "オチはここ?", choices: []), text: "そこ", effect: .keep([kept])),
            .init(question: .init(id: "ai1", text: "寄り道は?", choices: []), text: "切る", effect: .drop([dropped])),
        ]
        XCTAssertEqual(talk.keeps, [kept])
        let order = talk.orderText(clipIDs: [a, b])
        XCTAssertEqual(order, "オチは残して\nオチはここ? → そこ\n寄り道は? → 切る [remove clip 1: 10.0-15.0s]")
        XCTAssertEqual(AutoEditTalk.withoutClipMarks("寄り道は? → 切る [remove clip 1: 10.0-15.0s]"), "寄り道は? → 切る")
    }

    func testFollowUpKeepsTheNewestWish() {
        var talk = AutoEditTalk(request: "もう少し短く")
        talk.isFollowUp = true
        talk.previousOrder = String(repeating: "あ", count: 3000)
        let order = talk.orderText(clipIDs: [])
        XCTAssertEqual(order.count, AutoEditTalk.maxOrderCharacters)
        XCTAssertTrue(order.hasSuffix("もう少し短く"))
    }

    func testFollowUpLength() {
        func length(_ text: String) -> Double? { AutoEditTalk.followUpLength(text, current: 100, footage: 300) }
        XCTAssertEqual(length("もう少し短く"), 70)
        XCTAssertEqual(length("もう少し長く"), 140)
        XCTAssertEqual(length("10秒短く"), 90)
        XCTAssertEqual(length("20秒長くして"), 120)
        XCTAssertEqual(length("1分にして"), 60)
        XCTAssertEqual(length("1分くらいに短く"), 60)
        XCTAssertEqual(length("10分にして"), 300)
        XCTAssertEqual(length("全部使って"), 0)
        XCTAssertEqual(length("2分まで長くして"), 120)
        XCTAssertEqual(length("2分以内にして"), 120)
        XCTAssertEqual(length("全部使わないで1分にして"), 60)
        XCTAssertNil(length("1分から2分までをカットして"))
        XCTAssertNil(length("開始から30秒までを削って"))
        XCTAssertNil(length("最初の10秒をカットして"))
        XCTAssertEqual(length("1分から2分までを切って、全体は45秒にして"), 45)
        XCTAssertEqual(length("全部使ってください"), 0)
        XCTAssertFalse(AutoEditOrder.requestsAllFootage("全部使わないで"))
        XCTAssertFalse(AutoEditOrder.requestsAllFootage("全部使わずに短くして"))
        XCTAssertTrue(AutoEditOrder.requestsAllFootage("全部使って"))
        XCTAssertTrue(AutoEditOrder.explicitlyRemovesMusic("BGMを外して"))
        XCTAssertFalse(AutoEditOrder.explicitlyRemovesMusic("もう少し短くして"))
        XCTAssertNil(length("1分10秒の所を切って"))
        XCTAssertNil(length("短めのカットでテンポよく"))
        XCTAssertNil(length("明るい感じに"))
        XCTAssertEqual(AutoEditTalk.followUpLength("もう少し短く", current: 6, footage: 300), 5)
    }

    func testReadsQuestionsFromServer() throws {
        let clip = UUID()
        let scenes = [AutoEditScene(clipIndex: 0, clipID: clip, start: 0, end: 4), AutoEditScene(clipIndex: 0, clipID: clip, start: 4, end: 8)]
        let json = """
        {"questions":[{"question":"オチはここ?","shot":"s1","choices":[
          {"label":"そこ","shots":["s0","s1","s9"],"effect":"keep"},
          {"label":"ちがう","shots":[],"effect":"none"},
          {"label":"切る","shots":["s0"],"effect":"drop"}]}],"points":80,"spent":20}
        """
        let asked = try AutoEditTalk.questions(from: Data(json.utf8), scenes: scenes)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].scene, AutoEditShotHint(clipID: clip, start: 4, end: 8))
        XCTAssertEqual(asked[0].choices.map(\.effect), [
            .keep([AutoEditShotHint(clipID: clip, start: 0, end: 8)]), .none,
            .drop([AutoEditShotHint(clipID: clip, start: 0, end: 4)]), .none,
        ])
        XCTAssertThrowsError(try AutoEditTalk.questions(from: Data("{}".utf8), scenes: scenes))
    }

    func testShorterIsNotTheShortStyle() async {
        var settings = AutoEditSettings()
        settings.style = .vlog
        let result = await AutoEditOrder.interpret("A bit shorter, please", current: settings, keepsLength: true, notesLength: false)
        XCTAssertEqual(result.settings.style, .vlog)
    }

    /// 設定は作品に保存されるので、書いて読み戻しても同じになること(planHints は残さない)
    func testRecipeSurvivesSaving() throws {
        var settings = AutoEditSettings()
        settings.pace = .fast
        settings.storyOrder = .hookFirst
        settings.wantsMusic = false
        settings.targetDuration = 45
        let recipe = AutoEditReport.Recipe(settings: settings, order: "オチは残して",
                                           keeps: [AutoEditShotHint(clipID: UUID(), start: 1, end: 3)])
        let data = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try JSONDecoder().decode(AutoEditReport.Recipe.self, from: data), recipe)
    }
}
