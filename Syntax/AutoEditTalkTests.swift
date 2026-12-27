import XCTest
@testable import VideoEditor

// =====================================================================
// おまかせ編集で頼んだこと(目的の読み取り・AI に渡す文・できあがったあとの直しの長さ)の検査。会話の流れは AutoEditChatTests
// =====================================================================

final class AutoEditTalkTests: XCTestCase {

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
        talk.inferredPurpose = .speech
        XCTAssertEqual(talk.orderText, "まとめて\n" + AutoEditTalk.Purpose.speech.instruction)
        talk.inferredPurpose = .automatic
        XCTAssertEqual(talk.orderText, "まとめて")
        // 1.12.140 までの記録に残っている、AI 向けの場面の番号は見せない
        XCTAssertEqual(AutoEditTalk.withoutClipMarks("寄り道は? → 切る [remove clip 1: 10.0-15.0s]"), "寄り道は? → 切る")
    }

    func testFullOrderIsKeptSeparatelyFromDeliveryText() {
        var talk = AutoEditTalk(
            request: String(repeating: "新", count: 1800)
        )

        talk.initialRequest = "最初の依頼"
        talk.previousOrder = "最初の依頼\n" + String(repeating: "過", count: 2000)
        talk.isFollowUp = true

        let saved = talk.completeOrderText
        let sent = talk.orderText

        XCTAssertTrue(saved.hasPrefix("最初の依頼"))
        XCTAssertTrue(saved.hasSuffix(talk.request))
        XCTAssertGreaterThan(saved.count, 3000)

        XCTAssertTrue(sent.contains("最初の依頼"))
        XCTAssertLessThanOrEqual(
            sent.count,
            AutoEditTalk.maxOrderCharacters
        )
    }

    func testFollowUpKeepsTheNewestWish() {
        var talk = AutoEditTalk(request: "もう少し短く")
        talk.isFollowUp = true
        talk.previousOrder = String(repeating: "あ", count: 3000)
        let order = talk.orderText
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
