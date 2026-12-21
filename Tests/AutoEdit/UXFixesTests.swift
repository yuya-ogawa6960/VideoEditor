import XCTest
@testable import VideoEditor

final class UXFixesTests: XCTestCase {
    private func start() -> VideoPatternObservation {
        let s = ProjectSnapshot(clips: [], subtitles: [], subtitleStyle: SubtitleStyle(),
                                audio: AudioSettings(), canvas: CanvasSettings())
        return VideoPatternObservation(snapshot: s, settings: AutoEditSettings())
    }

    private func change(_ project: UUID, pattern: UUID,
                        before: VideoPatternObservation, after: VideoPatternObservation) -> VideoPatternChange {
        VideoPatternChange(projectID: project, patternID: pattern, before: before, after: after,
                           cutKinds: [], restoredKinds: [], exportedAt: Date())
    }

    // A13: 同じ値で採用済みの項目は、もう一度提案しない
    func testAcceptedValueIsNotOfferedAgain() {
        let begin = start()
        var end = begin
        end.musicEnabled = !begin.musicEnabled
        let id = UUID()
        let records = (0..<3).map { _ in change(UUID(), pattern: id, before: begin, after: end) }

        var choice = PatternChoice()
        XCTAssertTrue(choice.suggestion(records).fields.contains(.music))

        choice.accepted.music = end.musicEnabled
        XCTAssertFalse(choice.suggestion(records).fields.contains(.music))
    }

    // A15: 同じプロジェクトを書き出し直したら、最新の結果で数え直す
    func testReExportOfSameProjectRecountsReversal() {
        let begin = start()
        var changed = begin
        changed.pace = begin.pace == "fast" ? "slow" : "fast"
        let pattern = UUID()

        var choice = PatternChoice()
        choice.accepted.pace = begin.pace

        let first = UUID()
        choice.observe(change(first, pattern: pattern, before: begin, after: changed))
        XCTAssertEqual(choice.pauses?["pace"]?.reversals, 1)

        // 同じプロジェクトで直しを戻して書き出し直した
        choice.observe(change(first, pattern: pattern, before: begin, after: begin))
        XCTAssertEqual(choice.pauses?["pace"]?.reversals, 0)

        // 次のプロジェクトで 1 回直しても、まだ採用は外れない
        choice.observe(change(UUID(), pattern: pattern, before: begin, after: changed))
        XCTAssertEqual(choice.accepted.pace, begin.pace)
    }
}
