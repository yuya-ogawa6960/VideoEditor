import XCTest
@testable import VideoEditor

final class EditorEntryPointTests: XCTestCase {
    private typealias Entry = EditorEntryPoints

    func testShortcutContext() {
        XCTAssertTrue(Entry.showsShortcuts(nil, multi: false))
        XCTAssertTrue(Entry.showsShortcuts(.clip(UUID()), multi: false))
        XCTAssertFalse(Entry.showsShortcuts(.clip(UUID()), multi: true))
        XCTAssertFalse(Entry.showsShortcuts(.subtitle(UUID()), multi: false))
    }

    func testShortcutsKeepIDsAndOriginalOrder() {
        let ids = ["clip-ai-autoedit", "text-caption-list", String(localized: "字幕"),
            String(localized: "自動字幕"), "BGM", String(localized: "効果音"),
            String(localized: "おまかせ編集"), "other"]
        let items = ids.map { id in
            EditorToolItem(id, systemImage: "star", id: id, enabled: id != "text-caption-list") {}
        }
        let quick = Entry.shortcuts(in: items)
        XCTAssertEqual(quick.map(\.id), [ids[4], ids[5], ids[3], ids[2], ids[1], ids[6], ids[0]])
        XCTAssertEqual(items.map(\.id), ids)
        XCTAssertEqual(quick.first { $0.id == "text-caption-list" }?.isEnabled, false)
        XCTAssertFalse(Entry.shortcuts(in: Array(items.dropFirst())).contains { $0.id == ids[0] })
    }

    func testSearchAliases() throws {
        let item = EditorToolItem(String(localized: "おまかせ編集 このクリップだけ"),
            systemImage: "star", id: "clip-ai-autoedit") {}
        let e = try XCTUnwrap(EditorToolSearchIndex.flatten([item], isRoot: false, contextTitle: "").first)
        XCTAssertTrue(EditorToolSearchIndex.matches(e, query: String(localized: "自動編集")))
        let manual = EditorToolItem(String(localized: "字幕を手入力"),
            systemImage: "star", id: String(localized: "字幕")) {}
        let m = try XCTUnwrap(EditorToolSearchIndex.flatten([manual], isRoot: true, contextTitle: "").first)
        XCTAssertTrue(EditorToolSearchIndex.matches(m, query: "caption"))
    }

    func testCreationWithExistingSubtitles() {
        for focused in [false, true] {
            XCTAssertTrue(Entry.opensCreation(.automatic, focused: focused))
            XCTAssertFalse(Entry.opensCreation(.translate, focused: focused))
            XCTAssertFalse(Entry.opensCreation(.list, focused: focused))
            XCTAssertEqual(Entry.opensCreation(nil, focused: focused), focused)
        }
    }

    func testInitialAspect() {
        XCTAssertEqual(Entry.initialAspect(nil), .portrait9x16)
        XCTAssertEqual(Entry.initialAspect(.original), .portrait9x16)
        for a in NewProjectAspect.choices { XCTAssertEqual(Entry.initialAspect(a), a) }
    }

    func testNewProjectPicker() {
        XCTAssertTrue(Entry.canStartPicker(empty: true, busy: false))
        XCTAssertFalse(Entry.canStartPicker(empty: false, busy: false))
        XCTAssertFalse(Entry.canStartPicker(empty: true, busy: true))
        XCTAssertFalse(Entry.sortsByDate(.videos))
        XCTAssertFalse(Entry.sortsByDate(.photos))
        XCTAssertTrue(Entry.sortsByDate(.both))
    }
}
