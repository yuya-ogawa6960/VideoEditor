import XCTest
@testable import VideoEditor

final class ClientPresetTests: XCTestCase {
    private func brief() -> SponsorBrief {
        var b = SponsorBrief()
        b.name = "メモ"
        b.minSeconds = 30
        b.maxSeconds = 60
        b.mustSay = ["新発売", "公式サイト"]
        b.delivery = ["新発売": .voice, "消した言葉": .screen, "公式サイト": .either]
        b.avoid = ["絶対"]
        b.minMentions = ["新発売": 2, "公式サイト": 1]
        b.openingPR = 3
        b.workNotes = ["20秒を確認"]
        b.changesMade = ["「安い」を「お手頃」に統一"]
        b.pendingRevisions = ["ロゴを大きく"]
        return b
    }

    func testPresetKeepsOnlyTheRepeatingPromises() {
        let p = ClientPreset(name: "  ABC社\n", brief: brief())
        XCTAssertEqual(p.name, "ABC社")
        XCTAssertEqual(p.mustSay, ["新発売", "公式サイト"])
        XCTAssertEqual(p.delivery, ["新発売": .voice])
        XCTAssertEqual(p.minMentions, ["新発売": 2])
        XCTAssertEqual(p.openingPR, 3)
    }

    func testApplyingKeepsThisProjectsRecords() {
        var current = SponsorBrief()
        current.mustSay = ["古い言葉"]
        current.changesMade = ["前の修正"]
        current.pendingRevisions = ["目で見る"]
        current.workNotes = ["メモ"]
        let p = ClientPreset(name: "ABC社", brief: brief())
        let b = p.applied(to: current)
        XCTAssertEqual(b.name, "ABC社")
        XCTAssertEqual(b.mustSay, ["新発売", "公式サイト"])
        XCTAssertEqual(b.avoid, ["絶対"])
        XCTAssertEqual(b.maxSeconds, 60)
        XCTAssertEqual(b.changesMade, ["前の修正"])
        XCTAssertEqual(b.pendingRevisions, ["目で見る"])
        XCTAssertEqual(b.workNotes, ["メモ"])
        XCTAssertTrue(p.matches(b))
        XCTAssertFalse(p.matches(current))
        XCTAssertFalse(p.matches(nil))
    }

    func testApplyingToAProjectWithoutABrief() {
        let b = ClientPreset(name: "ABC社", brief: brief()).applied(to: nil)
        XCTAssertEqual(b.minSeconds, 30)
        XCTAssertNil(b.changesMade)
    }

    func testSameNameOverwritesAndKeepsItsID() {
        let first = ClientPreset(name: "ABC社", brief: brief())
        var changed = brief()
        changed.maxSeconds = 90
        let second = ClientPreset(name: "ａｂｃ社", brief: changed)
        let other = ClientPreset(name: "別の会社", brief: brief())
        let list = ClientPresets.saved(ClientPresets.saved([first], adding: other), adding: second)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].id, first.id)
        XCTAssertEqual(list[0].maxSeconds, 90)
        XCTAssertEqual(list[1].name, "別の会社")
    }

    func testEmptyNameIsNotSavedAndAFullListNeverDropsOldOnes() {
        XCTAssertTrue(ClientPresets.saved([], adding: ClientPreset(name: " ", brief: brief())).isEmpty)
        var list: [ClientPreset] = []
        for i in 0..<(ClientPresets.limit + 5) {
            list = ClientPresets.saved(list, adding: ClientPreset(name: "会社\(i)", brief: brief()))
        }
        XCTAssertEqual(list.count, ClientPresets.limit)
        XCTAssertEqual(list.first?.name, "会社\(ClientPresets.limit - 1)")
        XCTAssertEqual(list.last?.name, "会社0")
        XCTAssertTrue(ClientPresets.isFull(list, name: "新しい会社"))
        // いっぱいでも、同じ名前の上書きはできる
        XCTAssertFalse(ClientPresets.isFull(list, name: "会社0"))
        var changed = brief()
        changed.maxSeconds = 15
        let updated = ClientPresets.saved(list, adding: ClientPreset(name: "会社0", brief: changed))
        XCTAssertEqual(updated.count, ClientPresets.limit)
        XCTAssertEqual(updated.first?.maxSeconds, 15)
    }

    func testUnreadableFileIsNotTreatedAsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("client-presets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("list.json")
        try Data("こわれた".utf8).write(to: file)
        XCTAssertNil(ClientPresets.read(from: file))
    }

    func testNothingToSaveForAnEmptyBrief() {
        XCTAssertFalse(ClientPresets.canSave(nil))
        XCTAssertFalse(ClientPresets.canSave(SponsorBrief()))
        var b = SponsorBrief()
        b.avoid = ["絶対"]
        XCTAssertTrue(ClientPresets.canSave(b))
    }

    func testFileRoundTrip() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("client-presets-\(UUID().uuidString)").appendingPathComponent("list.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(ClientPresets.read(from: file), [])
        let list = [ClientPreset(name: "ABC社", brief: brief())]
        XCTAssertTrue(ClientPresets.write(list, to: file))
        XCTAssertEqual(ClientPresets.read(from: file), list)
    }
}
