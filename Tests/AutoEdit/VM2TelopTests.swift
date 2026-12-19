import XCTest
@testable import VideoEditor
final class VM2TelopTests: XCTestCase {
    func testRecallRetainsIdentityAndTiming() throws {
        var a = TextClip(text: "A",start: 1)
        a.center = NormalizedPoint(x: 0.2,y: 0.7)
        a.rotation = 12
        let preset = try XCTUnwrap(VM2Telop(a))
        let saved = try JSONDecoder().decode(VM2Telop.self,from: JSONEncoder().encode(preset))
        var b = TextClip(text: "B",start: 12)
        b.duration = 7
        let out = try XCTUnwrap(saved.applying(to:b))
        XCTAssertEqual(out.text,"A")
        XCTAssertEqual(out.center,a.center)
        XCTAssertEqual(out.rotation,12)
        XCTAssertEqual(out.id,b.id)
        XCTAssertEqual(out.start,12)
        XCTAssertEqual(out.duration,7)
    }
    func testExcludeChapterAndEmpty() {
        var t = TextClip(text: " ",start: 0)
        XCTAssertNil(VM2Telop(t))
        t.text = "chapter"
        t.template = .chapterLabel
        XCTAssertNil(VM2Telop(t))
    }
}