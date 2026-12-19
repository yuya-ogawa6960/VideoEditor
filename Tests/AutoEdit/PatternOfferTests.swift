import XCTest
@testable import VideoEditor

final class PatternOfferTests: XCTestCase {
    private func history(_ count: Int, pattern: UUID) -> [VideoPatternChange] {
        let s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        let start = VideoPatternObservation(snapshot: s, settings: AutoEditSettings())
        return (0..<count).map { _ in
            VideoPatternChange(projectID: UUID(), patternID: pattern, before: start, after: start,
                               cutKinds: [], restoredKinds: [], exportedAt: Date())
        }
    }

    private func suggestion() -> PatternPreferences {
        var value = PatternPreferences()
        value.size = 0.06
        value.volume = 0.3
        value.pace = "fast"
        value.keepSilence = true
        return value
    }

    func testShortOfferShowsAtMostTwoAndCutsComeFirst() {
        XCTAssertEqual(PatternChoice.shortOffer(suggestion()), [.silence, .pace])
        XCTAssertEqual(PatternChoice.shortOffer(suggestion(), limit: 1), [.silence])
        XCTAssertTrue(PatternChoice.shortOffer(PatternPreferences()).isEmpty)

        var one = PatternPreferences()
        one.size = 0.06
        XCTAssertEqual(PatternChoice.shortOffer(one), [.size])
    }

    func testAcceptingTakesOnlyTheShownItemsAndKeepsTheRestOnOffer() {
        let records = history(5, pattern: UUID())
        var choice = PatternChoice()
        let offer = suggestion()

        let taken = choice.answer(offer, fields: [.silence, .pace], accept: true, history: records)

        XCTAssertEqual(taken.fields, [.pace, .silence])
        XCTAssertEqual(choice.accepted.keepSilence, true)
        XCTAssertEqual(choice.accepted.pace, "fast")
        XCTAssertNil(choice.accepted.size)
        XCTAssertNil(choice.accepted.volume)
        // 残りの提案(大きさ・音量)はまだ出せる
        XCTAssertTrue(choice.seen.isEmpty)

        var settings = AutoEditSettings()
        settings.cutNonSpeech = true
        taken.apply(&settings)
        XCTAssertFalse(settings.cutNonSpeech)
        XCTAssertEqual(settings.pace, .fast)
    }

    func testAcceptingTheLastItemsStopsTheOffer() {
        let records = history(5, pattern: UUID())
        var choice = PatternChoice()
        var offer = PatternPreferences()
        offer.pace = "slow"

        choice.answer(offer, fields: [.pace], accept: true, history: records)
        XCTAssertEqual(choice.seen, records.map(\.projectID))
    }

    func testDecliningChangesNothingAndWaitsForNewProjects() {
        let records = history(5, pattern: UUID())
        var choice = PatternChoice()

        let taken = choice.answer(suggestion(), fields: [.silence, .pace], accept: false, history: records)

        XCTAssertTrue(taken.fields.isEmpty)
        XCTAssertTrue(choice.accepted.fields.isEmpty)
        XCTAssertEqual(choice.seen, records.map(\.projectID))
        XCTAssertEqual(choice.pauses?["silence"]?.refusals, 1)
        XCTAssertTrue(choice.suggestion(records).fields.isEmpty)
    }

    func testAnswerWithNothingShownDoesNothing() {
        var choice = PatternChoice()
        choice.answer(suggestion(), fields: [], accept: true, history: history(5, pattern: UUID()))
        XCTAssertTrue(choice.accepted.fields.isEmpty)
        XCTAssertTrue(choice.seen.isEmpty)
        XCTAssertNil(choice.pauses)
    }

    func testAppliedNoteListsWhatWasUsed() {
        XCTAssertNil(PatternChoice.appliedNote(PatternPreferences()))

        var one = PatternPreferences()
        one.pace = "fast"
        let single = PatternChoice.appliedNote(one)
        XCTAssertNotNil(single)
        XCTAssertTrue(single?.contains(one.label(.pace)) == true)

        // BGM を付けなかった回は、音量の好みを反映したと言わない
        var quiet = PatternPreferences()
        quiet.volume = 0.3
        XCTAssertNil(PatternChoice.appliedNote(quiet, music: false))
        XCTAssertNotNil(PatternChoice.appliedNote(quiet, music: true))

        let many = PatternChoice.appliedNote(suggestion(), limit: 3)
        XCTAssertNotNil(many)
        XCTAssertTrue(many?.contains(suggestion().label(.size)) == true)
        // 4 件あるので、4 件目は件数だけにする
        XCTAssertFalse(many?.contains(suggestion().label(.silence)) == true)
    }
}
