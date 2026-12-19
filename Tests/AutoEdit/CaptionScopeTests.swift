import XCTest
@testable import VideoEditor

final class CaptionScopeTests: XCTestCase {
    func testPriorityAndFallback() {
        let layers = ["project","job","pattern","all"].map { [CaptionTerm(from: "x", to: $0)] }
        for i in layers.indices {
            let merged = CaptionScopes.merge(Array(layers.dropFirst(i)))
            XCTAssertEqual(merged, layers[i])
        }
    }

    func testDeletionOverridesReplacementAndRetainsOtherTerms() {
        let terms = CaptionScopes.merge([[CaptionTerm(from: "a", to: "")],
            [CaptionTerm(from: "a", to: "wrong"), CaptionTerm(from: "b", to: "ok")]])
        let cues = [SubtitleCue(start: 0,end: 1,text: "ab")]
        XCTAssertEqual(CaptionTermDictionary.apply(to: cues, scoped: terms).first?.text, "ok")
    }

    func testNamespacesAndNoBrief() {
        let id = UUID()
        XCTAssertNotEqual(CaptionTermScope.job(id).key, CaptionTermScope.project(id).key)
        XCTAssertNotEqual(CaptionTermScope.pattern(id).key, CaptionTermScope.job(id).key)
        XCTAssertNil(CaptionScopes(project: id).linked)
        XCTAssertNil(CaptionTermScope.global.key)
    }
}
