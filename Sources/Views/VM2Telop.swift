import SwiftUI

struct VM2Telop: Codable, Identifiable {
    var id = UUID()
    let saved: StoredTextClip

    static func eligible(_ t: TextClip) -> Bool {
        !t.isSticker && t.mosaic == nil && t.vectorSticker == nil && t.keyframes.isEmpty && t.template != .chapterLabel
    }

    init?(_ source: TextClip) {
        guard Self.eligible(source), !source.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var item = source
        item.id = id
        item.start = 0
        item.duration = 3
        saved = StoredTextClip(item)
    }

    func applying(to target: TextClip) -> TextClip? {
        guard Self.eligible(target) else { return nil }
        var item = saved.value
        guard Self.eligible(item) else { return nil }
        item.id = target.id
        item.start = target.start
        item.duration = target.duration
        item.animIn = target.animIn
        item.animInDuration = target.animInDuration
        item.animOut = target.animOut
        item.animOutDuration = target.animOutDuration
        return item
    }
}

struct VM2TelopMenu: View {
    let current: TextClip
    let apply: (TextClip) -> Void
    @AppStorage("vm.w2.telops") private var data = Data()
    @State private var open = false

    private var list: [VM2Telop] {
        (try? JSONDecoder().decode([VM2Telop].self,from:data)) ?? []
    }
    var body: some View {
        if VM2Telop.eligible(current) {
            Button("定型テロップ") { open = true }
                .buttonStyle(.bordered)
                .sheet(isPresented: $open) {
                    NavigationStack {
                        List {
                            Button("今の文字・位置・見た目を保存") {
                                guard let item = VM2Telop(current) else { return }
                                save([item] + list)
                            }.disabled(current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Section("選択中の文字を置き換えます。表示時間は変わりません。") {
                                ForEach(list) { preset in
                                    Button {
                                        if let next = preset.applying(to: current) {
                                            apply(next)
                                            open = false
                                        }
                                    } label: {
                                        Text(verbatim: preset.saved.text).lineLimit(3)
                                    }
                                }.onDelete { offsets in
                                    var items = list
                                    items.remove(atOffsets: offsets)
                                    save(items)
                                }
                            }
                        }
                        .navigationTitle("定型テロップ")
                        .toolbar { Button("閉じる") { open = false } }
                    }
                }
        }
    }
    private func save(_ items: [VM2Telop]) {
        if let encoded = try? JSONEncoder().encode(items) { data = encoded }
    }
}