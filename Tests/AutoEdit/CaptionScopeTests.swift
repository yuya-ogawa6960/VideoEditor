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
        XCTAssertNotEqual(CaptionScope.job(id).key, CaptionScope.project(id).key)
        XCTAssertNotEqual(CaptionScope.pattern(id).key, CaptionScope.job(id).key)
        XCTAssertNil(CaptionScopes(project: id).linked)
        XCTAssertNil(CaptionScope.global.key)
    }

    func testDeletionPreservesSharedDictionaryUntilLastProject() throws {
        let suite = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        let project = try XCTUnwrap(CaptionScope.project(a).key)
        let job = try XCTUnwrap(CaptionScope.job(a).key)
        let pattern = try XCTUnwrap(CaptionScope.pattern(a).key)
        for key in [project,job,pattern] { db.set("saved",forKey: key) }
        db.set(a.uuidString, forKey: CaptionScopes(project: b).bindingKey)
        CaptionTermCleanup.project(a,remaining: [b],defaults: db)
        XCTAssertNil(db.object(forKey: project))
        XCTAssertNotNil(db.object(forKey: job))
        XCTAssertNotNil(db.object(forKey: pattern))
        CaptionTermCleanup.project(b,remaining: [],defaults: db)
        XCTAssertNil(db.object(forKey: job))
        CaptionTermCleanup.pattern(a,defaults: db)
        XCTAssertNil(db.object(forKey: pattern))
    }
}
