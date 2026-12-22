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

    // 表示時間とアニメーションは呼び出し先のものを使う。実際に反映する部分だけ比べる。
    func matches(_ other: VM2Telop) -> Bool {
        let target = saved.value
        guard let applied = other.applying(to: target) else { return false }
        return applied == target
    }

    var placement: String {
        let value = saved.value
        let x = String(format: "%.1f%%", value.center.x * 100)
        let y = String(format: "%.1f%%", value.center.y * 100)
        return String(localized: "横 \(x)・縦 \(y)") + "  ·  " + value.template.displayName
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
    @State private var feedback: String?

    private var list: [VM2Telop]? {
        if data.isEmpty { return [] }
        return try? JSONDecoder().decode([VM2Telop].self, from: data)
    }
    var body: some View {
        if VM2Telop.eligible(current) {
            Button("定型テロップ") { feedback = nil; open = true }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: VM.Radius.button))
                .tint(VM.Palette.accent)
                .sheet(isPresented: $open) {
                    NavigationStack {
                        List {
                            if let items = list {
                                saveSection()
                                if items.isEmpty {
                                    Text("保存した定型テロップはまだありません。")
                                        .font(VM.Font.body)
                                        .foregroundStyle(VM.Palette.textSecondary)
                                        .listRowBackground(VM.Palette.surface)
                                } else {
                                    presets(items)
                                }
                            } else {
                                Text("定型テロップを読み込めません。アプリを開き直してください。")
                                    .font(VM.Font.body)
                                    .foregroundStyle(VM.Palette.danger)
                                    .listRowBackground(VM.Palette.surface)
                            }
                        }
                        .scrollContentBackground(.hidden)
                        .vmScreenBackground()
                        .tint(VM.Palette.accent)
                        .navigationTitle("定型テロップ")
                        .toolbarBackground(VM.Palette.background, for: .navigationBar)
                        .toolbar { Button("閉じる") { open = false } }
                    }
                }
        }
    }
    private func saveSection() -> some View {
        let item = VM2Telop(current)
        return Section {
            Button("今の文字・位置・見た目を保存") {
                guard let item, let currentList = list else { return }
                if currentList.contains(where: { item.matches($0) }) {
                    feedback = String(localized: "同じ定型テロップを保存済みです。")
                    return
                }
                save([item] + currentList, message: String(localized: "定型テロップを保存しました。"))
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            .disabled(item == nil)
            if item == nil {
                Text("保存するには、先に文字を入力してください。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else if let feedback {
                Text(feedback).font(VM.Font.caption).foregroundStyle(VM.Palette.textPrimary)
            }
        } footer: {
            Text("定型テロップには文字と位置も残ります。見た目だけ残すには「スタイル」の「保存…」を使います。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }
        .listRowBackground(VM.Palette.surface)
    }

    private func presets(_ items: [VM2Telop]) -> some View {
        Section {
            ForEach(items) { preset in
                Button {
                    if let next = preset.applying(to: current) {
                        apply(next)
                        open = false
                    }
                } label: {
                    VStack(alignment: .leading, spacing: VM.Space.xs) {
                        Text(verbatim: preset.saved.text)
                            .font(VM.Font.body.weight(.semibold))
                            .foregroundStyle(VM.Palette.accent)
                            .lineLimit(3)
                        Text(verbatim: preset.placement)
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                }
            }.onDelete { offsets in
                var next = items
                next.remove(atOffsets: offsets)
                save(next, message: nil)
            }
        } header: {
            Text("選択中の文字を置き換えます。表示時間は変わりません。")
        } footer: {
            Text("左にスワイプすると削除できます。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }
        .listRowBackground(VM.Palette.surface)
    }

    private func save(_ items: [VM2Telop], message: String?) {
        guard let encoded = try? JSONEncoder().encode(items) else {
            feedback = String(localized: "定型テロップを保存できませんでした。文字と位置を確認してください。")
            return
        }
        data = encoded
        feedback = message
    }
}