import SwiftUI

// =====================================================================
// おまかせ編集の会話の画面(中身は AutoEditTalk。作る処理は AutoEditSheetView)
//   依頼を書く → 質問に選んで答える → 「こう作ります」を確かめる → 作る
// =====================================================================

/// まとめの 1 行
struct AutoEditTalkRow: Identifiable, Equatable {
    var title: String
    var value: String
    var id: String { title }
}

struct AutoEditTalkView: View {
    let talk: AutoEditTalk
    @Binding var request: String
    let usesAI: Bool
    let aiAvailable: Bool
    let askCost: Int
    let combinedPrice: String
    let totalLimit: Int
    let canSendVideo: Bool
    @Binding var sourceChoice: String
    @State private var showsPoints = false
    let methodWarning: String?
    let example: String
    let clips: [Clip]
    /// まとめに並べる行と、その下の一言(読み取れなかったことなど)
    let rows: [AutoEditTalkRow]
    let notice: String?
    /// AI に送るものの説明(AI が中身を見るときだけ)
    let disclosure: String?
    /// 「これで作る」の下に出すポイント
    let price: String
    let canBuild: Bool
    let hasReport: Bool
    let protecting: Bool
    let checkingBalance: Bool

    let onStart: () -> Void
    let onChoose: (AutoEditTalk.Choice) -> Void
    let onMethod: (Bool) -> Void
    let onKeeps: () -> Void
    let onSponsor: () -> Void
    let onAnswer: (String) -> Void
    let onBack: () -> Void
    let onSkip: () -> Void
    let onRedo: () -> Void
    let onSettings: () -> Void
    let onReport: () -> Void
    let onBuild: () -> Void
    var suggestion: EditProposalCard? = nil
    /// 「流行りの作り方」(最初の画面だけ)
    var trends: TrendStylePicker? = nil

    @State private var answer = ""
    /// 作り方のカードを押して説明を開いた回数(書きかけを戻しただけでは、画面を動かさない)
    @State private var trendOpenings = 0
    @FocusState private var isTyping: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: VM.Space.l) {
                    greeting
                    if talk.phase == .request {
                        requestCard
                    } else {
                        conversation
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: talk) { old, new in
                if old.current?.id != new.current?.id || old.phase != new.phase {
                    answer = ""
                    isTyping = false
                }
                withAnimation(.easeOut(duration: 0.25)) {
                    if talk.phase == .choosingMethod {
                        proxy.scrollTo("methods", anchor: .top)
                    } else if talk.phase == .asking && notice != nil && (old.isReading || old.isThinking) {
                        proxy.scrollTo("requestNote", anchor: .top)
                    } else if talk.phase == .summary && suggestion != nil {
                        proxy.scrollTo("proposal", anchor: .top)
                    } else {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            .onChange(of: notice) { _, value in
                if value != nil && talk.phase == .choosingMethod && aiAvailable {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: trendOpenings) { _, _ in
                // 選んだら、すぐ下に出る説明と「最初に出す文字」まで見せる(置き場所が決まってから動かす)
                isTyping = false
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .sheet(isPresented: $showsPoints) { AccountPointsSheet() }
        .tint(VM.Palette.accent)
    }

    // MARK: 会話

    @ViewBuilder
    private var greeting: some View {
        if !talk.isFollowUp {
            appBubble(String(localized: "どんな動画にしたいですか？"))
            if hasReport, talk.phase == .choosingMethod || (talk.phase == .request && !aiAvailable) {
                Button(action: onReport) {
                    Label("前の仕上がりを見る・直す", systemImage: "arrow.uturn.backward.circle")
                        .font(VM.Font.caption.weight(.semibold))
                }
                .buttonStyle(VMSecondaryButtonStyle())
            }
        }
    }

    private var requestCard: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            TextField(example, text: $request, axis: .vertical)
                .lineLimit(3...8)
                .focused($isTyping)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .padding(VM.Space.l)
                .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                        .strokeBorder(isTyping ? VM.Palette.accent : VM.Palette.hairline, lineWidth: 1)
                )
                .accessibilityLabel(Text("どんな動画にしたいか"))
            if request.isEmpty {
                Button {
                    request = example
                } label: {
                    Label("この例を使う", systemImage: "text.insert")
                        .font(VM.Font.caption.weight(.semibold))
                        .foregroundStyle(VM.Palette.accent)
                        .padding(.horizontal, VM.Space.m)
                        .padding(.vertical, VM.Space.s)
                        .background(VM.Palette.accentSoft, in: Capsule())
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
            caption(aiAvailable
                    ? String(localized: "「ラーメンを食べるところ」のような、ひとことで大丈夫です。空欄でも進めます。")
                    : String(localized: "空欄でも進めます。長さや残したい場面はあとで選べます。"))
            if aiAvailable {
                caption(String(localized: "次に、無料で作るかポイントを使うかを選びます。"))
            }
            if let trends { trendSection(trends) }
        }
    }

    private func trendSection(_ picker: TrendStylePicker) -> some View {
        var section = picker
        section.onOpen = { trendOpenings += 1 }
        return section.padding(.top, VM.Space.s)
    }

    private var methodSelection: some View {
        VStack(alignment: .leading, spacing: VM.Space.l) {
            appBubble(talk.understandingText).id("methods")

            Text("作り方を選ぶ")
                .font(VM.Font.title)
                .foregroundStyle(VM.Palette.textPrimary)

            freeMethod

            if aiAvailable {
                paidMethod
            } else if let notice {
                Text(notice).font(VM.Font.body).foregroundStyle(VM.Palette.warning)
            }

            Button("依頼を書き直す", action: onBack)
                .buttonStyle(VMSecondaryButtonStyle())
        }
    }

    private var freeMethod: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            Text("かんたん自動・無料")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)

            caption(String(localized: "長さやテンポを調整し、映像の見どころを選びます。"))

            if !talk.understood.isEmpty {
                Text(talk.understood.joined(separator: "・"))
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            caption(String(localized: "話の内容は判別しません。残したい場面は自分で選べます。"))

            Button {
                onMethod(false)
            } label: {
                Text("無料で進む")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            .disabled(!canBuild)
        }
        .vmCard()
    }

    private var paidMethod: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            Text("中身を見て編集（ポイント）")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.robot)

            if talk.isFollowUp {
                caption(String(localized: "映像や字幕から話の流れを読み取り、残す場面を選びます。"))
            } else {
                caption(String(localized: "作る前に、編集の提案(指示文・おすすめの設定・残す場面の候補)を見て直せます。"))
                caption(String(localized: "下で選ぶ動画や写真は「これで作る」を押してから送ります。"))
            }

            if canSendVideo {
                Picker("送る素材", selection: $sourceChoice) {
                    Text("動画").tag(AICutSource.video.rawValue)
                    Text("写真（ポイント少なめ）").tag(AICutSource.stills.rawValue)
                }
                    .pickerStyle(.segmented)
            } else {
                caption(String(localized: "動画の代わりに、場面ごとの写真を送ります。"))
            }

            Text(combinedPrice)
                .font(VM.Font.heading.monospacedDigit())
                .foregroundStyle(VM.Palette.textPrimary)

            if askCost > 0 {
                caption(String(localized: "質問の作成分（最大\(askCost)ポイント）を含みます。質問がなければ、この分はかかりません。"))

                caption(String(localized: "依頼と場面情報、既存の字幕の一部をAIに送ります。質問ができたあとは、回答を飛ばしても質問分のポイントがかかります。"))
            } else if !talk.isFollowUp {
                caption(String(localized: "前の回答を使います。質問分の追加ポイントはかかりません。"))
            }

            if let balance = AccountService.shared.points {
                if balance < totalLimit {
                    Text("あと\(totalLimit - balance)ポイント必要です（残高\(balance)ポイント）。無料でも進めます。")
                        .font(VM.Font.caption.weight(.semibold))
                        .foregroundStyle(VM.Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    caption(String(localized: "残高 \(balance)ポイント"))
                }
            } else {
                caption(String(localized: "次にポイント残高を確認します。"))
            }
            HStack {
                Button("ポイントを増やす") { showsPoints = true }
                Button("残高を更新") {
                    Task { await AccountService.shared.refresh() }
                }
                    .disabled(AccountService.shared.isRefreshing)
            }
                .font(VM.Font.caption.weight(.semibold))
                .buttonStyle(.bordered)

            if let methodWarning {
                Text(methodWarning)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let notice, !checkingBalance {
                Text(notice).font(VM.Font.body).foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                onMethod(true)
            } label: {
                HStack {
                    if checkingBalance {
                        ProgressView().tint(VM.Palette.robot)
                        Text("ポイント残高を確認しています")
                    } else {
                        Text(askCost > 0 ? String(localized: "編集の提案を見る(最大 \(askCost)ポイント)")
                            : talk.isFollowUp ? String(localized: "編集内容を確認する") : String(localized: "編集の提案をもう一度見る"))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
            .disabled(!canBuild || methodWarning != nil || AccountService.shared.isRefreshing
                || (AccountService.shared.points.map { $0 < totalLimit } ?? false))
        }
        .vmCard()
    }

    private var summaryActions: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Button(action: onKeeps) {
                Label("必ず残す場面を選ぶ", systemImage: "pin")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))

            Button(action: onSponsor) {
                Label("案件の約束を確認", systemImage: "checklist")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))

            if aiAvailable {
                Button("作り方を選び直す", action: onBack)
                    .font(VM.Font.caption.weight(.semibold))
                    .buttonStyle(.borderless).frame(minHeight: 44)
            }

            if talk.isFollowUp {
                Text(AutoEditTalk.rebuildNotice(protecting: protecting))
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var conversation: some View {
        userBubble(talk.request.isEmpty ? String(localized: "おまかせで作って") : talk.request)
        ForEach(Array(talk.answers.enumerated()), id: \.offset) { _, item in
            questionBubble(item.question)
            userBubble(item.text)
        }
        if let notice, talk.phase != .summary, talk.phase != .choosingMethod {
            caption(notice).id("requestNote")
            if usesAI { pointsLink }
        }
        switch talk.phase {
            case .request:
            EmptyView()
            case .choosingMethod:
            methodSelection
            case .asking:
            if let question = talk.current {
                questionBubble(question)
                choices(question)
            }
        case .reading, .thinking:
            HStack(spacing: VM.Space.s) {
                ProgressView().controlSize(.small).tint(VM.Palette.robot)
                Text(talk.isThinking ? String(localized: "編集の提案を考えています…")
                     : String(localized: "書いた内容を読み取っています…"))
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.robot)
            }
            .padding(.vertical, VM.Space.s)
        case .summary:
            summary
        }
    }

    @ViewBuilder
    private func questionBubble(_ question: AutoEditTalk.Question) -> some View {
        appBubble(question.text)
        if let scene = question.scene {
            SceneThumbnail(clip: clips.first { $0.id == scene.clipID }, time: (scene.start + scene.end) / 2)
                .frame(width: 168, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Text(verbatim: SponsorCheck.clock(scene.start))
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(VM.Palette.preview.opacity(0.78), in: Capsule())
                        .vmOnVideo()
                        .padding(6)
                }
        }
    }

    private func choices(_ question: AutoEditTalk.Question) -> some View {
        VStack(spacing: VM.Space.s) {
            ForEach(question.choices) { choice in
                Button {
                    isTyping = false
                    answer = ""
                    UISelectionFeedbackGenerator().selectionChanged()
                    onChoose(choice)
                } label: {
                    HStack(spacing: VM.Space.s) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.label)
                                .font(VM.Font.heading)
                                .foregroundStyle(VM.Palette.textPrimary)
                            if !choice.detail.isEmpty { caption(choice.detail) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.accent)
                    }
                    .padding(.horizontal, VM.Space.l)
                    .padding(.vertical, VM.Space.s)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous)
                        .strokeBorder(VM.Palette.hairline))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            appBubble(talk.isFollowUp ? String(localized: "作り直す内容を確認してください。")
                      : suggestion != nil ? String(localized: "こんな編集はどうですか？ 直したい所だけ変えて、「これで作る」を押してください。")
                      : String(localized: "編集内容を確認してください。"))
            if let suggestion {
                suggestion.id("proposal")
            }
            VStack(alignment: .leading, spacing: VM.Space.s) {
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: VM.Space.m) {
                        Text(row.title)
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .frame(width: 84, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(row.value)
                            .font(VM.Font.body)
                            .foregroundStyle(VM.Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let notice {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .vmCard()
            HStack(spacing: VM.Space.s) {
                Button(action: onRedo) {
                    Label(talk.isFollowUp || talk.questions.isEmpty ? String(localized: "書き直す") : String(localized: "答え直す"),
                          systemImage: "arrow.counterclockwise")
                }
                Button(action: onSettings) {
                    Label("こだわり設定", systemImage: "slider.horizontal.3")
                }
            }
            .font(VM.Font.caption.weight(.semibold))
            .buttonStyle(.bordered)
            summaryActions
            if let disclosure { caption(disclosure) }
            if usesAI { pointsLink }
        }
    }

    private var pointsLink: some View {
        Button {
            showsPoints = true
        } label: {
            if let balance = AccountService.shared.points {
                Text("残高\(balance)ポイント・ポイントを増やす")
            } else {
                Text("ポイントを確認")
            }
        }
        .buttonStyle(.bordered)
        .font(VM.Font.caption.weight(.semibold))
    }

    // MARK: 下のボタン

    private var bottomBar: some View {
        VStack(spacing: VM.Space.s) {
            switch talk.phase {
            case .reading, .choosingMethod:
            EmptyView()
            case .request:
                Button {
                    isTyping = false
                    onStart()
                } label: {
                    Text(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? String(localized: "おまかせで進む") : String(localized: "この内容で進む"))
                        .frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                .disabled(!canBuild)
            case .asking:
            if talk.current?.id != AutoEditTalk.purposeID
                && talk.current?.id != AutoEditTalk.keepID {
                HStack(spacing: VM.Space.s) {
                    TextField("ほかの答えを書く", text: $answer)
                        .focused($isTyping)
                        .submitLabel(.send)
                        .onSubmit(sendAnswer)
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .padding(.horizontal, VM.Space.l)
                        .frame(minHeight: 44)
                        .background(VM.Palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(isTyping ? VM.Palette.accent : VM.Palette.hairline))
                    Button(action: sendAnswer) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(VM.Font.title)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel(Text("答えを送る"))
                }
            }
            skipRow
            case .thinking:
                skipRow
            case .summary:
                Button(action: onBuild) {
                    VStack(spacing: 1) {
                        Text(talk.isFollowUp ? String(localized: "これで作り直す") : String(localized: "これで作る"))
                            .font(VM.Font.heading)
                        Text(price)
                            .font(VM.Font.time)
                            .opacity(0.88)
                    }
                    .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                .disabled(!canBuild)
                Text("編集結果は「元に戻す」で取り消せます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
        .padding(.horizontal, VM.Space.l)
        .padding(.top, VM.Space.s)
        .padding(.bottom, VM.Space.s)
        .background(VM.Palette.background)
    }

    private var skipRow: some View {
        HStack {
            Button(action: onBack) {
                Label("ひとつ戻る", systemImage: "chevron.left").frame(minHeight: 44)
            }
            Spacer()
            Button(action: onSkip) { Text("あとはおまかせ").frame(minHeight: 44) }
        }
        .font(VM.Font.caption.weight(.semibold))
        .frame(minHeight: 36)
    }

    private func sendAnswer() {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        answer = ""
        isTyping = false
        onAnswer(text)
    }

    // MARK: 部品

    private func appBubble(_ text: String) -> some View {
        HStack(alignment: .top, spacing: VM.Space.s) {
            Image(systemName: "sparkles")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.robot)
                .frame(width: VM.Space.xxl, height: VM.Space.xxl)
                .background(VM.Palette.robotSoft, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.m)
                .background(VM.Palette.surface, in: UnevenRoundedRectangle(
                    topLeadingRadius: VM.Radius.small, bottomLeadingRadius: VM.Radius.card,
                    bottomTrailingRadius: VM.Radius.card, topTrailingRadius: VM.Radius.card
                ))
            Spacer(minLength: 20)
        }
    }

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.m)
                .background(VM.Palette.accentSoft, in: UnevenRoundedRectangle(
                    topLeadingRadius: VM.Radius.card, bottomLeadingRadius: VM.Radius.card,
                    bottomTrailingRadius: VM.Radius.card, topTrailingRadius: VM.Radius.small
                ))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(VM.Font.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
