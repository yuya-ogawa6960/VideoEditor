import XCTest
@testable import VideoEditor

final class PatternChoiceTests: XCTestCase {
    func testThreshold() {
        XCTAssertFalse(PatternPreferences.often(2,2))
        XCTAssertFalse(PatternPreferences.often(3,6))
        XCTAssertTrue(PatternPreferences.often(3,5))
    }
    func testOnlyApproved() {
        var p = PatternPreferences()
        var suggestion = PatternPreferences()
        suggestion.music = false
        suggestion.keepRetakes = true
        p.accept(suggestion,fields:[.music])
        var s = AutoEditSettings()
        s.cutRetakes = true
        p.apply(&s)
        XCTAssertEqual(s.wantsMusic,false)
        XCTAssertTrue(s.cutRetakes)
    }
    func testSameProjectDoesNotVoteTwiceAndRejectedOffersWait() {
        let s = ProjectSnapshot(clips:[],subtitles:[],subtitleStyle:SubtitleStyle(),audio:AudioSettings(),canvas:CanvasSettings())
        let start = VideoPatternObservation(snapshot:s,settings:AutoEditSettings())
        var end = start
        end.musicEnabled = true
        let id = UUID()
        func row() -> VideoPatternChange {
            VideoPatternChange(projectID:UUID(),patternID:id,before:start,after:end,cutKinds:["silence"],
                restoredKinds:["silence"],exportedAt:Date())
        }
        let a = row()
        XCTAssertTrue(PatternPreferences.proposed([a,a,a]).fields.isEmpty)
        let records = [a,row(),row()]
        let suggestion = PatternPreferences.proposed(records)
        XCTAssertEqual(suggestion.music,true)
        XCTAssertEqual(suggestion.keepSilence,true)
        var choice = PatternChoice()
        choice.seen = records.map(\.projectID)
        XCTAssertTrue(choice.suggestion(records).fields.isEmpty)
        XCTAssertFalse(choice.suggestion([row(),row(),row(),row(),row()]).fields.isEmpty)
        choice.enabled = false
        XCTAssertTrue(choice.suggestion([row(),row(),row(),row(),row()]).fields.isEmpty)
    }

    @MainActor
    func testChoiceReset() throws {
        let id = UUID()
        let d = try XCTUnwrap(UserDefaults(suiteName:id.uuidString))
        defer { d.removePersistentDomain(forName:id.uuidString) }
        PatternChoice(enabled:false).save(id,defaults:d)
        XCTAssertFalse(PatternChoice.read(id,defaults:d).enabled)
        PatternChoice.remove(id,defaults:d)
        XCTAssertTrue(PatternChoice.read(id,defaults:d).enabled)
    }
}
