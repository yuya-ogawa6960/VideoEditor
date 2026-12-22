import SwiftUI

struct VM2SoundBank: Codable, Identifiable {
    var id = UUID()
    var name: String
    var ids: [String] = []

    static func read(_ data: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self,from:data)) ?? []
    }
    static func toggled(_ data: Data, bank: UUID, sound: String) -> Data {
        var all = read(data)
        guard let i = all.firstIndex(where: { $0.id == bank }) else { return data }
        if all[i].ids.contains(sound) { all[i].ids.removeAll { $0 == sound } }
        else { all[i].ids.append(sound) }
        return (try? JSONEncoder().encode(all)) ?? data
    }
    // 0件のときは押した音も一緒に保存。複数あるときはメニューで選ぶ。
    static func quickToggle(_ data: Data, sound: String) -> Data {
        let all: [Self]
        if data.isEmpty {
            all = []
        } else {
            guard let decoded = try? JSONDecoder().decode([Self].self, from: data) else { return data }
            all = decoded
        }
        if all.isEmpty {
            let first = Self(name: String(localized: "お気に入り"), ids: [sound])
            return (try? JSONEncoder().encode([first])) ?? data
        }
        guard all.count == 1, let first = all.first else { return data }
        return toggled(data, bank: first.id, sound: sound)
    }

    static func nameIssue(_ name: String, among all: [Self]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "お気に入りの名前を入力してください。") }
        if trimmed == String(localized: "一覧") || trimmed == "一覧" {
            return String(localized: "「一覧」は使えません。別の名前を入力してください。")
        }
        if all.contains(where: { $0.name == trimmed }) {
            return String(localized: "この名前は使われています。別の名前を入力してください。")
        }
        return nil
    }

    static let catalog: [String: SoundEffectItem] = {
        var list = SFXLibrary.available.map { SoundEffectItem.bundled($0) }
        list += SoundEffectKind.allCases.map { SoundEffectItem.kind($0) }
        for scene in SoundScene.allCases {
            list += SoundRecipe.recipes(in: scene).map { SoundEffectItem.recipe($0) }
        }
        return Dictionary(list.map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
    }()
    var items: [SoundEffectItem] { ids.compactMap { Self.catalog[$0] } }
}

struct VM2SoundBar: View {
    @Binding var data: Data
    @Binding var selected: UUID?
    @State private var open = false
    var body: some View {
        let all = VM2SoundBank.read(data)
        if !all.isEmpty || open {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: VM.Space.s) {
                    EditorChip(title: String(localized: "一覧"), isSelected: selected == nil) { selected = nil }
                    ForEach(all) { bank in
                        let title = bank.name == String(localized: "一覧") ? "★ " + bank.name : bank.name
                        EditorChip(title: title, isSelected: selected == bank.id) { selected = bank.id }
                    }
                    Button("お気に入りを管理") { open = true }
                        .font(VM.Font.caption.weight(.semibold))
                        .tint(VM.Palette.accent)
                        .frame(minHeight: 44)
                }
            }
            .sheet(isPresented: $open) { VM2SoundManager(data: $data, selected: $selected) }
        }
    }
}

struct VM2SoundManager: View {
    @Binding var data: Data
    @Binding var selected: UUID?
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let all = VM2SoundBank.read(data)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = VM2SoundBank.nameIssue(trimmed, among: all)
        NavigationStack {
            List {
                TextField("お気に入りの名前", text: $name)
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .listRowBackground(VM.Palette.surface)
                Button("お気に入りを作る") {
                    save(all + [VM2SoundBank(name: trimmed)])
                    selected = nil
                    dismiss()
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                .listRowBackground(VM.Palette.surface)
                .disabled(issue != nil)
                if let issue {
                    Text(issue)
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .listRowBackground(VM.Palette.surface)
                }
                Text("一覧で効果音の星を押すと、お気に入りに登録できます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .listRowBackground(VM.Palette.surface)
                ForEach(all) { bank in
                    LabeledContent(bank.name, value: String(bank.ids.count))
                        .font(VM.Font.body.monospacedDigit())
                        .listRowBackground(VM.Palette.surface)
                }.onDelete { offsets in
                    var next = all
                    next.remove(atOffsets: offsets)
                    if !next.contains(where: { $0.id == selected }) { selected = nil }
                    save(next)
                }
            }
            .scrollContentBackground(.hidden)
            .vmScreenBackground()
            .tint(VM.Palette.accent)
            .navigationTitle("お気に入りの効果音")
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
            .toolbar { Button("閉じる") { dismiss() } }
        }
    }
    private func save(_ next: [VM2SoundBank]) {
        if let encoded = try? JSONEncoder().encode(next) { data = encoded }
    }
}