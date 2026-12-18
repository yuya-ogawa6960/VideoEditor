import Foundation

enum EditorEntryPoints {
    static func showsShortcuts(_ selection: EditorSelection?, multi: Bool) -> Bool {
        !multi && (selection == nil || selection?.clipID != nil)
    }

    static func shortcuts(in items: [EditorToolItem]) -> [EditorToolItem] {
        let ids = ["BGM", String(localized: "効果音"), String(localized: "自動字幕"),
            String(localized: "字幕"), "text-caption-list",
            String(localized: "おまかせ編集"), "clip-ai-autoedit"]
        return ids.compactMap { id in items.first { $0.id == id } }
    }

    static func opensCreation(_ section: SubtitleEditorSection?, focused: Bool) -> Bool {
        section == .automatic || (section == nil && focused)
    }

    static func initialAspect(_ saved: CanvasAspect?) -> CanvasAspect {
        guard let saved, NewProjectAspect.choices.contains(saved) else { return .portrait9x16 }
        return saved
    }

    static var mixedTitle: String {
        String(localized: "動画と写真を一緒に選ぶ（撮影日時順）")
    }

    static func sortsByDate(_ kind: MediaPickKind) -> Bool { kind == .both }

    static func canStartPicker(empty: Bool, busy: Bool) -> Bool { empty && !busy }
}
