import XCTest
@testable import VideoEditor

final class PatternPaceTests: XCTestCase {
    func testIndependentPatternsAndLatestChoice() throws {
        let suite = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        PatternPace.save(.tight, for: a, defaults: db)
        XCTAssertEqual(PatternPace.ordered(a, defaults: db).first, .tight)
        XCTAssertEqual(PatternPace.ordered(b, defaults: db), SilenceCutPace.allCases)
        PatternPace.save(.snappy, for: a, defaults: db)
        XCTAssertEqual(PatternPace.ordered(a, defaults: db), [.snappy, .normal, .tight])
        XCTAssertEqual(db.string(forKey: "vm.pace." + a.uuidString), "snappy")
    }

    func testMissingAndUnknownPace() throws {
        let suite = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let id = UUID()
        db.set("future", forKey: "vm.pace." + id.uuidString)
        PatternPace.save(.tight, for: nil, defaults: db)
        XCTAssertEqual(PatternPace.ordered(id, defaults: db), SilenceCutPace.allCases)
        XCTAssertEqual(PatternPace.ordered(nil, defaults: db), SilenceCutPace.allCases)
    }
}
