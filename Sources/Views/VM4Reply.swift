import SwiftUI
import UIKit

enum VM4Reply {
    static func draft(_ rows: [RevisionRecheck.Row]) -> String {
        var groups = [String: RevisionRecheck.Status]()
        var order = [String]()
        for row in rows {
            let line = row.line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !line.isEmpty else { continue }
            if groups[line] == nil { order.append(line) }
            let status: RevisionRecheck.Status = row.pending ? .needsEye : row.status
            if groups[line] == .differs || (groups[line] == .needsEye && status == .confirmed) { continue }
            groups[line] = status
        }
        guard !order.isEmpty else { return "" }
        var output = [String(localized: "修正のご依頼ありがとうございます。現在の対応状況をご連絡します。")]
        func section(_ status: RevisionRecheck.Status, _ heading: String) {
            let matching = order.filter { groups[$0] == status }
            guard !matching.isEmpty else { return }
            output.append("")
            output.append(heading)
            output.append(contentsOf: matching.map { "・" + $0 })
        }
        section(.confirmed, String(localized: "編集データ上で反映を確認した項目"))
        section(.differs, String(localized: "ご依頼と異なるため、対応が必要な項目"))
        section(.needsEye, String(localized: "映像・音声での確認が必要な項目"))
        output.append("")
        output.append(String(localized: "上記は編集データに基づく途中報告です。"))
        return output.joined(separator: "\n")
    }
}

struct VM4ReplyButton: View {
    let rows: [RevisionRecheck.Row]
    @State private var showing = false
    @State private var draft = ""
    @State private var copied = false
    @State private var initial = [RevisionRecheck.Row]()

    var body: some View {
        Button("企業への返信下書き") {
            initial = rows
            draft = VM4Reply.draft(rows)
            copied = false
            showing = true
        }
        .sheet(isPresented: $showing) {
            NavigationStack {
                VStack(alignment: .leading, spacing: VM.Space.m) {
                    Text("依頼文を含みます。社内メモや不要な情報を削ってからコピーしてください。自動送信はしません。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                    if initial != rows {
                        Text("修正状況が変わりました。下書きを開き直してください。")
                            .font(VM.Font.body)
                            .foregroundStyle(VM.Palette.warning)
                    }
                    TextEditor(text: $draft)
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .scrollContentBackground(.hidden)
                        .vmCard(padding: VM.Space.s)
                        .onChange(of: draft) { _, _ in copied = false }
                    Button {
                        UIPasteboard.general.string = draft
                        copied = true
                    } label: {
                        Text(copied ? String(localized: "コピーしました") : String(localized: "返信文をコピー"))
                    }
                    .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                    .disabled(initial != rows || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(VM.Space.l)
                .vmScreenBackground()
                .tint(VM.Palette.accent)
                .toolbarBackground(VM.Palette.background, for: .navigationBar)
                .navigationTitle("企業への返信下書き")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("閉じる") { showing = false } }
            }
        }
    }
}
