import XCTest
@testable import VideoEditor

final class PhaseZeroTests: XCTestCase {
    private func empty() -> ProjectSnapshot {
        ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                        audio: AudioSettings(), canvas: CanvasSettings())
    }

    func testReplacementProtectsExistingProductName() {
        let rules = [("商品A", "商品A EX")]
        let result = SafeCaptionRewrite.apply("商品A EX と 商品A", rules: rules)
        XCTAssertEqual(result.text, "商品A EX と 商品A EX")
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(SafeCaptionRewrite.apply(result.text, rules: rules).count, 0)
    }

    func testNoCascadeAcrossTwoPolishPasses() {
        let rules = [("旧名称", "旧"), ("旧", "新")]
        let first = SafeCaptionRewrite.apply("旧名称", rules: rules).text
        XCTAssertEqual(first, "旧")
        XCTAssertEqual(SafeCaptionRewrite.apply(first, rules: rules).text, first)
    }

    func testLongestAndDeletion() {
        let result = SafeCaptionRewrite.apply("花火と花🌷", rules: [("花","華"), ("花火","夏"), ("🌷","")])
        XCTAssertEqual(result.text, "夏と華")
        XCTAssertEqual(result.count, 3)
    }

    func testRepeatRevisionDoesNotAddLog() {
        var s = empty()
        s.textClips = [TextClip(text: "旧", start: 0)]
        let lines = ["「旧」を「旧EX」に統一"]
        let a = JobRules.preview(s, lines: lines, selected: [0], revision: true)
        let b = JobRules.preview(a.result, lines: lines, selected: [0], revision: true)
        XCTAssertEqual(a.result.textClips[0].text, "旧EX")
        XCTAssertTrue(b.changed.isEmpty)
        XCTAssertEqual(a.result, b.result)
    }

    func testOnlyExplicitOneLowersMinimum() {
        let a = JobRules.preview(empty(), lines: ["「商品」は2回以上必須"], selected: [0], revision: false)
        let b = JobRules.preview(a.result, lines: ["「商品」は必須"], selected: [0], revision: false)
        XCTAssertEqual(b.result.sponsorBrief?.minMentions?["商品"], 2)
        let c = JobRules.preview(b.result, lines: ["「商品」は1回以上必須"], selected: [0], revision: false)
        XCTAssertNil(c.result.sponsorBrief?.minMentions)
        XCTAssertEqual(c.result.sponsorBrief?.mustSay, ["商品"])
    }

    func testOlderChoiceDecodesWithoutNewFields() throws {
        let data = Data(#"{"accepted":{},"enabled":true,"seen":[]}"#.utf8)
        let choice = try JSONDecoder().decode(PatternChoice.self, from: data)
        XCTAssertNil(choice.pauses)
        XCTAssertTrue(choice.enabled)
    }

    func testRefusalCooldownAndResetArePerField() {
        var c = PatternChoice()
        let t = Date(timeIntervalSince1970: 1)
        c.feedback([.volume], accept: false, now: t)
        c.feedback([.volume], accept: false, now: t)
        XCTAssertFalse(c.allows(.volume, now: t))
        XCTAssertTrue(c.allows(.music, now: t))
        XCTAssertTrue(c.allows(.volume, now: t.addingTimeInterval(30 * 86400)))
        c.feedback([.volume], accept: false, now: t)
        XCTAssertFalse(c.allows(.volume, now: .distantFuture))
        c.feedback([.volume], accept: true)
        XCTAssertTrue(c.allows(.volume, now: t))
    }

    func testRepeatedOverridesStopOnlyThatSetting() {
        var c = PatternChoice()
        c.accepted.music = false
        c.accepted.keepSilence = true
        var before = VideoPatternObservation(snapshot: empty(), settings: AutoEditSettings())
        before.musicEnabled = false
        var after = before
        after.musicEnabled = true
        let pattern = UUID()
        func make() -> VideoPatternChange {
            VideoPatternChange(projectID: UUID(), patternID: pattern, before: before, after: after,
                               cutKinds: [], restoredKinds: [], exportedAt: Date())
        }
        let one = make()
        c.observe(one)
        c.observe(one)
        XCTAssertEqual(c.accepted.music, false)
        c.observe(make())
        XCTAssertNil(c.accepted.music)
        XCTAssertFalse(c.allows(.music, now: .distantFuture))
        XCTAssertEqual(c.accepted.keepSilence, true)
    }

    func testContinuousGestureAndCompletedReport() {
        var counts = CorrectionCounts(report: UUID())
        let token = UUID()
        for _ in 0..<100 { counts.add("volume", token: token) }
        counts.add("volume", token: UUID())
        counts.sent = true
        counts.add("text", token: UUID())
        XCTAssertEqual(counts.values, ["volume": 2])
    }

    func testCorrectionNeverContainsSubtitleContent() {
        var s = empty()
        s.subtitles = [SubtitleCue(start: 0, end: 1, text: "private")]
        var t = s
        t.subtitles[0].text = "new private text"
        XCTAssertEqual(CorrectionCounts.differences(s,t), ["text"])
        XCTAssertTrue(CorrectionCounts.differences(s,s).isEmpty)
    }

    func testRebuildReuseRequiresSameContent() {
        let a = Data(#"{"a":1,"b":2}"#.utf8)
        XCTAssertTrue(ProjectLibrary.sameRebuildData(a, Data(#"{"b":2,"a":1}"#.utf8)))
        XCTAssertFalse(ProjectLibrary.sameRebuildData(a, Data("{}".utf8)))
        XCTAssertFalse(ProjectLibrary.sameRebuildData(a, Data()))
    }

    func testAnnualSalesBlockedUntilServerReady() {
        XCTAssertFalse(GrowthRules.yearlySalesReady)
    }

    func testSkipCountedKindButKeepOtherChangesInGesture() {
        var a = empty()
        a.subtitles = [SubtitleCue(start: 0, end: 1, text: "old")]
        var b = a
        b.subtitles[0].text = "new"
        b.audio.bgmVolume = a.audio.bgmVolume == 0 ? 1 : 0
        var counts = CorrectionCounts(report: UUID())
        let token = UUID()
        counts.add("text", token: token)
        XCTAssertEqual(CorrectionCounts.differences(a,b,skipping: counts.counted(token)), ["volume"])
        counts.add("volume", token: token)
        XCTAssertTrue(CorrectionCounts.differences(a,b,skipping: counts.counted(token)).isEmpty)
        XCTAssertTrue(counts.counted(UUID()).isEmpty)
    }

    private func backupMeta() -> ProjectMeta {
        let now = Date()
        return ProjectMeta(id: UUID(), name: "copy", createdAt: now, updatedAt: now,
                           duration: 3, clipCount: 1, mediaMode: nil)
    }

    func testRebuildReceiptRoundTripAndOwnership() throws {
        let source = UUID(), meta = backupMeta(), bytes = Data("saved".utf8)
        let receipt = ProjectLibrary.RebuildReceipt(owner: source, meta: meta, data: bytes)
        let decoded = try JSONDecoder().decode(ProjectLibrary.RebuildReceipt.self,
                                               from: JSONEncoder().encode(receipt))
        XCTAssertTrue(decoded.matches(source: source, current: meta, data: bytes))
        XCTAssertFalse(decoded.matches(source: UUID(), current: meta, data: bytes))
        XCTAssertFalse(decoded.matches(source: source, current: backupMeta(), data: bytes))
        let selfCopy = ProjectLibrary.RebuildReceipt(owner: meta.id, meta: meta, data: bytes)
        XCTAssertFalse(selfCopy.matches(source: meta.id, current: meta, data: bytes))
    }

    func testRetainEditedRenamedOrTouchedBackup() {
        let source = UUID(), meta = backupMeta(), bytes = Data("saved".utf8)
        let receipt = ProjectLibrary.RebuildReceipt(owner: source, meta: meta, data: bytes)
        XCTAssertFalse(receipt.matches(source: source, current: meta, data: Data("edited".utf8)))
        var changed = meta
        changed.name = "mine"
        XCTAssertFalse(receipt.matches(source: source, current: changed, data: bytes))
        changed = meta
        changed.updatedAt = meta.updatedAt.addingTimeInterval(1)
        XCTAssertFalse(receipt.matches(source: source, current: changed, data: bytes))
    }
}
