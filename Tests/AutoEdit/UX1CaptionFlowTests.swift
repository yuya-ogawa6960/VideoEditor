import XCTest
import Foundation
@testable import VideoEditor

final class UX1CaptionFlowTests: XCTestCase {
    func testModelPreparationAndFinishingHideRecognitionPercent() {
        XCTAssertNil(UX1CaptionFlow.fraction(0, preparing: true, finishing: false))
        XCTAssertNil(UX1CaptionFlow.fraction(1, preparing: false, finishing: true))
        XCTAssertNil(UX1CaptionFlow.fraction(0.8, preparing: false, finishing: true))
        XCTAssertEqual(UX1CaptionFlow.fraction(0.45, preparing: false, finishing: false), 0.45)
    }

    func testPartialResultCannotLookCompleteOrClaimZeroNewCaptionsWereAdded() {
        let full = UX1CaptionFlow.resultTitle(count: 3, partial: false)
        let some = UX1CaptionFlow.resultTitle(count: 3, partial: true)
        let none = UX1CaptionFlow.resultTitle(count: 0, partial: true)
        XCTAssertNotEqual(some, full)
        XCTAssertNotEqual(none, full)
        XCTAssertNotEqual(none, some)
    }

    func testPreviewShrinksForKeyboardAndKeepsRestingHeight() {
        XCTAssertEqual(UX1CaptionFlow.previewHeight(length: 300, portrait: true, editing: true), 96)
        XCTAssertEqual(UX1CaptionFlow.previewHeight(length: 700, portrait: false, editing: true), 110)
        XCTAssertEqual(UX1CaptionFlow.previewHeight(length: 700, portrait: true, editing: false), 280)
        XCTAssertEqual(UX1CaptionFlow.previewHeight(length: 300, portrait: false, editing: false), 220)
    }
}
