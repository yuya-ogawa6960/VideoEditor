import XCTest
@testable import VideoEditor

final class RenderPreparationTests: XCTestCase {
    func testMissingLUT() async {
        let name = UUID().uuidString + ".cube"
        do {
            try await FilterLUT.prepare([name], required: true)
            XCTFail()
        } catch {
            XCTAssertNil(FilterLUT.fileCube(named: name))
        }
    }
}
