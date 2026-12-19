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
        ScrollView(.horizontal,showsIndicators: false) {
            HStack {
                Button("セットを管理") { open = true }
                EditorChip(title: String(localized: "一覧"), isSelected: selected == nil) { selected = nil }
                ForEach(VM2SoundBank.read(data)) { bank in
                    EditorChip(title: bank.name, isSelected: selected == bank.id) { selected = bank.id }
                }
            }
        }
        .sheet(isPresented: $open) { VM2SoundManager(data: $data, selected: $selected) }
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
        NavigationStack {
            List {
                TextField("セット名", text: $name)
                Button("セットを作る") {
                    save(all + [VM2SoundBank(name: trimmed)])
                    selected = nil
                    dismiss()
                }.disabled(trimmed.isEmpty || all.contains { $0.name == trimmed })
                Text("一覧の星から効果音を登録できます。")
                ForEach(all) { bank in
                    LabeledContent(bank.name, value: String(bank.ids.count))
                }.onDelete { offsets in
                    var next = all
                    next.remove(atOffsets: offsets)
                    if !next.contains(where: { $0.id == selected }) { selected = nil }
                    save(next)
                }
            }
            .navigationTitle("定番の効果音")
            .toolbar { Button("閉じる") { dismiss() } }
        }
    }
    private func save(_ next: [VM2SoundBank]) {
        if let encoded = try? JSONEncoder().encode(next) { data = encoded }
    }
}