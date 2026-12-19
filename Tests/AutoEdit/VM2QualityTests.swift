import XCTest
@testable import VideoEditor
final class VM2QualityTests: XCTestCase {
    func testPeakAcrossChunks() {
        var p = VM2Quality.Peaks()
        p.feed([1,0,1,-1])
        XCTAssertNil(p.first)
        p.feed([1])
        XCTAssertEqual(p.first,2)
    }
    func testVideoRangeAndPadding() {
        XCTAssertTrue([UInt8](arrayLiteral:16,16,255,16,16,255).withUnsafeBufferPointer {
            VM2Quality.dark($0.baseAddress!, width: 2,height: 2,stride: 3)
        })
        XCTAssertFalse([UInt8](arrayLiteral:16,80).withUnsafeBufferPointer {
            VM2Quality.dark($0.baseAddress!,width: 2,height: 1,stride: 2)
        })
    }
    func testSubtitleEdges() {
        let size = CGSize(width: 100,height: 100)
        XCTAssertFalse(VM2Quality.outside(CGRect(origin: .zero,size: size),size))
        XCTAssertTrue(VM2Quality.outside(CGRect(x: -4,y: 0,width: 10,height: 10),size))
    }
    func testOpeningFadeAndLongBlackRunDoNotHideLaterFrames() {
        var hits = VM2Quality.BlackCandidates()
        for i in 0...100 { hits.record(Double(i) / 25) }
        hits.record(4.5)
        hits.record(5.5)
        hits.record(32)
        XCTAssertEqual(hits.times, [0, 5.5, 32])
    }

    func testCandidateLimitAndInvalidTimes() {
        var hits = VM2Quality.BlackCandidates()
        hits.record(.nan)
        hits.record(-1)
        for i in 0..<8 { hits.record(Double(i) * 2) }
        XCTAssertTrue(hits.full)
        XCTAssertEqual(hits.times, [0, 2, 4, 6, 8])
    }

    func testProgressReservesCompletionForAudioPhase() {
        XCTAssertNil(VM2Quality.percent(2, duration: 0))
        XCTAssertNil(VM2Quality.percent(.nan, duration: 10))
        XCTAssertEqual(VM2Quality.percent(5, duration: 20), 25)
        XCTAssertEqual(VM2Quality.percent(21, duration: 20), 99)
    }
}