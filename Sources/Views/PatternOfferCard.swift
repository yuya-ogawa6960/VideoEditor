import SwiftUI

// MARK: - おまかせ編集の確認画面: 好みの提案
//
// 型で作るときだけ出す。最近の作品で同じ手直しが続いていたら、
// 「次から最初からそうしますか？」と 2 項目まで聞く。
// 答えたあとは、この画面ではもう聞かない。

struct PatternOfferCard: View {
    /// nil のとき(型を使わない・直しの依頼)は何も出さない
    let pattern: VideoPattern?
    /// 採用した項目(今回の設定にすぐ反映するため)
    let onAccepted: (PatternPreferences) -> Void

    @State private var loadedFor: UUID?
    @State private var suggestion = PatternPreferences()
    @State private var fields: [PatternPreferences.Field] = []
    @State private var answered: Bool?

    var body: some View {
        Group {
            if pattern != nil, let answered {
                Label(
                    answered
                        ? String(localized: "今回から反映しました。次からもこの型に使います。「私の編集の好み」でいつでも戻せます。")
                        : String(localized: "今回は変更しません。"),
                    systemImage: answered ? "checkmark.circle.fill" : "minus.circle"
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
            } else if pattern != nil, !fields.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("最近の手直しからの提案", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))

                    ForEach(fields) { field in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "・")
                            Text(suggestion.label(field))
                        }
                            .font(.subheadline)
                    }

                    Text("同じ手直しが3つ以上のプロジェクトで続いています。今回からこうしますか？")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button {
                            decide(true)
                        } label: {
                            Text("今回から反映する")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                            .buttonStyle(BrandProminentButtonStyle())

                        Button {
                            decide(false)
                        } label: {
                            Text("今は変更しない")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                            .buttonStyle(.bordered)
                    }
                        .font(.subheadline.weight(.semibold))
                }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
            }
        }
            .onAppear { load() }
            .onChange(of: pattern?.id) { _, _ in load() }
    }

    private func load() {
        guard let pattern else {
            loadedFor = nil
            fields = []
            return
        }

        // 広告のあとなどに画面が出直しても、答えたあとは読み直さない。
        guard loadedFor != pattern.id else { return }
        loadedFor = pattern.id
        answered = nil

        let choice = PatternChoice.read(pattern.id)
        suggestion = choice.suggestion(VideoPatternHistory.records(for: pattern.id))
        fields = PatternChoice.shortOffer(suggestion)

        if !fields.isEmpty {
            Analytics.shared.track("preference_offer")
        }
    }

    private func decide(_ accept: Bool) {
        guard let pattern, answered == nil else { return }

        var choice = PatternChoice.read(pattern.id)
        let taken = choice.answer(
            suggestion,
            fields: fields,
            accept: accept,
            history: VideoPatternHistory.records(for: pattern.id)
        )
        choice.save(pattern.id)

        Analytics.shared.track(accept ? "preference_accept" : "preference_reject")

        answered = accept
        if accept { onAccepted(taken) }
    }
}
