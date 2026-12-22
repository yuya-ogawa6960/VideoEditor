import SwiftUI

// =====================================================================
// 設定の「用語の登録」: 文字起こしのあとに自動で置き換える言葉の一覧(追加・スワイプで削除)
// =====================================================================

struct CaptionTermListView: View {
    @Environment(\.captionScopes) private var context
    @State private var selected = CaptionTermScope.global
    @State private var terms: [CaptionTerm] = CaptionTermDictionary.load()
    @State private var newFrom = ""
    @State private var newTo = ""

    private var canAdd: Bool {
        let from = newFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        return !from.isEmpty && from != newTo.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            CaptionScopePicker(context: context, selected: $selected)
                .onChange(of: selected) { _, value in terms = value.load() }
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
            }
            .listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)

            Section {
                if terms.isEmpty {
                    Text("登録した用語はありません")
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                ForEach(terms) { term in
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
                .onDelete { offsets in
                    terms.remove(atOffsets: offsets)
                    selected.save(terms)
                }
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
