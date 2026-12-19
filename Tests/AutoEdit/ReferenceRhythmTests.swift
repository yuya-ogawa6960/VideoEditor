import XCTest
@testable import VideoEditor

final class ReferenceRhythmTests: XCTestCase {
    func testCutsAndCooldown() {
        let a:[UInt8] = [0,0,0], b:[UInt8] = [230,230,230]
        XCTAssertEqual(ReferenceRhythm.cutTimes([(0,a),(0.25,b),(0.5,a),(0.75,b)]),[0.25,0.75])
        XCTAssertEqual(ReferenceRhythm.cutTimes([(0,a),(1,b)]),[])
    }
    func testRMS() {
        XCTAssertNil(ReferenceRhythm.rms(sum:0,count:0))
        XCTAssertEqual(ReferenceRhythm.rms(sum:1,count:4) ?? 0,-6.02,accuracy:0.01)
        XCTAssertEqual(ReferenceRhythm.rms(sum:0,count:8),-96)
    }
    func testUnselectedFields() {
        var item = ReferenceCaptionRules.makePattern(name:"test",style:SubtitleStyle(),aspect:.square)
        XCTAssertNil(item.settingsForNewMaterial().wantsMusic)
        item.referenceMusic = 0
        item.referencePace = "fast"
        item.referenceTone = [0.01,0.1,1]
        let value = item.settingsForNewMaterial()
        XCTAssertEqual(value.wantsMusic,false)
        XCTAssertEqual(value.pace,.fast)
        XCTAssertFalse(value.applyLook)
    }
}
