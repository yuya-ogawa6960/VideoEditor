import XCTest
@testable import VideoEditor
final class VM2SoundTests: XCTestCase {
    func testToggleAndOrder() throws {
        let a = VM2SoundBank(name:"A"), b = VM2SoundBank(name:"B")
        var data = try JSONEncoder().encode([a,b])
        for key in ["a","b","a","c"] { data = VM2SoundBank.toggled(data,bank:a.id,sound:key) }
        XCTAssertEqual(VM2SoundBank.read(data).map { $0.ids },[["b","c"],[]])
        XCTAssertEqual(VM2SoundBank.toggled(data,bank:UUID(),sound:"x"),data)
    }
    func testUnavailableIsSkipped() {
        XCTAssertTrue(VM2SoundBank(name:"A",ids:["unknown.id"]).items.isEmpty)
        XCTAssertTrue(VM2SoundBank.read(Data()).isEmpty)
    }
}