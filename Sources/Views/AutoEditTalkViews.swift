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

    @State private var answer = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    greeting
                    if talk.phase == .request {
                        requestCard
                    } else {
                        conversation
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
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
                    } else if talk.phase == .asking && notice != nil && old.isReading {
                        proxy.scrollTo("requestNote", anchor: .top)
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
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    // MARK: 会話

    @ViewBuilder
    private var greeting: some View {
        if !talk.isFollowUp {
            appBubble(String(localized: "どんな動画にしますか? ひとことで大丈夫です。足りないことは、こちらから聞きます。"))
            if hasReport, talk.phase == .choosingMethod || (talk.phase == .request && !aiAvailable) {
                Button(action: onReport) {
                    Label("前の仕上がりを見る・直す", systemImage: "arrow.uturn.backward.circle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var requestCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(example, text: $request, axis: .vertical)
                .lineLimit(3...8)
                .focused($isTyping)
                .foregroundStyle(.white)
                .padding(12)
                .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous)
                        .strokeBorder(Color.white.opacity(isTyping ? 0.35 : 0.1), lineWidth: 1)
                )
                .accessibilityLabel(Text("どんな動画にしたいか"))
            if request.isEmpty {
                Button {
                    request = example
                } label: {
                    Label("この例を使う", systemImage: "text.insert")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
            caption(String(localized: "何も書かずに進めます。次の画面で希望を選べます。"))
            if aiAvailable {
                caption(String(localized: "無料で作れます。依頼を読んだあと、ポイントを使う編集も選べます。"))
            }
        }
    }

    private var methodSelection: some View {
        VStack(alignment: .leading, spacing: 14) {
            appBubble(talk.understandingText).id("methods")

            Text("作り方を選んでください")
                .font(.headline)
                .foregroundStyle(.white)

            freeMethod

            if aiAvailable {
                paidMethod
            } else if let notice {
                Text(notice).font(.subheadline).foregroundStyle(.orange)
            }

            Button("依頼を書き直す", action: onBack)
                .buttonStyle(.bordered)
        }
    }

    private var freeMethod: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("かんたん自動・無料")
                .font(.headline)
                .foregroundStyle(.white)

            caption(String(localized: "長さやテンポを調整し、映像の見どころを選びます。"))

            if !talk.understood.isEmpty {
                Text(talk.understood.joined(separator: "・"))
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }

            caption(String(localized: "話の意味や特定の出来事を自動で見分けることはできません。残したい場面は自分で選べます。"))

            Button {
                onMethod(false)
            } label: {
                Text("無料で進む")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 46)
            }
                .buttonStyle(BrandProminentButtonStyle())
                .disabled(!canBuild)
        }
            .padding(14)
            .background(
            BrandStyle.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var paidMethod: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AI が中身を見る・ポイント")
                .font(.headline)
                .foregroundStyle(.white)

            caption(String(localized: "長さやテンポに加え、映像や字幕から話の流れや出来事を読み取って編集します。"))

            if canSendVideo {
                Picker("AI に見せるもの", selection: $sourceChoice) {
                    Text("動画").tag(AICutSource.video.rawValue)
                    Text("静止画で見せる").tag(AICutSource.stills.rawValue)
                }
                    .pickerStyle(.segmented)
            } else {
                caption(String(localized: "静止画で見せます"))
            }

            Text(combinedPrice)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)

            if askCost > 0 {
                caption(String(localized: "質問の作成に最大 \(askCost)pt を含みます。質問がなければ質問分は使いません。"))

                caption(String(localized: "依頼と場面の情報、話している言葉の一部をAIに送ります。質問を飛ばしても、作成済みの質問のポイントは使います。"))
            } else if !talk.isFollowUp {
                caption(String(localized: "同じ依頼の質問を再利用します。質問に追加のポイントは使いません。"))
            }

            if let balance = AccountService.shared.points {
                if balance < totalLimit {
                    Text("ポイントが \(totalLimit - balance)pt 足りません（残高 \(balance)pt・必要 \(totalLimit)pt）")
                        .foregroundStyle(.orange)
                } else {
                    caption(String(localized: "残高 \(balance)pt"))
                }
            } else {
                caption(String(localized: "AIで進む前に残高を確認します"))
            }
            HStack {
                Button("ポイントを増やす") { showsPoints = true }
                Button("残高を更新") {
                    Task { await AccountService.shared.refresh() }
                }
                    .disabled(AccountService.shared.isRefreshing)
            }
                .buttonStyle(.bordered)
                .sheet(isPresented: $showsPoints) { AccountPointsSheet() }

            if let methodWarning {
                Text(methodWarning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let notice, !checkingBalance {
                Text(notice).font(.subheadline).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                onMethod(true)
            } label: {
                HStack {
                    if checkingBalance {
                        ProgressView()
                        Text("ポイント残高を確認しています")
                    } else {
                        Text("ポイントを確認してAIで進む")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 46)
            }
                .buttonStyle(.borderedProminent)
                    .disabled(!canBuild || methodWarning != nil || AccountService.shared.isRefreshing
                        || (AccountService.shared.points.map { $0 < totalLimit } ?? false))
        }
            .padding(14)
            .background(
            BrandStyle.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var summaryActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onKeeps) {
                Label("必ず残す場面を選ぶ", systemImage: "pin")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
            }
                .buttonStyle(.bordered)

            Button(action: onSponsor) {
                Label("案件の約束を確認", systemImage: "checklist")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
            }
                .buttonStyle(.bordered)

            if aiAvailable {
                Button("作り方を選び直す", action: onBack)
                    .font(.subheadline)
                    .buttonStyle(.bordered)
            }

            if talk.isFollowUp {
                Text(AutoEditTalk.rebuildNotice(protecting: protecting))
                    .font(.caption)
                    .foregroundStyle(.orange)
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
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(talk.isReading ? String(localized: "書いた内容を読み取っています…")
                                    : String(localized: "動画に合わせた質問を考えています…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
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
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Text(verbatim: SponsorCheck.clock(scene.start))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(6)
                }
        }
    }

    private func choices(_ question: AutoEditTalk.Question) -> some View {
        VStack(spacing: 8) {
            ForEach(question.choices) { choice in
                Button {
                    isTyping = false
                    answer = ""
                    UISelectionFeedbackGenerator().selectionChanged()
                    onChoose(choice)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            if !choice.detail.isEmpty { caption(choice.detail) }
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            appBubble(talk.isFollowUp ? String(localized: "こう作り直します。合っていますか?") : String(localized: "こう作ります。合っていますか?"))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: 12) {
                        Text(row.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .leading)
                        Text(row.value)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let notice {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
            HStack(spacing: 10) {
                Button(action: onRedo) {
                    Label(talk.isFollowUp || talk.questions.isEmpty ? String(localized: "書き直す") : String(localized: "答え直す"),
                          systemImage: "arrow.counterclockwise")
                }
                Button(action: onSettings) {
                    Label("こだわり設定", systemImage: "slider.horizontal.3")
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            summaryActions
            if let disclosure { caption(disclosure) }
        }
    }

    // MARK: 下のボタン

    private var bottomBar: some View {
        VStack(spacing: 8) {
            switch talk.phase {
            case .reading, .choosingMethod:
            EmptyView()
            case .request:
                Button {
                    isTyping = false
                    onStart()
                } label: {
                    Text(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? String(localized: "おまかせで進む") : String(localized: "これでお願いする"))
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(BrandProminentButtonStyle())
                .disabled(!canBuild)
            case .asking:
            if talk.current?.id != AutoEditTalk.purposeID
                && talk.current?.id != AutoEditTalk.keepID {
                HStack(spacing: 8) {
                    TextField("ほかの答えを書く", text: $answer)
                        .focused($isTyping)
                        .submitLabel(.send)
                        .onSubmit(sendAnswer)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(BrandStyle.surface, in: Capsule())
                    Button(action: sendAnswer) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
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
                            .font(.headline)
                        Text(price)
                            .font(.caption)
                            .opacity(0.85)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                }
                .buttonStyle(BrandProminentButtonStyle())
                .disabled(!canBuild)
                Text("できあがりは「元に戻す」でいつでも戻せます")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private var skipRow: some View {
        HStack {
            Button(action: onBack) {
                Label("ひとつ戻る", systemImage: "chevron.left").frame(minHeight: 44)
            }
            Spacer()
            Button(action: onSkip) { Text("あとはおまかせ").frame(minHeight: 44) }
        }
        .font(.subheadline.weight(.semibold))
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
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(BrandStyle.gradient, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .font(.body)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(BrandStyle.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Spacer(minLength: 20)
        }
    }

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(.body)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
