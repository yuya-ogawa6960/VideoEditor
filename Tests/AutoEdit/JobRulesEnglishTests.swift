import XCTest
@testable import VideoEditor

/// 英語で書かれた依頼文の読み取り(JobRulesEnglish)
final class JobRulesEnglishTests: XCTestCase {
    func testLength() {
        XCTAssertEqual(JobRules.parse("Under 60 seconds", revision: false), .maximum(60))
        XCTAssertEqual(JobRules.parse("- Max 45s.", revision: false), .maximum(45))
        XCTAssertEqual(JobRules.parse("Length: up to 1 minute", revision: false), .maximum(60))
        XCTAssertEqual(JobRules.parse("Please keep it under 30 sec", revision: false), .maximum(30))
        XCTAssertEqual(JobRules.parse("90 seconds or less", revision: false), .maximum(90))
        XCTAssertEqual(JobRules.parse("At least 15 seconds", revision: false), .minimum(15))
        XCTAssertEqual(JobRules.parse("2) Minimum 20s", revision: false), .minimum(20))
        XCTAssertEqual(JobRules.parse("30 seconds or more", revision: false), .minimum(30))
        // 行の一部だけ合うものは読み取らない
        XCTAssertEqual(JobRules.parse("Under 60 seconds, not 90", revision: false), .manual)
        XCTAssertEqual(JobRules.parse("Under 0 seconds", revision: false), .manual)
        XCTAssertEqual(JobRules.parse("Under 999 minutes", revision: false), .manual)
    }

    func testWords() {
        XCTAssertEqual(JobRules.parse("Mention \"Glow Serum\" at least 2 times", revision: false), .required("Glow Serum", 2))
        XCTAssertEqual(JobRules.parse("Must say “Glow Serum”", revision: false), .required("Glow Serum", 1))
        XCTAssertEqual(JobRules.parse("\"Glow Serum\" is required", revision: false), .required("Glow Serum", 1))
        XCTAssertEqual(JobRules.parse("Product name: \"Glow Serum\"", revision: false), .required("Glow Serum", 1))
        XCTAssertEqual(JobRules.parse("Please include \"Glow\" 3x", revision: false), .required("Glow", 3))
        XCTAssertEqual(JobRules.parse("Do not say \"cheap\"", revision: false), .forbidden("cheap"))
        XCTAssertEqual(JobRules.parse("Don't use the word \"cheap\"", revision: false), .forbidden("cheap"))
        XCTAssertEqual(JobRules.parse("\"cheap\" is prohibited", revision: false), .forbidden("cheap"))
        XCTAssertEqual(JobRules.parse("\"cheap\" must not be used", revision: false), .forbidden("cheap"))
        XCTAssertEqual(JobRules.parse("Avoid \"best ever\".", revision: false), .forbidden("best ever"))
        // かっこが無いものは読み取らない(どこまでが言葉か決められない)
        XCTAssertEqual(JobRules.parse("Do not say cheap", revision: false), .manual)
        XCTAssertEqual(JobRules.parse("Mention the product twice", revision: false), .manual)
    }

    func testOpeningLabel() {
        XCTAssertEqual(JobRules.parse("PR label at the start for 3 seconds", revision: false), .opening(3))
        XCTAssertEqual(JobRules.parse("Show #ad at the beginning", revision: false), .opening(3))
        XCTAssertEqual(JobRules.parse("Start with a sponsored tag for 5s", revision: false), .opening(5))
        XCTAssertEqual(JobRules.parse("Add a PR label at the start for 5 seconds", revision: true), .label(5))
        // 修正の依頼では、秒数が無いと変更を決められない
        XCTAssertEqual(JobRules.parse("Add a PR label at the start", revision: true), .manual)
    }

    func testRevisions() {
        XCTAssertEqual(JobRules.parse("At 12s change \"cheap\" to \"affordable\"", revision: true), .replace("cheap", "affordable", 12))
        XCTAssertEqual(JobRules.parse("Replace \"Old Name\" with \"New Name\" everywhere", revision: true), .replace("Old Name", "New Name", nil))
        XCTAssertEqual(JobRules.parse("Change \"a\" to \"b\" at 1:05", revision: true), .replace("a", "b", 65))
        XCTAssertEqual(JobRules.parse("Change \"same\" to \"same\"", revision: true), .manual)
        XCTAssertEqual(JobRules.parse("Set the music to 20%", revision: true), .volume(0.2))
        XCTAssertEqual(JobRules.parse("Lower the BGM volume to 35 %", revision: true), .volume(0.35))
        XCTAssertEqual(JobRules.parse("Music to 120%", revision: true), .manual)
        XCTAssertEqual(JobRules.parse("Remove the music", revision: true), .noMusic)
        XCTAssertEqual(JobRules.parse("No BGM", revision: true), .noMusic)
        XCTAssertEqual(JobRules.parse("Do not remove the music", revision: true), .manual)
        XCTAssertEqual(JobRules.parse("Check 0:20", revision: true), .visit(20))
        XCTAssertEqual(JobRules.parse("At 20s the logo is cut off", revision: true), .visit(20))
        XCTAssertEqual(JobRules.parse("Around 45 seconds, the sound is too loud", revision: true), .visit(45))
        XCTAssertEqual(JobRules.parse("Make it pop more", revision: true), .manual)
    }

    /// 日本語の読み取りは今までどおり
    func testJapaneseStillWins() {
        XCTAssertEqual(JobRules.parse("60秒以内", revision: false), .maximum(60))
        XCTAssertEqual(JobRules.parse("「絶対」は禁止", revision: false), .forbidden("絶対"))
        XCTAssertEqual(JobRules.parse("60秒以内ではなく90秒", revision: false), .manual)
        XCTAssertEqual(JobRules.parse("BGMを削除しない", revision: true), .manual)
    }

    /// 読み取った条件が、確認の一覧と作品の条件に入る
    func testPreviewAppliesEnglishBrief() {
        let s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(), audio: AudioSettings(), canvas: CanvasSettings())
        let lines = ["Under 60 seconds", "Mention \"Glow\" at least 2 times", "Do not say \"cheap\"", "Make it fun"]
        let plan = JobRules.preview(s, lines: lines, selected: [0, 1, 2, 3], revision: false)
        XCTAssertEqual(plan.result.sponsorBrief?.maxSeconds, 60)
        XCTAssertEqual(plan.result.sponsorBrief?.mustSay, ["Glow"])
        XCTAssertEqual(plan.result.sponsorBrief?.minMentions?["Glow"], 2)
        XCTAssertEqual(plan.result.sponsorBrief?.avoid, ["cheap"])
        XCTAssertEqual(plan.result.sponsorBrief?.workNotes, ["Make it fun"])
        XCTAssertFalse(plan.conflict)

        let again = JobRules.preview(plan.result, lines: ["Mention \"Glow\" at least once"], selected: [0], revision: false)
        XCTAssertNil(again.result.sponsorBrief?.minMentions?["Glow"])
    }
}
