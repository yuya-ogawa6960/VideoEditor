import Foundation
import XCTest
@testable import VideoEditor

final class UX1SoundTextTests: XCTestCase {
    func testFirstStarCreatesFavoriteWithSoundAndSecondTapRemovesOnlySound() throws {
        let first = VM2SoundBank.quickToggle(Data(), sound: "a")
        let group = try XCTUnwrap(VM2SoundBank.read(first).first)
        XCTAssertEqual(group.ids, ["a"])
        let second = VM2SoundBank.quickToggle(first, sound: "b")
        let third = VM2SoundBank.quickToggle(second, sound: "a")
        XCTAssertEqual(VM2SoundBank.read(third).map { $0.id }, [group.id])
        XCTAssertEqual(VM2SoundBank.read(third).first?.ids, ["b"])
    }

    func testQuickToggleRequiresChoiceWhenSeveralFavoritesExistAndProtectsUnreadableData() throws {
        let groups = [VM2SoundBank(name: "A"), VM2SoundBank(name: "B")]
        let data = try JSONEncoder().encode(groups)
        XCTAssertEqual(VM2SoundBank.quickToggle(data, sound: "a"), data)
        let damaged = Data([0xff])
        XCTAssertEqual(VM2SoundBank.quickToggle(damaged, sound: "a"), damaged)
        let empty = try JSONEncoder().encode([VM2SoundBank]())
        XCTAssertEqual(VM2SoundBank.read(VM2SoundBank.quickToggle(empty, sound: "a")).first?.ids, ["a"])
    }

    func testNameValidationHandlesWhitespaceAndFixedListLabel() {
        let groups = [VM2SoundBank(name: "A")]
        for name in [" ", " A ", "一覧", String(localized: "一覧")] {
            XCTAssertNotNil(VM2SoundBank.nameIssue(name, among: groups))
        }
        XCTAssertNil(VM2SoundBank.nameIssue("B", among: groups))
    }

    func testSearchUsesCategoryAsWellAsNormalizedName() {
        let item = SFXItem(id: "a", category: .transition, nameKey: "シュッ", isAmbience: false)
        let other = SFXItem(id: "b", category: .food, nameKey: "バリバリ", isAmbience: false)
        let sounds = [item, other]
        XCTAssertEqual(SFXLibrary.search(item.category.title, in: sounds), [item])
        XCTAssertEqual(SFXLibrary.search(" しゅっ ", in: sounds), [item])
        XCTAssertTrue(SFXLibrary.search(" ", in: sounds).isEmpty)
    }

    func testRapidRepeatStillAllowsIntentionalLayeringOrAnotherPosition() {
        XCTAssertTrue(EditorSoundEffectsPanel.isRapidRepeat(elapsed: 0.15, lastStart: 3, start: 3.001))
        XCTAssertFalse(EditorSoundEffectsPanel.isRapidRepeat(elapsed: 0.9, lastStart: 3, start: 3))
        XCTAssertFalse(EditorSoundEffectsPanel.isRapidRepeat(elapsed: 0.1, lastStart: 3, start: 3.1))
    }

    func testTelopComparesAppliedAppearanceAndPositionButNotTiming() throws {
        XCTAssertNil(VM2Telop(TextClip(text: " \n", start: 0)))
        var original = TextClip(text: "ABC", start: 0)
        original.center = NormalizedPoint(x: 0.5, y: 0.3)
        let first = try XCTUnwrap(VM2Telop(original))
        var copy = original
        copy.start = 9
        copy.duration = 4
        XCTAssertTrue(first.matches(try XCTUnwrap(VM2Telop(copy))))
        copy.center = NormalizedPoint(x: 0.5, y: 0.8)
        let lower = try XCTUnwrap(VM2Telop(copy))
        XCTAssertFalse(first.matches(lower))
        XCTAssertNotEqual(first.placement, lower.placement)
        copy = original
        copy.style.vertical.toggle()
        XCTAssertFalse(first.matches(try XCTUnwrap(VM2Telop(copy))))
    }
}
