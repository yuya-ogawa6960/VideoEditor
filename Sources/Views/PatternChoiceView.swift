import SwiftUI

struct PatternChoiceView: View {
    let item: VideoPattern
    @State private var state = PatternChoice()
    @State private var offer = PatternPreferences()
    @State private var selection = Set<PatternPreferences.Field>()
    @State private var confirmReset = false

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
            if !offer.fields.isEmpty {
                Section("最近の手直しからの提案") {
                    ForEach(offer.fields) { field in
                        Toggle(offer.label(field),isOn:Binding(
                                get:{ selection.contains(field) },
                                set:{ if $0 { selection.insert(field) } else { selection.remove(field) } }
                            ))
                    }
                    Button("次から反映する") { decide(true) }.disabled(selection.isEmpty)
                    Button("今は変更しない") { decide(false) }
                    Button("選んだ提案を見送る") { decide(false, decline: true) }.disabled(selection.isEmpty)
                    Button("選んだ項目の提案を停止") { decide(false, stop: true) }.disabled(selection.isEmpty)
                }
            } else if state.enabled {
                Text("同じ手直しが3作品以上で続いたら、ここで提案します。")
            }
            if state.pauses?.values.contains(where: { $0.stopped || ($0.until ?? .distantPast) > Date() }) == true {
                Section("一部の提案を停止中") {
                    Text("採用後に同じ項目を2作品続けて直すと、その項目の自動反映も解除します。")
                    Button("停止した提案を再開") {
                        state.pauses = nil
                        state.seen = []
                        state.save(item.id)
                        refresh()
                    }
                }
            }
            Section("採用した設定") {
                ForEach(state.accepted.fields) { field in
                    Text(state.accepted.label(field))
                }
                Button("この型の好みを初期化",role:.destructive) { confirmReset = true }
            }
        }
            .navigationTitle("私の編集の好み")
            .onAppear { refresh() }
            .confirmationDialog("採用した設定とこの型の記録を消しますか？",isPresented:$confirmReset,titleVisibility:.visible) {
            Button("初期化",role:.destructive) {
                let enabled = state.enabled
                VideoPatternHistory.remove(patternID:item.id)
                PatternChoice(enabled:enabled).save(item.id)
                refresh()
            }
        }
    }

    private func refresh() {
        state = PatternChoice.read(item.id)
        offer = state.suggestion(VideoPatternHistory.records(for:item.id))
        selection = Set(offer.fields)
    }

    private func decide(_ accept:Bool, decline: Bool = false, stop: Bool = false) {
        if accept || decline || stop {
            state.feedback(selection, accept: accept, stop: stop)
        }
        if accept { state.accepted.accept(offer,fields:selection) }
        Analytics.shared.track(accept ? "preference_accept" : "preference_reject")
        state.seen = VideoPatternHistory.records(for:item.id).prefix(5).map(\.projectID)
        state.save(item.id)
        refresh()
    }
}
