import SwiftUI

// =====================================================================
// おまかせ編集の会話の画面(中身は AutoEditChat。作る処理は AutoEditSheetView)
//   ひとつの会話だけ: 書いて送る → 作っている様子 → できあがり → 直したい所を書く
//   画面の文は短く。押せるものは、いま要るものだけを会話の最後に出す。
//   どの部品も、決まった値と act(押したこと)だけで描けるようにしてある(テストで全部の様子を描いて確かめるため)
// =====================================================================

struct AutoEditChatView: View {
    let chat: AutoEditChat
    @Binding var text: String
    /// 最初の問いかけ
    var greeting = String(localized: "どんな動画にしますか？")
    /// 保存した型で作るときの、問いかけの下のボタン(nil なら「おまかせ」などを並べる)
    var startLabel: String? = nil
    /// クリップ 1 つだけの編集か
    var forClip = false
    /// 入力欄にうすく出す例
    var hint = ""
    var picks: [AutoEditChatPick] = []
    var work: AutoEditChatWork? = nil
    var offer = AutoEditChatOffer()
    var result: AutoEditChatResult? = nil
    /// 「もう一度」でポイントを使うとき、その数
    var retryPrice: String? = nil
    /// もう引かれたポイントで、続きから作れるか
    var continues = false
    var player: PlayerController? = nil
    /// 何も書いていなくても送れるか(作り方などを選んである)
    var canSendEmpty = false
    let act: (AutoEditChatAction) -> Void

    /// 会話の見えている広さ(キーボードが出ていないとき)
    @State private var room = CGSize.zero
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isBusy: Bool { chat.stage == .reading || chat.stage == .working }
    private var isFresh: Bool { chat.stage == .start && chat.lines.isEmpty }
    private var isWriting: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// 「＋」で選んだものがあるときは、それで作るボタン 1 つだけにする
    private var startButton: String? { startLabel ?? (canSendEmpty ? String(localized: "この内容で作る") : nil) }
    /// できあがりの動画がいちばん目立ち、「書き出す」までいっしょに見える高さ
    private var movieHeight: CGFloat {
        let height = room.height > 0 ? room.height : 640
        return min(460, max(200, height * (typeSize.isAccessibilitySize ? 0.4 : 0.56)))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: VM.Space.m) {
                    if isFresh {
                        AutoEditChatGreeting(text: greeting, startLabel: startButton, forClip: forClip, isWriting: isWriting, act: act)
                    } else {
                        ForEach(chat.lines) { line in
                            AutoEditChatLine(line: line, showsFace: chat.startsTurn(line), result: result,
                                             player: player, movieHeight: movieHeight, isBusy: isBusy, act: act)
                        }
                        live
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                // 画面が広いとき(Duo を開いたとき)も、行が長くなりすぎないように
                .frame(maxWidth: AutoEditChatLayout.maxWidth)
                .frame(maxWidth: .infinity)
                .padding(VM.Space.l)
            }
            .defaultScrollAnchor(isFresh ? .center : .top, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                // キーボードが出ている間は、動画の大きさを変えない
                if new.width != room.width || new.height > room.height { room = new }
            }
            .onChange(of: chat) { old, new in
                if let last = new.lines.last, last != old.lines.last, last.speaker == .app || last.speaker == .trouble {
                    AccessibilityNotification.Announcement(last.text).post()
                }
                // 置き場所が決まってから動かす
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AutoEditChatInput(text: $text, hint: hint, picks: picks, isBusy: isBusy, hasResult: result != nil,
                              aiPrice: chat.stage == .result ? result?.aiPrice : nil, forClip: forClip,
                              canSendEmpty: canSendEmpty, invites: isFresh, act: act)
        }
        .tint(VM.Palette.accent)
    }

    /// 会話のいちばん下の、いまの様子
    @ViewBuilder
    private var live: some View {
        switch chat.stage {
        case .start:
            // 作る前まで戻したとき。もう一度、押すだけでも頼めるように
            AutoEditChatStart(label: startButton, forClip: forClip, isWriting: isWriting, act: act)
        case .result:
            EmptyView()
        case .reading:
            AutoEditChatThinking()
        case .offer:
            AutoEditChatOfferButtons(offer: offer, act: act)
        case .working:
            if let work { AutoEditChatWorking(work: work, act: act) }
            NativeAdCard()
        case .trouble(let fix, let offersFree):
            AutoEditChatTroubleButtons(fix: fix, offersFree: offersFree, freeNote: offer.freeNote, retryPrice: retryPrice,
                                       continues: continues, hasResult: result != nil, act: act)
        }
    }
}

enum AutoEditChatLayout {
    static let maxWidth: CGFloat = 560
    static let face: CGFloat = 32
    /// 吹き出しの左端(顔の右)
    static let indent: CGFloat = face + VM.Space.s
}

// MARK: - 最初の問いかけ

struct AutoEditChatGreeting: View {
    let text: String
    let startLabel: String?
    let forClip: Bool
    let isWriting: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        VStack(spacing: VM.Space.xl) {
            FloatingRobot(name: "robot_hero_listening", height: 150)
                .accessibilityHidden(true)
            question
                .font(VM.Font.largeTitle)
                .foregroundStyle(VM.Palette.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityAddTraits(.isHeader)
            AutoEditChatStart(label: startLabel, forClip: forClip, isWriting: isWriting, act: act)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, VM.Space.l)
    }

    /// 1 行に入らなければ、言葉の切れ目で 2 行にする(「どんな動画にしま」「すか？」とは切らない)
    private var question: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).lineLimit(1)
            if let lines = AutoEditChat.twoLines(text) { Text(lines).lineLimit(2) }
            Text(text)
        }
    }
}

/// 押すだけで作り始めるボタン(保存した型で作るとき・「＋」で選んであるときは 1 つだけ)
struct AutoEditChatStart: View {
    let label: String?
    let forClip: Bool
    /// 何か書いてあるか。書いてあれば出さない(送るボタンと迷わないように)。画面が動かないように、場所は取っておく
    let isWriting: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        Group {
            if let label {
                Button { act(.send("")) } label: {
                    Text(label).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            } else {
                AutoEditChatSuggestions(forClip: forClip, act: act)
            }
        }
        .opacity(isWriting ? 0 : 1)
        .disabled(isWriting)
        .accessibilityHidden(isWriting)
        .animation(.easeOut(duration: 0.15), value: isWriting)
    }
}

/// 押すだけの頼み
struct AutoEditChatSuggestions: View {
    let forClip: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        VStack(spacing: VM.Space.m) {
            Button { act(.suggest(.automatic)) } label: {
                Text(AutoEditChatSuggestion.automatic.label).frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            HStack(spacing: VM.Space.s) {
                ForEach(AutoEditChatSuggestion.chips(forClip: forClip)) { suggestion in
                    AutoEditChatChip(title: suggestion.label, fills: true) { act(.suggest(suggestion)) }
                }
            }
        }
    }
}

// MARK: - 会話の 1 つずつ

struct AutoEditChatLine: View {
    let line: AutoEditChat.Line
    /// ロボットの顔を付けるか(続けて話すときは、最初の 1 つだけ)
    let showsFace: Bool
    let result: AutoEditChatResult?
    let player: PlayerController?
    let movieHeight: CGFloat
    let isBusy: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        switch line.speaker {
        case .user:
            userBubble
        case .app, .trouble:
            AutoEditChatBubble(showsFace: showsFace) { words }
        case .result:
            if let result {
                AutoEditChatResultCard(result: result, player: player, movieHeight: movieHeight, act: act)
                    .disabled(isBusy)
                    .opacity(isBusy ? 0.6 : 1)
            }
        }
    }

    private var words: some View {
        HStack(alignment: .firstTextBaseline, spacing: VM.Space.s) {
            if line.speaker == .trouble {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(VM.Palette.warning)
                    .accessibilityHidden(true)
            }
            Text(line.text)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(VM.Font.body)
    }

    private var userBubble: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            Text(line.text)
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
}

/// アプリの吹き出し(左にロボットの顔)
struct AutoEditChatBubble<Content: View>: View {
    var showsFace = true
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: VM.Space.s) {
            AutoEditChatFace()
                .opacity(showsFace ? 1 : 0)
                .accessibilityHidden(true)
            content
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.m)
                .background(VM.Palette.surface, in: UnevenRoundedRectangle(
                    topLeadingRadius: VM.Radius.small, bottomLeadingRadius: VM.Radius.card,
                    bottomTrailingRadius: VM.Radius.card, topTrailingRadius: VM.Radius.card
                ))
            Spacer(minLength: 0)
        }
    }
}

struct AutoEditChatFace: View {
    var body: some View {
        // 全身の絵の、上半分(頭)だけを丸く切り取る
        Image("robot_hero_film")
            .resizable()
            .scaledToFill()
            .frame(width: AutoEditChatLayout.face - 6, height: AutoEditChatLayout.face - 6, alignment: .top)
            .clipped()
            .frame(width: AutoEditChatLayout.face, height: AutoEditChatLayout.face)
            .background(VM.Palette.robotSoft)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(VM.Palette.hairline))
    }
}

/// 書いた文を読んでいる間
struct AutoEditChatThinking: View {
    var body: some View {
        AutoEditChatBubble {
            Image(systemName: "ellipsis")
                .font(VM.Font.title)
                .foregroundStyle(VM.Palette.robot)
                .symbolEffect(.variableColor.iterative)
                .accessibilityLabel(Text("書いた内容を読み取っています…"))
        }
    }
}

struct AutoEditChatWorking: View {
    let work: AutoEditChatWork
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        AutoEditChatBubble {
            VStack(alignment: .leading, spacing: VM.Space.s) {
                RobotWorkshop(clip: .chat)
                HStack(spacing: VM.Space.s) {
                    if work.fraction == nil {
                        ProgressView().controlSize(.small).tint(VM.Palette.robot)
                    }
                    Text(work.text)
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ProgressView(value: work.fraction ?? 0)
                    .tint(VM.Palette.robot)
                    // 進み具合が分からない間も場所は取っておく(吹き出しの高さが動かないように)
                    .opacity(work.fraction == nil ? 0 : 1)
                    .accessibilityHidden(work.fraction == nil)
                if work.canStop {
                    Button { act(.stop) } label: {
                        Text("キャンセル")
                            .font(VM.Font.caption.weight(.semibold))
                            .foregroundStyle(VM.Palette.textSecondary)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - 選ぶボタン

/// 「AI で作る 130ポイント」と「無料で作る」
struct AutoEditChatOfferButtons: View {
    let offer: AutoEditChatOffer
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            if let price = offer.price {
                Button { act(.makeWithAI) } label: {
                    AutoEditChatPriceLabel(title: String(localized: "AIで作る"), price: price)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                if let note = offer.note {
                    Text(note)
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if offer.canMakeFree {
                    AutoEditChatFreeButton(note: offer.freeNote, act: act)
                } else {
                    AutoEditChatForget(act: act)
                }
            } else {
                Button { act(.makeFree) } label: {
                    Text("このまま作る").frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                if offer.canPickKeeps {
                    Button { act(.pickKeeps) } label: {
                        Text("残す場面を選ぶ").frame(maxWidth: .infinity, minHeight: 26)
                    }
                    .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
                }
                if offer.canForget { AutoEditChatForget(act: act) }
            }
        }
        .padding(.leading, AutoEditChatLayout.indent)
    }
}

/// 「無料で作る」と、その下の「「笑っている所」は入りません。」
struct AutoEditChatFreeButton: View {
    let note: String?
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        Button { act(.makeFree) } label: {
            Text("無料で作る").frame(maxWidth: .infinity, minHeight: 26)
        }
        .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
        if let note {
            Text(note)
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 頼むのをやめて、いまのできあがりに戻るボタン
struct AutoEditChatForget: View {
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        Button { act(.forget) } label: {
            Text("キャンセル").frame(maxWidth: .infinity, minHeight: 26)
        }
        .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
    }
}

/// うまくいかなかったあとのボタン
struct AutoEditChatTroubleButtons: View {
    let fix: AutoEditChat.Fix
    let offersFree: Bool
    var freeNote: String? = nil
    let retryPrice: String?
    let continues: Bool
    let hasResult: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            switch fix {
            case .points:
                Button { act(.addPoints) } label: {
                    Text("ポイントを増やす").frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            case .signIn:
                Button { act(.addPoints) } label: {
                    Text("サインインする").frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            case .retry:
                Button { act(.retry) } label: {
                    AutoEditChatPriceLabel(title: continues ? String(localized: "続きを作る") : String(localized: "もう一度"), price: retryPrice)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            case .none:
                EmptyView()
            }
            // 引かれたポイントの続きがあるときは、続きを捨てる作り方をすすめない
            if offersFree, !continues {
                AutoEditChatFreeButton(note: freeNote, act: act)
            } else if hasResult || continues {
                AutoEditChatForget(act: act)
            }
        }
        .padding(.leading, AutoEditChatLayout.indent)
    }
}

/// ボタンの中の「AI で作る  130ポイント」
struct AutoEditChatPriceLabel: View {
    let title: String
    let price: String?

    var body: some View {
        // 使うポイントは、文字を大きくしていても切れないようにする(1 行に入らなければ 2 段にする)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VM.Space.s) { words }
            VStack(spacing: 0) { words }
                .minimumScaleFactor(0.6)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 26)
    }

    @ViewBuilder
    private var words: some View {
        Text(title)
        if let price {
            Text(price)
                .font(VM.Font.time.weight(.semibold))
                .opacity(0.9)
        }
    }
}

/// 会話の中の小さなボタン(「もう少し短く」など)
struct AutoEditChatChip: View {
    let title: String
    var symbol: String? = nil
    /// 横に並べた幅いっぱいに広げるか
    var fills = false
    let action: () -> Void

    var body: some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).imageScale(.small) }
                // 文字を大きくしていて 1 行に入らなければ、折り返す(使うポイントが切れないように)
                Text(title)
                    .lineLimit(fills ? 1 : 2)
                    .minimumScaleFactor(fills ? 0.7 : 1)
                    .multilineTextAlignment(.leading)
            }
            .font(VM.Font.caption.weight(.semibold))
            .foregroundStyle(VM.Palette.textPrimary)
            .padding(.horizontal, fills ? VM.Space.s : 14)
            // 文字を大きくしたときも、ふちにくっつかないように
            .padding(.vertical, 6)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
            .background(VM.Palette.surfaceRaised, in: VM.pill)
            .overlay(VM.pill.strokeBorder(VM.Palette.hairline))
            // 見た目はそのままで、押せる範囲だけ上下に広げる(44pt)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .padding(.vertical, -4)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - できあがり

/// できあがりの動画がいちばん目立つように、まん中に大きく置く。文字とボタンは、動画の下に少しだけ
struct AutoEditChatResultCard: View {
    let result: AutoEditChatResult
    let player: PlayerController?
    /// 動画の高さの上限
    let movieHeight: CGFloat
    let act: (AutoEditChatAction) -> Void

    /// 動画の 横 ÷ 縦
    private var ratio: CGFloat {
        guard let size = player?.renderSize, size.width > 0, size.height > 0 else { return 9 / 16 }
        return size.width / size.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            AutoEditChatMovie(player: player)
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: movieHeight * ratio)
                .frame(maxWidth: .infinity)
            facts
            Button { act(.export) } label: {
                Text("書き出す").frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            AutoEditChatResultChips(result: result, act: act)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard(padding: VM.Space.m)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            length
                .font(VM.Font.time.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
                .frame(maxWidth: .infinity)
            ForEach(result.rows) { row in
                AutoEditChatResultRow(row: row) { act(.report) }
            }
            ForEach(result.moments) { moment in
                AutoEditMomentRow(moment: moment) { act(.play(moment.time)) }
            }
        }
    }

    /// 「3:25 → 0:45」(変わっていなければ、いまの長さだけ)
    @ViewBuilder
    private var length: some View {
        let before = SponsorCheck.clock(result.before), after = SponsorCheck.clock(result.after)
        if before == after {
            Text(verbatim: after)
                .accessibilityLabel(Text(verbatim: SponsorCheck.seconds(result.after)))
        } else {
            Text(verbatim: "\(before) → \(after)")
                .accessibilityLabel(Text("\(SponsorCheck.seconds(result.before))から\(SponsorCheck.seconds(result.after))"))
        }
    }
}

/// AI が残した見どころの 1 行(押すと、そこから再生)。会話のできあがりと「くわしい結果」で使う
struct AutoEditMomentRow: View {
    let moment: AutoEditShownMoment
    var showsTime = false
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // 文字をとても大きくしているときは、時刻を下に置く(右に置くと、言葉が切れる)
        let isLarge = typeSize.isAccessibilitySize
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(VM.Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(moment.text)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .lineLimit(isLarge ? 6 : 3)
                        .multilineTextAlignment(.leading)
                    if showsTime, isLarge { time }
                }
                if showsTime, !isLarge {
                    Spacer(minLength: VM.Space.s)
                    time
                }
            }
            .font(showsTime ? VM.Font.body : VM.Font.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(moment.text))
        .accessibilityHint(Text("ここから再生"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private var time: some View {
        Text(MediaTimeText.mmss(moment.time))
            .foregroundStyle(VM.Palette.textSecondary)
            .monospacedDigit()
    }
}

struct AutoEditChatMovie: View {
    let player: PlayerController?

    var body: some View {
        if let player {
            PreviewView(player: player)
                .background(VM.Palette.preview)
                .overlay {
                    if !player.isPlaying {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(VM.Palette.textPrimary, VM.Palette.preview.opacity(0.55))
                            .vmOnVideo()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { player.togglePlay() }
                .accessibilityElement()
                .accessibilityLabel(player.isPlaying ? Text("一時停止") : Text("再生"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { player.togglePlay() }
        } else {
            RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous)
                .fill(VM.Palette.preview)
                .aspectRatio(9 / 16, contentMode: .fit)
        }
    }
}

/// 頼まれたのに、できなかったことの 1 行(押すと、くわしい結果)
struct AutoEditChatResultRow: View {
    let row: AutoEditChat.Row
    let action: () -> Void

    private var isPartly: Bool { row.result == .partly }
    private var meaning: String {
        isPartly ? String(localized: "一部だけできました") : String(localized: "できませんでした")
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isPartly ? "circle.lefthalf.filled" : "xmark.circle")
                    .foregroundStyle(VM.Palette.warning)
                // 1 行に入らなければ、下に
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: VM.Space.m) {
                        name.lineLimit(1)
                        Spacer(minLength: 0)
                        note
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        name
                        note
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(VM.Font.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.text))
        .accessibilityValue(Text(meaning))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private var name: some View {
        Text(row.text)
            .foregroundStyle(VM.Palette.textPrimary)
            .multilineTextAlignment(.leading)
    }

    private var note: some View {
        Text(meaning).foregroundStyle(VM.Palette.textSecondary)
    }
}

/// できあがりの下の小さなボタン
struct AutoEditChatResultChips: View {
    let result: AutoEditChatResult
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        EditorChipFlow {
            AutoEditChatChip(title: String(localized: "もう少し短く")) { act(.quick(.shorter)) }
            if result.canUndo {
                AutoEditChatChip(title: String(localized: "元に戻す"), symbol: "arrow.uturn.backward") { act(.undo) }
            }
            if result.doubts > 0 {
                AutoEditChatChip(title: String(localized: "迷った所 \(result.doubts)"), symbol: "questionmark.circle") { act(.doubts) }
            }
            if result.cuts > 0 {
                AutoEditChatChip(title: String(localized: "切った場面 \(result.cuts)"), symbol: "scissors") { act(.cuts) }
            }
        }
    }
}

// MARK: - 入力欄

struct AutoEditChatInput: View {
    @Binding var text: String
    let hint: String
    let picks: [AutoEditChatPick]
    let isBusy: Bool
    let hasResult: Bool
    /// 「AIで作り直す」の値段(いま頼めないときは nil)
    let aiPrice: String?
    let forClip: Bool
    let canSendEmpty: Bool
    /// 最初の画面か(ここに書けることに気づけるように、ふちに色を付ける)
    let invites: Bool
    let act: (AutoEditChatAction) -> Void

    @FocusState private var isTyping: Bool

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !isBusy && (canSendEmpty || !words.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            if !picks.isEmpty { AutoEditChatPicks(picks: picks, act: act) }
            HStack(alignment: .bottom, spacing: VM.Space.s) {
                AutoEditChatMenu(hasResult: hasResult, aiPrice: aiPrice, forClip: forClip, act: act)
                field
            }
        }
        .frame(maxWidth: AutoEditChatLayout.maxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, VM.Space.l)
        .padding(.vertical, VM.Space.s)
        .disabled(isBusy)
        .opacity(isBusy ? 0.5 : 1)
        .background(VM.Palette.background)
        .onChange(of: isBusy) { _, busy in
            if busy { isTyping = false }
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 0) {
            TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(VM.Palette.textSecondary), axis: .vertical)
                .lineLimit(1...5)
                .focused($isTyping)
                .submitLabel(.send)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .padding(.leading, VM.Space.l)
                .padding(.vertical, VM.Space.m)
                .accessibilityLabel(forClip ? String(localized: "この場面をどうしますか？") : String(localized: "どんな動画にしたいか"))
                // キーボードの「送信」(複数行の入力欄では、改行として入ってくる)
                .onChange(of: text) { old, new in
                    guard new == old + "\n" else { return }
                    text = old
                    send()
                }
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(canSend ? VM.Palette.accent : VM.Palette.textDisabled)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(Text("送る"))
        }
        .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous)
            .strokeBorder(isTyping ? VM.Palette.accent : invites ? VM.Palette.accent.opacity(0.6) : VM.Palette.hairline))
    }

    private func send() {
        guard canSend else { return }
        isTyping = false
        act(.send(words))
    }
}

/// 送る前に選んだもの(✕ で外す)
struct AutoEditChatPicks: View {
    let picks: [AutoEditChatPick]
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        EditorChipFlow {
            ForEach(picks) { pick in
                Button { act(.removePick(pick.kind)) } label: {
                    HStack(spacing: 6) {
                        Text(pick.text).lineLimit(1)
                        Image(systemName: "xmark").imageScale(.small)
                    }
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .padding(.horizontal, VM.Space.m)
                    .frame(minHeight: 32)
                    .background(VM.Palette.accentSoft, in: VM.pill)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .padding(.vertical, -4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(pick.text)を外す"))
            }
        }
    }
}

/// 入力欄の左の「＋」(ふだんは使わなくてよいもの)
struct AutoEditChatMenu: View {
    let hasResult: Bool
    let aiPrice: String?
    let forClip: Bool
    let act: (AutoEditChatAction) -> Void

    var body: some View {
        Menu {
            if !forClip {
                Button { act(.pickStyle) } label: { Label("流行りの作り方", systemImage: "wand.and.stars") }
            }
            Button { act(.pickKeeps) } label: { Label("残す場面を選ぶ", systemImage: "pin") }
            if !forClip {
                Button { act(.sponsor) } label: { Label("案件の約束", systemImage: "checklist") }
            }
            Button { act(.details) } label: { Label("こだわり設定", systemImage: "slider.horizontal.3") }
            if hasResult {
                Divider()
                Button { act(.report) } label: { Label("くわしい結果", systemImage: "list.bullet.rectangle") }
                if let aiPrice {
                    Button { act(.makeWithAI) } label: { Label("AIで作り直す \(aiPrice)", systemImage: "sparkles") }
                }
                Button { act(.restart) } label: { Label("はじめから作り直す", systemImage: "arrow.counterclockwise") }
            }
        } label: {
            Image(systemName: "plus")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
                .frame(width: 46, height: 46)
                .background(VM.Palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(VM.Palette.hairline))
        }
        .accessibilityLabel(Text("作り方・残す場面・設定"))
    }
}

// MARK: - 作り方を選ぶ

/// 「流行りの作り方」のシート。選んで「この作り方で作る」を押すと、そのまま作り始める
struct AutoEditChatStyleSheet: View {
    @Binding var pick: TrendPick
    let captionWork: TrendFinisher.CaptionWork
    /// 作り直すと、手で直した所が消えるか
    let restarts: Bool
    let onMake: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        TrendStylePicker(pick: $pick, captionWork: captionWork, restarts: restarts) {
                            // 選んだら、すぐ下に出る説明まで見せる(置き場所が決まってから動かす)
                            DispatchQueue.main.async {
                                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(VM.Space.l)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .vmScreenBackground()
            .safeAreaInset(edge: .bottom) {
                Button {
                    onMake()
                    dismiss()
                } label: {
                    Text(pick.style == nil ? String(localized: "おまかせで作る") : String(localized: "この作り方で作る")).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                .padding(.horizontal, VM.Space.l)
                .padding(.vertical, VM.Space.s)
                .background(VM.Palette.background)
            }
            .navigationTitle("流行りの作り方")
            .navigationBarTitleDisplayMode(.inline)
            .vmBarBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
        .tint(VM.Palette.accent)
        .vmScheme()
    }
}

// MARK: - こだわり設定

/// AI に頼むときに見せるもの(写真と言葉か、動画まるごと)
struct AutoEditAISourceCard: View {
    /// AICutSource の rawValue(選んだものは端末に覚えておく)
    @Binding var source: String
    /// 写真と言葉のときのポイント
    let price: Int
    /// 動画まるごとのとき、多くてもこのポイント
    let whole: Int
    let megabytes: Int

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("AIに見せるもの")
                .font(VM.Font.body.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
            Picker("AIに見せるもの", selection: $source) {
                Text("写真と言葉").tag(AICutSource.quick.rawValue)
                Text("動画まるごと").tag(AICutSource.video.rawValue)
            }
            .pickerStyle(.segmented)
            Text(source == AICutSource.video.rawValue
                 ? String(localized: "動きと音も見ます。最大\(whole.formatted())ポイント。小さくした動画（約\(megabytes)MB）を送ります。")
                 : String(localized: "\(price.formatted())ポイント。写真と、話した言葉を文字で送ります。"))
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .vmCard(padding: VM.Space.m)
    }
}
