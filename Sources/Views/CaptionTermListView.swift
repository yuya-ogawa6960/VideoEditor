import SwiftUI

// =====================================================================
// 設定の「用語の登録」: お店や人の名前の正しい書き方と、文字起こしのあとに自動で置き換える言葉の一覧(追加・スワイプで削除)
// =====================================================================

struct CaptionTermListView: View {
    @Environment(\.captionScopes) private var context
    @State private var selected = CaptionTermScope.global
    @State private var terms: [CaptionTerm] = CaptionTermDictionary.load()
    @State private var newFrom = ""
    @State private var newTo = ""
    @State private var newName = ""

    /// 正しい書き方だけを登録したもの
    private var names: [CaptionTerm] { terms.filter { $0.from.isEmpty } }
    /// 置き換える前と後を登録したもの
    private var pairs: [CaptionTerm] { terms.filter { !$0.from.isEmpty } }

    private func delete(_ offsets: IndexSet, of shown: [CaptionTerm]) {
        let ids = Set(offsets.map { shown[$0].id })
        terms.removeAll { ids.contains($0.id) }
        selected.save(terms)
    }

    private var canAdd: Bool {
        let from = newFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        return !from.isEmpty && from != newTo.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            CaptionScopePicker(context: context, selected: $selected)
                .onChange(of: selected) { _, value in terms = value.load() }
            Section {
                TextField("正しい書き方", text: $newName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("追加") {
                    selected.add(name: newName)
                    terms = selected.load()
                    newName = ""
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ForEach(names) { term in
                    Text(verbatim: term.to)
                        .foregroundStyle(VM.Palette.textPrimary)
                }
                .onDelete { delete($0, of: names) }
            } header: {
                Text("お店や人の名前")
            } footer: {
                Text("声が「あおぞらこーひー」のようにかなで聞き取られても、登録した書き方で字幕にします。AIの直しでも変えません。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            .listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)

            Section {
                HStack(spacing: VM.Space.s) {
                    TextField("変える前", text: $newFrom)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(VM.Palette.textSecondary)
                    TextField("変えた後", text: $newTo)
                }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                Button("追加") {
                    selected.add(from: newFrom, to: newTo)
                    terms = selected.load()
                    newFrom = ""
                    newTo = ""
                }
                .disabled(!canAdd)
                if pairs.isEmpty {
                    Text("登録した用語はありません")
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                ForEach(pairs) { term in
                    HStack(spacing: VM.Space.s) {
                        Text(verbatim: term.from)
                            .foregroundStyle(VM.Palette.textSecondary)
                        Image(systemName: "arrow.right")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                        if term.to.isEmpty {
                            Text("削除")
                                .foregroundStyle(VM.Palette.danger)
                        } else {
                            Text(verbatim: term.to)
                                .foregroundStyle(VM.Palette.textPrimary)
                        }
                    }
                }
                .onDelete { delete($0, of: pairs) }
            } header: {
                Text("言葉の置き換え")
            } footer: {
                Text("文字起こしのあとに自動で置き換えます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            .listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)
        }
        .scrollContentBackground(.hidden)
        .vmScreenBackground()
        .tint(VM.Palette.accent)
        .navigationTitle("用語の登録")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(VM.Palette.background, for: .navigationBar)
    }
}
