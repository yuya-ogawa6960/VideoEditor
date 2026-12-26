import SwiftUI

struct PatternChoiceView: View {
    let item: VideoPattern
    @State private var state = PatternChoice()
    @State private var offer = PatternPreferences()
    @State private var selection = Set<PatternPreferences.Field>()
    @State private var confirmReset = false
    /// 提案に答えたあとに出す 1 行(反映する・今回は変更しない・もう提案しない)
    @State private var result: String?
    /// この型の手直しの記録があるか(初期化のボタンを出すかどうか)
    @State private var hasRecords = false

    var body: some View {
        Form {
            Section {
                Toggle("好みを覚える",isOn:Binding(
                        get:{ state.enabled },
                        set:{ state.enabled = $0; state.save(item.id); refresh() }
                    ))
            } footer: {
                Text("オフにすると記録と提案を止めます。すでに採用した設定は残ります。")
            }
            // 答えたあと、どうなったかを出す(前は提案が消えるだけで、反映されたのかわからなかった)
            if let result {
                Section {
                    Label(result, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(VM.Palette.success)
                }
            }
            if !offer.fields.isEmpty {
                Section {
                    ForEach(offer.fields) { field in
                        Toggle(offer.label(field),isOn:Binding(
                                get:{ selection.contains(field) },
                                set:{ if $0 { selection.insert(field) } else { selection.remove(field) } }
                            ))
                    }
                    Button("次から反映する") { decide(true) }
                        .buttonStyle(VMPrimaryButtonStyle())
                        .disabled(selection.isEmpty)
                    Button("今は変更しない") { decide(false) }
                    Button("選んだ項目はもう提案しない", role: .destructive) { decide(false, stop: true) }
                        .disabled(selection.isEmpty)
                } header: {
                    Text("最近の手直しからの提案")
                } footer: {
                    Text("「今は変更しない」は、新しい動画がいくつかたまったら、また提案します。「もう提案しない」にした項目は、下の「停止した提案を再開」で戻せます。")
                }
            } else if state.enabled && result == nil {
                Text("同じ手直しが3つ以上のプロジェクトで続いたら、ここで提案します。")
            }
            if state.pauses?.values.contains(where: { $0.stopped || ($0.until ?? .distantPast) > Date() }) == true {
                Section("一部の提案を停止中") {
                    Text("採用後に同じ項目を2つのプロジェクトで続けて直すと、その項目の自動反映も解除します。")
                    Button("停止した提案を再開") {
                        state.pauses = nil
                        state.seen = []
                        state.save(item.id)
                        refresh()
                    }
                }
            }
            Section("採用した設定") {
                if state.accepted.fields.isEmpty {
                    Text("まだありません。同じ手直しが続くと、ここに増えていきます。")
                        .foregroundStyle(.secondary)
                }
                ForEach(state.accepted.fields) { field in
                    Text(state.accepted.label(field))
                }
                // 消すものがあるときだけ出す(はじめて開いたとき、消すボタンしかない画面に見えないように)
                if canReset {
                    Button("この型の好みを初期化",role:.destructive) { confirmReset = true }
                }
            }
        }
        .vmListBackground()
            .navigationTitle("私の編集の好み")
            .onAppear { refresh() }
            .confirmationDialog("採用した設定とこの型の記録を消しますか？",isPresented:$confirmReset,titleVisibility:.visible) {
            Button("初期化",role:.destructive) {
                let enabled = state.enabled
                VideoPatternHistory.remove(patternID:item.id, keepTerms: true)
                PatternChoice(enabled:enabled).save(item.id)
                result = nil
                refresh()
            }
        }
    }

    /// 初期化で消すもの(採用した設定・手直しの記録・停止した提案)があるか
    private var canReset: Bool {
        !state.accepted.fields.isEmpty || hasRecords || state.pauses != nil
    }

    private func refresh() {
        state = PatternChoice.read(item.id)
        let records = VideoPatternHistory.records(for:item.id)
        hasRecords = !records.isEmpty
        offer = state.suggestion(records)
        selection = Set(offer.fields)
    }

    private func decide(_ accept:Bool, decline: Bool = false, stop: Bool = false) {
        if accept || decline || stop {
            state.feedback(selection, accept: accept, stop: stop)
        }
        if accept { state.accepted.accept(offer,fields:selection) }
        Analytics.shared.track(accept ? "preference_accept" : "preference_reject")
        // 「今は変更しない」だけ、全部の提案を新しい動画がたまるまで休ませる。
        // 採用・停止は選んだ項目だけに効く(採用済みと停止中は提案から外れるので、選ばなかった提案は残る)
        if !accept && !stop {
            state.seen = VideoPatternHistory.records(for:item.id).prefix(5).map(\.projectID)
        }
        state.save(item.id)
        if accept {
            result = String(localized: "次からこの型に反映します。")
        } else if stop {
            result = String(localized: "選んだ項目はもう提案しません。")
        } else {
            result = String(localized: "今回は変更しません。新しい動画がいくつかたまったら、また提案します。")
        }
        refresh()
    }
}
