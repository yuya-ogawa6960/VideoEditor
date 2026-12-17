import XCTest
@testable import VideoEditor

// =====================================================================
// おまかせ編集の会話(質問の選び方・AI に渡す文・できあがったあとの直し)の検査。
// =====================================================================

final class AutoEditTalkTests: XCTestCase {

    private func questions(
        usesAI: Bool = false,
        footage: Double = 300,
        knowsLength: Bool = false,
        knowsPurpose: Bool = false,
        knowsKeeps: Bool = false
    ) -> [AutoEditTalk.Question] {
        AutoEditTalk.fixedQuestions(
            footage: footage,
            vertical: true,
            usesAI: usesAI,
            automaticTarget: 60,
            knowsPurpose: knowsPurpose,
            knowsLength: knowsLength,
            knowsKeeps: knowsKeeps
        )
    }

    func testAsksAtMostThreeAndNothingAlreadyKnown() {
        XCTAssertEqual(
            questions().map(\.id),
            [
                AutoEditTalk.purposeID,
                AutoEditTalk.lengthID,
                AutoEditTalk.keepID
            ]
        )

        XCTAssertEqual(
            questions(usesAI: true).map(\.id),
            [AutoEditTalk.purposeID, AutoEditTalk.lengthID]
        )

        XCTAssertTrue(
            questions(
                knowsLength: true,
                knowsPurpose: true,
                knowsKeeps: true
            ).isEmpty
        )

        XCTAssertEqual(
            questions(knowsPurpose: true).map(\.id),
            [AutoEditTalk.lengthID, AutoEditTalk.keepID]
        )
    }

    func testMethodSelectionWaitsForReading() {
        var talk = AutoEditTalk(request: "旅行")
        talk.isStarted = true
        talk.isReading = true
        talk.isChoosingMethod = true

        XCTAssertEqual(talk.phase, .reading)

        talk.isReading = false
        XCTAssertEqual(talk.phase, .choosingMethod)

        talk.isChoosingMethod = false
        talk.questions = questions()
        XCTAssertEqual(talk.phase, .asking)
    }

    func testPurposeInference() {
        XCTAssertEqual(
            AutoEditTalk.Purpose.inferred(from: "旅行の思い出をまとめて"),
                .memories
        )

        XCTAssertEqual(
            AutoEditTalk.Purpose.inferred(from: "しゃべり動画をわかりやすく"),
                .speech
        )

        XCTAssertEqual(
            AutoEditTalk.Purpose.inferred(from: "見どころだけを短く"),
                .highlights
        )

        XCTAssertNil(
            AutoEditTalk.Purpose.inferred(from: "いい感じにして")
        )
    }

    func testPurposeChangesSettings() {
        var settings = AutoEditSettings()
        settings.styleIsExplicit = false
        settings.preferSpeech = false
        settings.storyOrder = .auto

        let speech = AutoEditTalk.Purpose.speech.applying(to: settings)

        XCTAssertTrue(speech.preferSpeech)
        XCTAssertEqual(speech.style, .howto)
        XCTAssertEqual(speech.storyOrder, .chronological)

        let memories = AutoEditTalk.Purpose.memories.applying(to: settings)

        XCTAssertEqual(memories.style, .vlog)
        XCTAssertEqual(memories.storyOrder, .chronological)

        let highlights = AutoEditTalk.Purpose.highlights.applying(to: settings)

        XCTAssertEqual(highlights.style, .short)
        XCTAssertEqual(highlights.pace, .fast)
        XCTAssertEqual(highlights.storyOrder, .hookFirst)

        XCTAssertEqual(
            AutoEditTalk.Purpose.automatic.applying(to: settings),
            settings
        )
    }

    func testPurposeIsSentToAI() {
        var talk = AutoEditTalk(request: "まとめて")

        let question = AutoEditTalk.Question(
            id: AutoEditTalk.purposeID,
            text: "目的",
            choices: []
        )

        talk.answers = [
            AutoEditTalk.Answer(
                question: question,
                text: AutoEditTalk.Purpose.speech.label,
                effect: .purpose(.speech)
            )
        ]

        XCTAssertTrue(
            talk.orderText(clipIDs: []).contains(
                AutoEditTalk.Purpose.speech.instruction
            )
        )
    }

    func testAIQuestionsNeverExceedThree() {
        var talk = AutoEditTalk()
        talk.questions = questions(usesAI: true)

        let choices = [
            AutoEditTalk.Choice(label: "はい"),
            AutoEditTalk.Choice(label: "いいえ")
        ]

        talk.appendAIQuestions([
                AutoEditTalk.Question(
                    id: "ai0",
                    text: "質問1",
                    choices: choices
                ),
                AutoEditTalk.Question(
                    id: "ai1",
                    text: "質問2",
                    choices: choices
                )
            ])

        XCTAssertEqual(talk.questions.count, 3)
        XCTAssertEqual(talk.questions.last?.id, "ai0")
    }

    func testFullOrderIsKeptSeparatelyFromDeliveryText() {
        var talk = AutoEditTalk(
            request: String(repeating: "新", count: 1800)
        )

        talk.initialRequest = "最初の依頼"
        talk.previousOrder = "最初の依頼\n" + String(repeating: "過", count: 2000)
        talk.isFollowUp = true

        let saved = talk.completeOrderText(clipIDs: [])
        let sent = talk.orderText(clipIDs: [])

        XCTAssertTrue(saved.hasPrefix("最初の依頼"))
        XCTAssertTrue(saved.hasSuffix(talk.request))
        XCTAssertGreaterThan(saved.count, 3000)

        XCTAssertTrue(sent.contains("最初の依頼"))
        XCTAssertLessThanOrEqual(
            sent.count,
            AutoEditTalk.maxOrderCharacters
        )
    }

    func testFreeEditingDoesNotReuseAIOnlyDeletion() {
        let id = UUID()
        var talk = AutoEditTalk(request: "まとめて")

        let question = AutoEditTalk.Question(
            id: "ai0",
            text: "この場面を削る？",
            choices: []
        )

        let hint = AutoEditShotHint(
            clipID: id,
            start: 2,
            end: 5
        )

        talk.answers = [
            AutoEditTalk.Answer(
                question: question,
                text: "削る",
                effect: .drop([hint])
            )
        ]

        let free = talk.forFreeEditing()

        XCTAssertFalse(
            free.completeOrderText(clipIDs: [id]).contains("[remove")
        )

        XCTAssertTrue(
            talk.completeOrderText(clipIDs: [id]).contains("[remove")
        )
    }

    func testLengthChoicesFitTheFootage() {
        let effects = questions(footage: 40, knowsPurpose: true)[0].choices.map(\.effect)
        XCTAssertEqual(effects, [.automaticLength, .length(15), .length(30), .length(0)])
    }

    func testPhases() {
        var talk = AutoEditTalk(request: "旅行")
        XCTAssertEqual(talk.phase, .request)
        talk.isStarted = true
        talk.isThinking = true
        XCTAssertEqual(talk.phase, .thinking)
        talk.questions = questions()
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
