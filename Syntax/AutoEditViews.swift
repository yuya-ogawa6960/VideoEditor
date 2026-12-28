import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import Observation

// =====================================================================
// 第4弾: ワンタップ編集
//   - AutoEditSheetView           : おまかせ編集(会話で頼む → AutoEditor.build → できあがりを会話で直す。会話の見た目は AutoEditChatViews)
//   - EditorAutoEditTemplatePanel : テンプレート一覧(AutoEditor.templates → いまのクリップに適用)
//   - SlideshowSheetView          : 写真からスライドショー(AutoEditor.slideshow)
// 作成した ProjectSnapshot は history.record の後に project.restore で置き換える(「元に戻す」で戻せる)。
// =====================================================================

private func autoEditSeconds(_ value: Double) -> String {
    if value <= 0 { return String(localized: "全部使う") }
    return AutoEditOrder.durationText(value.rounded())
}

/// BGM に選べる音声ファイルの種類
private let autoEditAudioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]

// MARK: - おまかせ編集

/// 会話(AutoEditChatView)で頼んで作る。クリップ 1 つのときは、できたら閉じて編集画面に戻る
struct AutoEditSheetView: View {
    @Bindable var project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    /// 作り直す前の控えと、手直しの記録を付ける作品
    var recoveryProjectID: UUID? = nil
    /// クリップを選んで開いたときは、このクリップだけを編集する(見どころを残してほかを詰める。BGM・タイトル・色は変えない)。
    /// nil ならプロジェクト全体を作る
    var onlyClipID: UUID? = nil
    /// 保存した型で作るとき
    var videoPattern: VideoPattern? = nil
    /// できあがりの「書き出す」(nil なら、この画面を閉じるだけ)
    var onExport: (() -> Void)? = nil
    /// 置き換えが終わった後に呼ぶ(サムネイルの読み直しなど)。クリップ 1 つのときは、編集画面に出す一言を渡す
    let onApplied: (String?) -> Void

    @Environment(\.dismiss) private var dismiss

    /// 初期値は、長さもスタイルも「おまかせ」(長さの目安は開いたときに素材から入れる。スタイルは AutoEditor.inferStyle)
    private static let freshSettings: AutoEditSettings = {
        var s = AutoEditSettings()
        s.style = .short
        s.styleIsExplicit = false
        s.targetDuration = 30
        s.automaticLength = true
        return s
    }()

    @State private var settings = AutoEditSheetView.freshSettings
    @State private var analysis = EditorAnalysisRunner()
    @State private var errorText: String?
    /// 作っている間に「閉じる」を押したとき・AI に送ったあとで「キャンセル」を押したときに確かめる
    @State private var confirmsClosing = false
    @State private var confirmsStop = false
    /// 使ったポイントの続きを作らずに、別のことをしてよいか確かめる
    @State private var confirmsForgetting = false
    @State private var buildID: UUID?
    @State private var buildingWithAI = false
    /// 「BGMを選ぶ」のシート(用意された曲とファイル。AutoEditBGMPickerSheet)を開いているか
    @State private var isBGMImporterPresented = false
    /// シートでファイルから選んだ曲(シートを閉じてから取り込む)
    @State private var pickedBGMFile: Result<[URL], Error>?
    /// シートを開いたときの BGM(用意された曲に変えたかを閉じたときに見る)
    @State private var bgmURLBeforePicker: URL?
    /// 入力欄の文(やりたいこと・直したい所)と、読み取った内容
    @State private var orderText = ""
    @State private var orderSummary: [String] = []
    /// 長さを人(長さのボタン・オーダーの言葉)が決めたか。AI のオーダー読み取りの長さで上書きしないように
    @State private var lengthIsExplicit = false
    /// 長さを画面で選んだか(オーダーの文章に別の長さがあっても、選んだ長さを使う)
    @State private var lengthPickedByHand = false

    // 会話

    /// 全画面広告のあとにも onAppear が呼ばれるので、最初の 1 回だけ用意する
    @State private var hasOpened = false
    @State private var chat = AutoEditChat()
    /// いまの頼みと、その中身(AI に渡す文・記録に残す文)
    @State private var round = Round()
    @State private var talk = AutoEditTalk()
    @State private var reading = AutoEditOrder.Reading()
    @State private var beforeWish: Checkpoint?
    /// 前の回に使った設定(入力欄の上には、そこから変えたものだけを出す)
    @State private var used = Used()
    /// できあがった動画を直しているところか(false なら、これから作る)
    @State private var showsMade = false
    /// 「はじめから作り直す」を選んだか(いまの動画ではなく、元の動画から作る)
    @State private var startsFromFirst = false
    /// できあがりを作り直しているところで、「キャンセル」を押したか(次に書いたことは、その頼みにつなげない)
    @State private var wasStopped = false
    /// 会話に出ているできあがり
    @State private var result: AutoEditChatResult?
    /// AI に頼むか、このまま作るか
    @State private var offer = AutoEditChatOffer()
    /// ボタンに出しているポイント(これより多くは使わない)
    @State private var offerPoints = 0
    @State private var redoPoints = 0
    /// 最後に AI で作ろうとしたか(「もう一度」で同じ作り方をする)
    @State private var usesAI = false
    /// 確かめた残りのポイントと、送る前のポイント(うまくいかなかったときに、使ったかを確かめる)
    @State private var balance: Int?
    @State private var balanceBefore: Int?
    @State private var answer: CutAnswer?
    @State private var sending: Sending?
    /// 動画を送れなかったので、写真と言葉で頼むことにしたか
    @State private var photosOnly = false
    /// 元の動画のファイルが見つからないか(いまの動画から作る)
    @State private var lostFirst = false
    /// 送り先の確認やポイントの確認をしている間(二重に押せないように)
    @State private var isConfirming = false
    @State private var talkTask: Task<Void, Never>?
    /// その場で終わる直し(短く・字幕・曲など)
    @State private var quickTask: Task<Void, Never>?
    @State private var quickWork: AutoEditChatWork?
    /// 言葉を文字にしているなど、いま時間のかかっていること
    @State private var readingTitle: String?
    /// この画面を開いたときの、元に戻せる回数(この画面でしたことだけを戻す)
    @State private var stepsAtOpening = 0

    /// 「流行りの作り方」で選んだこと
    @State private var trend = TrendPick()
    /// 文で頼まれて(「スケボー風に」)選んだ作り方。作らずに終わったら、その前の選び方に戻す
    @State private var saidStyle: SaidStyle?
    /// 文で頼まれた作り方を、シートで確かめてもらっている間の、その前の選び方
    @State private var beforeStyles: (trend: TrendPick, said: SaidStyle?)?
    /// その場の直しをしている間の、先に選んでもらっていた頼み
    @State private var waitingWish: Round?
    /// おまかせ編集をかけた動画の、かける前のもの(無い・使えないときは nil)
    @State private var firstBase: ProjectSnapshot?
    /// 曲が替わる前の動画(「さっきの曲に戻して」のため)
    @State private var songBefore: ProjectSnapshot?
    /// 必ず残す場面(いまの動画のクリップ・元素材上の秒)
    @State private var keeps: [AutoEditShotHint] = []
    @State private var detailsBefore: AutoEditSettings?
    /// 「こだわり設定」で変えた所(古い順)
    @State private var manualChanges: [ManualChange] = []

    @State private var showsStyles = false
    /// 作り方のシートに、手で直した所が消えることを出すか(開いたときに調べる)
    @State private var losesHandEdits = false
    /// 作り方のシートを閉じたら、作り始めるか
    @State private var makesAfterStyles = false
    @State private var showsDetails = false
    @State private var showsKeepPicker = false
    @State private var showsSponsor = false
    @State private var showsReport = false
    /// 「くわしい結果」を開いたときの動画(閉じたとき、変わったかを見る)
    @State private var beforeReport: ProjectSnapshot?
    @State private var showsPoints = false

    /// AI に見せるもの(「こだわり設定」で選ぶ)
    @AppStorage(AICutSource.key) private var cutSourceRaw = AICutSource.quick.rawValue

    /// いま頼まれていること
    private struct Round {
        /// 書いた文
        var wish = ""
        /// できあがりへの直しか
        var isChange = false
        /// 元の動画から作り直すか
        var startsOver = false
        /// できあがりを、同じ頼みのまま AI に作り直してもらうところか
        var isRedo = false
        /// 直しで頼まれた長さ(秒。0 = 全部使う)
        var length: Double? = nil
        /// 数字で頼まれた長さ(秒)。届かなかったら、そう伝える
        var stated: Double? = nil
        /// 直しで「1分以内に」と頼まれた、超えてはいけない長さ(秒)
        var most: Double? = nil
        /// その場では直せなくて、作り直しているもの(「もう少し短く」)
        var quick: AutoEditTalk.QuickChange? = nil
        /// 直しを読む前の設定(頼まれて変わった所を見分ける)
        var before: AutoEditSettings? = nil
        /// 手で直した所が消えることを、もう伝えたか
        var knowsLoss = false
        /// この頼みと一緒に作り直す、その場では直せなかったもの
        var remake: Remake? = nil
        /// 「こだわり設定」で選んだ長さを使っているときの、文で頼まれた長さ(選ぶのをやめたら、ここへ戻す)
        var typed: AutoEditTalk.AskedLength? = nil

        /// 頼まれた長さ(あとに書いた「5秒短くして」は、ここから数える)
        var asked: AutoEditTalk.AskedLength {
            get { AutoEditTalk.AskedLength(length: length, stated: stated, most: most) }
            set { (length, stated, most) = (newValue.length, newValue.stated, newValue.most) }
        }

        /// 選んでもらっている「もう少し短く」など
        var waiting: Remake? {
            remake ?? quick.flatMap { change in length.map { Remake(change: change, length: $0, startsOver: startsOver) } }
        }
    }

    /// 文で頼まれた、作り方の選び直し。style が nil なら、作り方を使わない(「スケボー風じゃなくて普通に」)
    private struct StyleWish {
        var style: TrendStyle?
    }

    private struct SaidStyle {
        var style: TrendStyle?
        /// 頼まれる前に選んであった作り方
        var before: TrendStyle?
    }

    /// その場では直せなかったので、残す所を選び直して作り直すもの
    private struct Remake {
        var change: AutoEditTalk.QuickChange
        /// 秒(0 = 全部使う)
        var length: Double
        /// 元の動画から作り直すか
        var startsOver = false
    }

    /// 作る元の動画と、その設定
    private struct Job {
        var source: ProjectSnapshot
        var settings: AutoEditSettings
        /// 必ず残す場面(source のクリップ・元素材上の秒)
        var keeps: [AutoEditShotHint] = []
        /// 手で直した所を守るときの、いまの動画
        var protected: ProjectSnapshot? = nil
        /// AI に見せる、いまの並び(直しのとき)
        var current: [AutoEditShotHint] = []
        /// 元の動画から作り直すときに付け直す、前に頼まれた明るさなど(AutoEditReport.Recipe.looks)
        var looks: [String] = []
        /// あとから付けたモザイクやステッカーを、元の動画に写したとき、できあがったら出す一言
        var checkHint: String? = nil
    }

    /// 頼みを読む前の設定(作らずに別のことを頼んだら、ここへ戻す)
    private struct Checkpoint {
        var settings: AutoEditSettings
        var orderSummary: [String]
        var lengthIsExplicit: Bool
        var lengthPickedByHand: Bool
        /// 会話で付けたタイトルを「最初に出す文字」に入れたときの、その前の文字と、入れた文字
        var title: (before: String, used: String)? = nil
        /// カードで選んだ作り方で、できあがりを作り直すときの、できあがりの作り方と、選んだ作り方
        var trend: (before: TrendPick, used: TrendPick)? = nil
    }

    private struct Used {
        var trend = TrendPick()
        var keeps: [AutoEditShotHint] = []
        var settings = AutoEditSheetView.freshSettings
    }

    private struct ManualChange {
        var previous: AutoEditSettings
        var current: AutoEditSettings

        /// 長さのほかにも変えたか
        var changesMore: Bool {
            current.withLength(of: previous) != previous
        }
    }

    /// AI の答え。受け取ったあとで止まっても、続きから作れるように取っておく(同じ依頼に、もう一度ポイントを使わない)
    private struct CutAnswer {
        /// 答えの番号が指すクリップ
        var clips: [Clip]
        var plan: AICutPlan
        /// 端末の中で聞き取った言葉も渡したか
        var usesHeard: Bool
    }

    /// AI に送ったもの。答えが届かなかったら、そのまま送り直す(二重には引かれない)
    private struct Sending {
        var package: AICutEditor.Sent
        /// 送る前のポイント
        var balance: Int?
        /// もう引かれているのを確かめたか
        var isPaid = false
    }

    // MARK: いまの様子

    private var activeVideoPattern: VideoPattern? {
        // 会話の中で「流行りの作り方」を選んだら、そちらで作る
        guard trend.style == nil,
              VideoPatternRules.shouldUse(pattern: videoPattern, onlyClipID: onlyClipID, isFollowUp: round.isChange) else { return nil }
        return videoPattern
    }

    /// 選んだ作り方(クリップ 1 つだけのときは使わない)
    private var activeTrend: TrendStyle? { onlyClipID == nil ? trend.style : nil }

    /// いまの頼みで作る動画の作り方。できあがりを直すときは、カードで選んだだけの作り方は、まだ使わない
    /// (前は、「もう少し短く」で、全部がその作り方になった)。入力欄の上に出したままにして、次に送ったときに使う
    private var roundTrend: TrendPick { round.isChange ? used.trend : trend }
    private var roundStyle: TrendStyle? { onlyClipID == nil ? roundTrend.style : nil }

    private var cutSource: AICutSource { AICutSource(rawValue: cutSourceRaw) ?? .quick }

    /// AI に頼めるか(選べる版・設定で、プロジェクト全体を作るときだけ)
    private var canAskAI: Bool { onlyClipID == nil && AICutEditor.isAvailable }

    /// 新しいことを頼めるか(作っている間・確かめている間は待つ)
    private var canAct: Bool {
        !analysis.isRunning && !isConfirming && quickTask == nil && chat.stage != .reading && chat.stage != .working
    }

    /// このクリップだけを編集するときのクリップ(まだプロジェクトにあれば)
    private var onlyClip: Clip? {
        onlyClipID.flatMap { id in project.clips.first { $0.id == id } }
    }

    /// 次に作るときの、元の動画(長さの目安などに使う)
    private var source: ProjectSnapshot {
        let startsOver = round.startsOver || (!round.isChange && (showsMade || startsFromFirst || activeTrend != nil))
        return (onlyClipID == nil && startsOver ? firstBase : nil) ?? project.snapshot()
    }

    private var sourceTotal: Double {
        if let onlyClip { return window.duration(onlyClip.outputDuration) }
        return CompositionBuilder.totalDuration(for: source)
    }

    /// 縦の作品か(書き出しの大きさで見る)
    private var isVerticalProject: Bool {
        let size = CompositionBuilder.renderSize(for: source, purpose: .export)
        return size.height > size.width
    }

    /// 長さの決め方
    private enum LengthMode: Hashable {
        case automatic, custom, all
    }

    private var lengthMode: LengthMode {
        if settings.automaticLength { return .automatic }
        return settings.targetDuration <= 0 ? .all : .custom
    }

    /// 「長さ調整」でひと押しで入れられる長さ(細かくは分と秒で決める)
    private var quickLengths: [Double] { [15, 30, 60, 180, 300, 600].filter { $0 < sourceTotal } }

    private var automaticTarget: Double {
        let seconds = sourceTotal
        if let style = activeTrend { return style.automaticTarget(footage: seconds) }
        if onlyClipID != nil { return min(seconds, AutoEditSettings.clipTarget(footage: seconds, vertical: isVerticalProject)) }
        let target = AutoEditSettings.automaticTarget(footage: seconds, vertical: isVerticalProject)
        // 書き出せない長さにはしない(ちょうどに寄せると少し超えることがあるので、5 秒短く)
        return PlanStore.shared.exportLimit.map { min(target, $0 - 5) } ?? target
    }

    /// できあがりを、これより長くしない秒数(いまのプランで書き出せる長さ)。もっと長くと頼まれたとき・全部使うときは nil
    private func longest(for settings: AutoEditSettings) -> Double? {
        guard onlyClipID == nil, let limit = PlanStore.shared.exportLimit else { return nil }
        return settings.automaticLength || (settings.targetDuration > 0 && settings.targetDuration <= limit + 0.5) ? limit : nil
    }

    /// できあがりが超えてはいけない秒数(書き出せる長さと、「1分以内に」と頼まれた長さの、短いほう)
    private func ceiling(for settings: AutoEditSettings) -> Double? {
        [longest(for: settings), settings.most].compactMap { $0 }.min()
    }

    private var screenTitle: String {
        showsDetails ? String(localized: "こだわり設定") : String(localized: "おまかせ編集")
    }

    var body: some View {
        NavigationStack { page }
        .vmScheme()
        .onAppear(perform: open)
        .sheet(isPresented: $showsPoints, onDismiss: checkBalance) { AccountPointsSheet() }
        .onChange(of: analysis.isRunning) { _, running in
            guard !running else { return }
            confirmsClosing = false
            confirmsStop = false
            // 正常終了・通常のエラーでは、run の終了前に ID を消してある。
            if buildID != nil {
                stoppedNotice()
            } else if chat.stage == .working, quickWork == nil {
                // 何も言わずに終わったときも、待たせたままにしない
                tellFailure()
            }
        }
        // 閉じたら途中の作成を止める(閉じたあとにプロジェクトを置き換えないように)。
        // 全画面広告がシートの上に出たときにも呼ばれるので、そのときは止めない(広告のあと黙って何も起きないように)
        .onDisappear {
            if !AdsManager.shared.isShowing {
                buildID = nil
                analysis.cancel()
                cancelTalk()
                isConfirming = false
                forgetAnswer()
            }
        }
    }

    /// 画面の中身と、ここから開くシート
    private var page: some View {
        screen
            // 「BGMを選ぶ」: 用意された曲(BGMLibrarySection)と、ファイルから選ぶ(前はファイルアプリしか開かなかった)
            .sheet(isPresented: $isBGMImporterPresented, onDismiss: finishBGMPicker) {
                AutoEditBGMPickerSheet(project: project) { result in
                    pickedBGMFile = result
                }
            }
            .onChange(of: isBGMImporterPresented) { _, presented in
                if presented {
                    // 用意された曲の「使う」はプロジェクトの BGM を直接変えるので、開く前の状態を記録しておく
                    // (何も変えずに閉じたら finishBGMPicker で記録を取り除く)
                    history.record(project)
                    bgmURLBeforePicker = project.audio.bgmURL
                }
            }
            .alert("お知らせ", isPresented: errorIsPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
            .sheet(isPresented: $showsKeepPicker) {
                AutoEditKeepPickerView(snapshot: pickerSnapshot, keeps: $keeps, sponsorKeeps: requiredKeeps)
            }
            .sheet(isPresented: $showsSponsor, onDismiss: { if showsMade { refreshResult() } }) {
                SponsorCheckView(project: project, history: history)
            }
            .sheet(isPresented: $showsReport, onDismiss: refreshAfterReport) {
                AutoEditReportView(project: project, player: player, history: history, returnsToChat: true)
            }
            .sheet(isPresented: $showsStyles, onDismiss: makeAfterStyles) {
                AutoEditChatStyleSheet(pick: $trend, captionWork: .init(firstBase ?? project.snapshot()), restarts: losesHandEdits) {
                    makesAfterStyles = true
                }
            }
            .onChange(of: keeps) { _, value in
                // クリップ 1 つのときは、ほかのクリップで選んだ場面を消さない
                AutoEditDraft.keeps = value + (onlyClipID == nil ? [] : AutoEditDraft.keeps.filter { $0.clipID != onlyClipID })
            }
            .onChange(of: window) { _, _ in
                if settings.automaticLength { settings.targetDuration = automaticTarget }
            }
            .onChange(of: showsDetails) { _, showing in
                if showing {
                    detailsBefore = settings
                } else if let previous = detailsBefore {
                    detailsBefore = nil
                    leaveDetails(from: previous)
                }
            }
            .onChange(of: orderText) { _, _ in saveDraft() }
            .onChange(of: trend) { _, _ in
                if !showsMade { refreshFirstBase() }
                // おまかせの長さは作り方で変わる(選ぶのをやめたら、ふだんの目安に戻す)
                if canAct, chat.stage == .start, settings.automaticLength { settings.targetDuration = automaticTarget }
                saveDraft()
            }
    }

    private var screen: some View {
        Group {
            if showsDetails {
                details
            } else {
                conversation
            }
        }
        .vmScreenBackground()
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .vmBarBackground()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if showsDetails {
                    Button("完了") { showsDetails = false }
                } else {
                    Button(result == nil ? String(localized: "閉じる") : String(localized: "完了")) {
                        if buildID != nil && analysis.isRunning || canContinue {
                            confirmsClosing = true
                        } else {
                            closeEditor()
                        }
                    }
                    .alert(analysis.isRunning ? String(localized: "作成を止めて閉じますか?") : String(localized: "閉じますか？"),
                           isPresented: $confirmsClosing) {
                        if analysis.isRunning {
                            Button("止めて閉じる", role: .destructive) { stopBuild(close: true) }
                            Button("続ける", role: .cancel) {}
                        } else {
                            Button("閉じる", role: .destructive) { closeEditor() }
                            Button("キャンセル", role: .cancel) {}
                        }
                    } message: {
                        if !analysis.isRunning {
                            Text("使ったポイントの続きは、作れなくなります。")
                        } else if buildingWithAI {
                            Text("送ったあとに止めても、ポイントは使われます。")
                        }
                    }
                }
            }
        }
        // 作成中はスワイプで閉じられないようにする(閉じたあとに結果がプロジェクトに入らないように)
        .interactiveDismissDisabled(analysis.isRunning || isConfirming || quickTask != nil || canContinue)
    }

    // MARK: 開く・閉じる

    #if DEBUG
    /// 画面の絵のテスト: 「こだわり設定」を開いたところから始める
    static var opensDetails = false
    /// 会話を通しで動かすテスト
    static var probe: AutoEditChatProbe?

    /// テストから入れた頼みを、1 つ終わるごとに行い、会話の様子を伝える
    private func followProbe() async {
        while let probe = Self.probe, !Task.isCancelled {
            if let givesUp = probe.givesUp {
                probe.givesUp = nil
                confirmsForgetting = false
                if givesUp { reply(to: .no) }
            } else if let typed = probe.typed {
                probe.typed = nil
                orderText = typed
            } else if canAct, let chosen = probe.styles {
                // 作り方のシートで選んで、「この作り方で作る」か「完了」を押したのと同じ
                probe.styles = nil
                trend = chosen.pick
                makesAfterStyles = chosen.makes
                makeAfterStyles()
            } else if canAct, let length = probe.length {
                // 「こだわり設定」で長さを選んで、閉じたのと同じ
                probe.length = nil
                let previous = settings
                setLength(length)
                leaveDetails(from: previous)
            } else if canAct, !probe.waiting.isEmpty {
                probe.isBusy = true
                let next = probe.waiting.removeFirst()
                // 本物と同じに、入力欄に書いてから送る(空なら、入力欄に残っている文を送る)
                if case .send(let text) = next, !text.isEmpty { orderText = text }
                act(next)
                // その場の直しはすぐ終わるので、始めたところで止める
                if probe.stopsNext, quickTask != nil {
                    probe.stopsNext = false
                    act(.stop)
                }
            } else if probe.stopsNext, buildID != nil, analysis.isRunning {
                probe.stopsNext = false
                act(.stop)
            } else {
                probe.chat = chat
                probe.offer = offer
                probe.result = result
                probe.retryPrice = retryPrice
                probe.continues = canContinue
                probe.asksToGiveUp = confirmsForgetting
                probe.text = orderText
                probe.settings = settings
                probe.trend = trend
                probe.isBusy = !canAct
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    #endif

    private func open() {
        guard !hasOpened else { return }
        hasOpened = true
        let waiting = AutoEditDraft.wish
        AutoEditDraft.wish = nil
        Task { await AccountService.shared.askWhatIsOpen() }
        stepsAtOpening = history.steps
        #if DEBUG
        if Self.opensDetails { showsDetails = true }
        #endif
        if onlyClipID == nil {
            // おまかせ編集をかけた動画なら、そのできあがりから始める(あとから動画を足したときは、いまの動画から作る)
            if videoPattern == nil, let report = project.autoEditReport, report.recipe != nil, let first = report.firstOriginal,
               TrendFinisher.canRestart(from: first, present: project.clips) {
                showsMade = true
                adoptRecipe()
                refreshFirstBase()
                if isDraftOfThis { orderText = AutoEditDraft.order }
                settle()
                if let waiting { sendNow(waiting) }
                return
            }
            if activeVideoPattern != nil {
                settings = startSettings()
                lengthIsExplicit = !settings.automaticLength
                used.settings = settings
                return
            }
        }
        // 閉じて開き直した・「元に戻す」で作る前に戻したときは、選んだ場面とオーダーを残しておく
        keeps = AutoEditDraft.keeps.filter { keep in
            (onlyClipID == nil || keep.clipID == onlyClipID) && project.clips.contains {
                $0.id == keep.clipID && $0.startTime <= keep.start + 0.05 && $0.endTime >= keep.end - 0.05
            }
        }
        settings = startSettings()
        used.settings = settings
        loadDraft()
        refreshFirstBase()
        if settings.automaticLength { settings.targetDuration = automaticTarget }
        if let waiting { sendNow(waiting) }
    }

    /// 編集画面で頼まれたこと(「5分に収めて」)を、開いたらすぐ頼む。書きかけの文は残す
    private func sendNow(_ wish: String) {
        let draft = orderText
        send(wish)
        orderText = draft
    }

    /// 書きかけが、この作品(クリップ 1 つのときは、そのクリップ)のものか
    private var isDraftOfThis: Bool {
        AutoEditDraft.onlyClipID == onlyClipID && !AutoEditDraft.clipIDs.isDisjoint(with: project.clips.map(\.id))
    }

    /// この作品の書きかけ(オーダーと作り方)を戻す
    private func loadDraft() {
        guard orderText.isEmpty, trend == TrendPick(), isDraftOfThis else { return }
        orderText = AutoEditDraft.order
        trend = AutoEditDraft.trend
    }

    private func saveDraft() {
        // 何も書いていないときに、ほかの作品の書きかけを消さない
        if orderText.isEmpty, trend == TrendPick(), !isDraftOfThis { return }
        // 送ったあと、できあがる前に閉じたときは、送った文を残す
        AutoEditDraft.order = orderText.isEmpty && !showsMade ? round.wish : orderText
        // できあがりから続けているときに入る値(前に作ったときの選び方)は、書きかけとして残さない
        var pick = showsMade ? TrendPick() : trend
        // 文で頼まれた作り方は、その文と一緒に戻る(文を消したら、残らない)
        if !showsMade, let said = saidStyle, pick.style == said.style { pick.style = said.before }
        AutoEditDraft.trend = pick
        AutoEditDraft.clipIDs = Set(project.clips.map(\.id))
        AutoEditDraft.onlyClipID = onlyClipID
    }

    private func closeEditor() {
        buildID = nil
        analysis.cancel()
        cancelTalk()
        isConfirming = false
        dismiss()
    }

    private func cancelTalk() {
        talkTask?.cancel()
        talkTask = nil
        quickTask?.cancel()
        quickTask = nil
        quickWork = nil
    }

    private func stopBuild(close: Bool) {
        guard buildID != nil, analysis.isRunning else { return }
        if close {
            if buildingWithAI { Task { await AccountService.shared.refresh() } }
            closeEditor()
        } else {
            analysis.cancel()
            stoppedNotice()
        }
    }

    private func stoppedNotice() {
        let withAI = buildingWithAI
        wasStopped = showsMade
        buildID = nil
        buildingWithAI = false
        readingTitle = nil
        if withAI {
            tellAI(String(localized: "キャンセルしました。"))
        } else {
            tell(String(localized: "キャンセルしました。"))
        }
    }

    private var errorIsPresented: Binding<Bool> {
        Binding<Bool>(
            get: { errorText != nil },
            set: { newValue in
                if !newValue { errorText = nil }
            }
        )
    }

    /// 「必ず残す場面」に出す素材(このクリップだけのときは、そのクリップだけ)
    private var pickerSnapshot: ProjectSnapshot {
        onlyClipID.flatMap { clipOnlySnapshot($0) } ?? project.snapshot()
    }

    private var requiredKeeps: [AutoEditShotHint] {
        SponsorCheck.mustSayKeeps(project.sponsorBrief, snapshot: pickerSnapshot)
    }

    private var removesMusic: Bool {
        onlyClipID == nil && AutoEditOrder.explicitlyRemovesMusic(talk.request)
    }

    /// 「合う曲を AI が選んでつける」(BGM なしと頼まれていなければオン)
    private var autoMusicBinding: Binding<Bool> {
        Binding<Bool>(
            get: { settings.wantsMusic != false },
            set: { newValue in
                if !newValue {
                    settings.wantsMusic = false
                } else if settings.wantsMusic == false {
                    settings.wantsMusic = nil
                }
            }
        )
    }

    // MARK: 会話の画面

    private var conversation: some View {
        AutoEditChatView(chat: chat, text: $orderText, greeting: greeting, startLabel: startLabel, forClip: onlyClipID != nil, hint: hint,
                         picks: picks, work: work, offer: offer, result: result, retryPrice: retryPrice, continues: canContinue,
                         player: player, canSendEmpty: !picks.isEmpty, act: act)
            #if DEBUG
            .task { await followProbe() }
            #endif
            .safeAreaInset(edge: .top, spacing: 0) {
                PatternOfferCard(pattern: showsMade || chat.stage != .start ? nil : activeVideoPattern) { accepted in
                    accepted.apply(&settings)
                    lengthIsExplicit = !settings.automaticLength
                    used.settings = settings
                }
            }
            .alert("作成を止めますか?", isPresented: $confirmsStop) {
                Button("止める", role: .destructive) { stopBuild(close: false) }
                Button("続ける", role: .cancel) {}
            } message: {
                Text("送ったあとに止めても、ポイントは使われます。")
            }
            .alert("続きを作らなくていいですか？", isPresented: $confirmsForgetting) {
                Button("作らない", role: .destructive) { reply(to: .no) }
                Button("戻る", role: .cancel) {}
            } message: {
                Text("使ったポイントの続きは、作れなくなります。")
            }
    }

    private var greeting: String {
        if onlyClipID != nil { return String(localized: "この場面をどうしますか？") }
        guard let pattern = activeVideoPattern else { return String(localized: "どんな動画にしますか？") }
        return String(localized: "「\(pattern.name)」の型で作ります。")
    }

    private var startLabel: String? {
        activeVideoPattern == nil ? nil : String(localized: "この型で作る")
    }

    /// 入力欄にうすく出す例(1 回書くたびに、次の例にする)
    private var hint: String {
        let examples = onlyClipID != nil ? AutoEditOrder.clipExamples
            : showsMade ? AutoEditChat.fixExamples : AutoEditOrder.examples(aiCut: canAskAI)
        let written = chat.lines.filter { $0.speaker == .user }.count
        return String(localized: "例: \(examples[written % examples.count])")
    }

    /// 作り方を選び直したか
    private var changesStyle: Bool {
        trend != used.trend && !(trend.style == nil && used.trend.style == nil)
    }

    /// 送る前に選んだもの(入力欄の上に出す)
    private var picks: [AutoEditChatPick] {
        var result: [AutoEditChatPick] = []
        if changesStyle {
            result.append(AutoEditChatPick(kind: .style, text: trend.style?.name ?? String(localized: "おまかせ")))
        }
        if window.active { result.append(AutoEditChatPick(kind: .part, text: String(localized: "一部だけ"))) }
        if keeps != used.keeps {
            result.append(AutoEditChatPick(kind: .keeps, text: String(localized: "残す場面 \(keeps.count)")))
        }
        if lengthPickedByHand {
            result.append(AutoEditChatPick(kind: .length, text: autoEditSeconds(settings.targetDuration)))
        }
        if manualChanges.contains(where: { $0.changesMore }) {
            result.append(AutoEditChatPick(kind: .settings, text: String(localized: "こだわり設定")))
        }
        return result
    }

    /// 「こだわり設定」を閉じたとき。previous: 開いたときの設定
    private func leaveDetails(from previous: AutoEditSettings) {
        preserveManualChanges(from: previous, to: settings)
        takePickedLength(from: previous)
        if chat.stage == .offer { refreshOffer() }
        if showsMade, chat.stage == .result { refreshResult() }
    }

    /// 選んでもらっている間に、自分で選んだ長さを、その頼みに使う(前は、選んだ長さの札が出ているのに、いまの長さのまま作っていた)。
    /// previous: 選ぶ前の設定
    private func takePickedLength(from previous: AutoEditSettings) {
        guard isPending, !round.isRedo else { return }
        guard lengthPickedByHand else {
            if round.isChange {
                returnToTypedLength()
            } else if previous.withLength(of: settings) != previous {
                // 「おまかせ」の長さを選び直した
                round.typed = nil
                round.stated = nil
            }
            return
        }
        let length = settings.targetDuration
        let picked = AutoEditTalk.AskedLength(length: length, stated: length > 0 ? length : nil)
        if round.isChange {
            if round.typed == nil { round.typed = round.asked }
            round.asked = picked
        } else {
            // 新しく作るときの長さは、設定に入っている
            if round.typed == nil {
                round.typed = AutoEditTalk.AskedLength(length: previous.automaticLength ? nil : previous.targetDuration,
                                                       stated: round.stated, most: previous.most)
            }
            round.stated = picked.stated
        }
    }

    /// 自分で長さを選ぶのをやめたら、文で頼まれた長さに戻す
    private func returnToTypedLength() {
        guard isPending, let typed = round.typed else { return }
        round.typed = nil
        guard !round.isChange else {
            round.asked = typed
            return
        }
        round.stated = typed.stated
        if let length = typed.length {
            settings.targetDuration = length
            settings.automaticLength = false
            lengthIsExplicit = true
        }
        if let most = typed.most { settings.limit(to: most) }
    }

    /// 自分で選んだ長さを、選ぶ前に戻す
    private func unpickLength() {
        let before = settings
        settings.automaticLength = used.settings.automaticLength
        settings.targetDuration = settings.automaticLength ? automaticTarget : used.settings.targetDuration
        settings.limit(to: used.settings.most)
        lengthIsExplicit = !settings.automaticLength
        lengthPickedByHand = false
        preserveManualChanges(from: before, to: settings)
    }

    /// 選んだ長さより、あとに書いた長さにする
    private func dropPickedLength() {
        guard lengthPickedByHand else { return }
        round.typed = nil
        unpickLength()
    }

    /// 選んだものを、選ぶ前に戻す
    private func removePick(_ kind: AutoEditChatPick.Kind) {
        let before = settings
        switch kind {
        case .style:
            trend = used.trend
            saidStyle = nil
        case .part:
            window = VM3Window()
        case .keeps:
            keeps = used.keeps
        case .length:
            unpickLength()
            returnToTypedLength()
        case .settings:
            let plain = manualChanges.reversed().reduce(settings) { $0.takingChanges(from: $1.current, to: $1.previous) }.withLength(of: settings)
            settings = plain
            preserveManualChanges(from: before, to: plain)
            manualChanges = lengthPickedByHand ? [ManualChange(previous: plain.withLength(of: used.settings), current: plain)] : []
        }
        if chat.stage == .offer { refreshOffer() }
    }

    /// 作っている間に出すこと
    private var work: AutoEditChatWork? {
        if let quickWork { return quickWork }
        guard let progress = analysis.progress else { return nil }
        return AutoEditChatWork(
            text: AutoEditChat.workingText(fraction: progress.fraction, usesAI: buildingWithAI, title: readingTitle),
            fraction: AutoEditChat.shownFraction(progress.fraction, usesAI: buildingWithAI)
        )
    }

    /// 「もう一度」で使うポイント(前に送ったときに引かれていたら、もう使わない)
    private var retryPrice: String? { usesAI && !isPaid ? offer.price : nil }

    /// いまの頼みのポイントは、もう引かれているか
    private var isPaid: Bool { answer != nil || sending?.isPaid == true }

    /// もう引かれたポイントで、続きから作れるか(サーバーの控えは、しばらくすると消える)
    private var canContinue: Bool { answer != nil || (sending?.isPaid == true && sending?.package.isFresh == true) }

    /// 頼みが変わったとき・作り終わったとき: AI の答えと、送ったものを捨てる
    private func forgetAnswer() {
        answer = nil
        sending?.package.discard()
        sending = nil
    }

    // MARK: 会話で押したこと

    private func act(_ action: AutoEditChatAction) {
        if action == .stop {
            stop()
            return
        }
        guard canAct, !waitsForRest(action) else { return }
        switch action {
        case .stop: break
        // 「この型で作る」を押したときに、入力欄に書いてあった文を捨てない
        case .send(let text): send(text.isEmpty ? orderText : text)
        case .suggest(let suggestion): suggest(suggestion)
        case .makeWithAI:
            if chat.stage == .result { redoWithAI() } else { makeWithAI() }
        case .makeFree: makeFree()
        case .retry:
            if usesAI { makeWithAI() } else { makeFree() }
        case .addPoints: showsPoints = true
        case .pickStyle: openStyles()
        case .pickKeeps:
            player.pause()
            showsKeepPicker = true
        case .sponsor:
            player.pause()
            showsSponsor = true
        case .details: showsDetails = true
        case .report, .cuts, .doubts: openReport()
        case .restart: restart()
        case .removePick(let kind): removePick(kind)
        case .quick(let change):
            chat.say(change.label, as: .user)
            fix([.quick(change)])
        case .undo:
            chat.say(String(localized: "元に戻す"), as: .user)
            fix([.undo])
        case .export: export()
        case .play(let time): play(from: time)
        case .forget: forgetWish()
        }
    }

    /// 見どころの行を押したとき: 上の動画を、その少し前から再生する
    private func play(from time: Double) {
        player.seek(to: max(0, time - 0.3))
        player.play()
    }

    /// 引かれたポイントの続きが残っている間は、ほかのことを始めない(始めると、続きが消える)。
    /// 続きを作るか、「キャンセル」で確かめてから捨てる。戻り値: ここで止めたか
    private func waitsForRest(_ action: AutoEditChatAction) -> Bool {
        guard canContinue, isPending else { return false }
        var leaves = false
        switch action {
        case .stop, .retry, .makeWithAI, .addPoints, .report, .cuts, .doubts, .export, .play: return false
        case .forget: leaves = true
        case .send(let text):
            switch AutoEditChat.answer(text.isEmpty ? orderText : text) {
            case .again, .yes, .ai: return false
            case .no: leaves = true
            default: break
            }
        default: break
        }
        if leaves {
            orderText = ""
            confirmsForgetting = true
        } else {
            // 書いた文は、入力欄に残しておく
            chat.say(String(localized: "先に、続きを作ってください。ポイントはかかりません。"))
        }
        return true
    }

    /// 入力欄の文を送る。startsNew: 作り方のシートの「この作り方で作る」(同じ作り方でも、新しく作る)
    private func send(_ text: String, startsNew: Bool = false) {
        guard canAct else { return }
        let wish = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // キャンセルした頼みは、そこで終わり。前は「スケボー風にして」をキャンセルしたあとの「曲を小さくして」で、全部がスケボー風になった
        if wasStopped, !canContinue, startsNew || AutoEditChat.answer(wish) == nil { forgetWish() }
        // 「スケボー風に」: 作り方のカードを選んだときと同じにする
        let asked = startsNew ? nil : styleWish(in: wish)
        if let asked, showsMade, hasHandEdits {
            // 手で直した所が消えるので、作り方のシートで確かめてもらう
            beforeStyles = (trend: trend, said: saidStyle)
            choose(asked)
            orderText = wish
            openStyles()
            return
        }
        // 「元に戻して」「書き出して」は、いまのできあがりのこと。作り方を選んである・新しく作る頼みを選んでもらっているときも、それに足さない
        let isCommand = showsMade && !startsNew && asked == nil && AutoEditChat.isCommand(wish)
        let isNew = !isCommand && (startsNew || !showsMade || changesStyle || asked != nil || (isPending && !round.isChange && !round.isRedo))
        chat.say(wish.isEmpty ? emptyWish(isNew: isNew) : wish, as: .user)
        if let style = asked?.style { chat.say(String(localized: "「\(style.name)」の作り方で作ります。")) }
        orderText = ""
        // 選んでもらっているときの「やめて」は、その頼みをやめるだけ(できあがりは戻さない)。「はい」「無料で」も、ボタンと同じ
        if !startsNew, let answer = AutoEditChat.answer(wish), isPending || (answer == .no && (!showsMade || changesStyle)) {
            // カードで選んだだけの作り方も、選ぶ前に戻す
            if answer == .no, !isPending, showsMade { removePick(.style) }
            reply(to: answer)
            return
        }
        if isNew {
            begin(wish, style: asked)
        } else {
            change(wish)
        }
    }

    /// 「スケボー風に」「スケボー風じゃなくて普通に」: 文で頼まれた、作り方の選び直し
    private func styleWish(in wish: String) -> StyleWish? {
        guard onlyClipID == nil else { return nil }
        // できあがりがあるとき・カードや型で選んであるときは、はっきり「変えて」と頼まれたときだけ
        let isChosen = showsMade || activeVideoPattern != nil || (trend.style != nil && saidStyle == nil)
        if let style = TrendStyle.asked(in: wish, isChange: isChosen) { return style == trend.style ? nil : StyleWish(style: style) }
        if let board = trend.style?.board, AutoEditOrder.parts(wish).contains(where: { AutoEditOrder.leavesBoard($0, board) }) {
            return StyleWish(style: nil)
        }
        return nil
    }

    private func choose(_ wish: StyleWish) {
        saidStyle = SaidStyle(style: wish.style, before: saidStyle == nil ? trend.style : saidStyle?.before)
        trend.style = wish.style
    }

    /// 文で選んだ作り方を、選ぶ前に戻す(そのあとカードで選び直していたら、そのまま)
    private func forgetSaidStyle() {
        guard let said = saidStyle else { return }
        saidStyle = nil
        if trend.style == said.style { trend.style = said.before }
    }

    /// 出ているボタンの代わりに書いた返事。ポイントを使うのは、「AIで」と書いたときだけ
    private func reply(to answer: AutoEditChat.Answer) {
        switch (answer, chat.stage) {
        case (.no, _):
            cancelTalk()
            chat.say(String(localized: "キャンセルしました。"))
            forgetWish()
        case (.free, .offer) where offer.price == nil || offer.canMakeFree, (.yes, .offer) where offer.price == nil,
             (.free, .trouble(_, offersFree: true)):
            makeFree()
        case (.ai, .offer) where offer.price != nil:
            makeWithAI()
        case (.again, .trouble(.retry, _)) where retryPrice == nil, (.yes, .trouble(.retry, _)) where canContinue,
             (.ai, .trouble(.retry, _)) where usesAI:
            act(.retry)
        default:
            chat.say(String(localized: "下のボタンで選んでください。"))
        }
    }

    /// 何も書かずに送ったときの、吹き出しの文
    private func emptyWish(isNew: Bool) -> String {
        if let style = activeTrend, isNew { return String(localized: "「\(style.name)」で") }
        if isNew, activeVideoPattern != nil { return String(localized: "この型で作る") }
        let names = picks.map(\.text)
        return isNew || names.isEmpty ? String(localized: "おまかせで") : names.joined(separator: "・")
    }

    /// 押すだけの頼み。設定は文を読み取らずに入れる(どの言語でも同じに効くように)
    private func suggest(_ suggestion: AutoEditChatSuggestion) {
        switch suggestion {
        case .automatic:
            send(orderText)
        case .short:
            chat.say(suggestion.label, as: .user)
            begin(suggestion.label) { settings in
                settings.targetDuration = 30
                settings.automaticLength = false
            }
        case .half:
            chat.say(suggestion.label, as: .user)
            begin(suggestion.label) { settings in
                settings.targetDuration = max(1, (sourceTotal / 2).rounded())
                settings.automaticLength = false
            }
        case .snappy:
            chat.say(suggestion.label, as: .user)
            begin(suggestion.label) { $0.pace = .fast }
        }
    }

    private func openStyles() {
        losesHandEdits = firstBase != nil && hasHandEdits
        showsStyles = true
    }

    private func makeAfterStyles() {
        let before = beforeStyles
        beforeStyles = nil
        guard makesAfterStyles else {
            // 文で選んだ作り方は、作らずに閉じたら、元の選び方に戻す
            if let before, let said = saidStyle, trend.style == said.style {
                trend.style = before.trend.style
                saidStyle = before.said
            }
            return
        }
        makesAfterStyles = false
        // シートで確かめて選んだもの(前の頼みをキャンセルしてあっても、選び直したので、残す)
        saidStyle = nil
        beforeWish?.trend = nil
        send(orderText, startsNew: true)
    }

    private func export() {
        player.pause()
        if let onExport { onExport() } else { dismiss() }
    }

    /// 「はじめから作り直す」。作るまでは、いまの動画のまま
    private func restart() {
        cancelTalk()
        player.pause()
        leaveMade()
        startsFromFirst = true
        chat = AutoEditChat()
        if firstBase != nil, hasHandEdits {
            chat.say(greeting)
            chat.say(String(localized: "手で直した所は、作り直しになります。"))
        }
        settings = startSettings()
        used.settings = settings
    }

    /// 「キャンセル」
    private func stop() {
        if quickTask != nil {
            cancelTalk()
            chat.say(String(localized: "キャンセルしました。"))
            // やめるのは、その場の直しだけ。先に選んでもらっていた頼みは、もう一度選んでもらう
            if let open = waitingWish {
                waitingWish = nil
                askAgain(open)
            } else {
                settle()
            }
        } else if quickWork != nil {
            // 元の動画を読み込んでいるところ(まだ何も変えていない)
            cancelTalk()
            isConfirming = false
            chat.say(String(localized: "キャンセルしました。"))
            forgetWish()
        } else if buildID != nil, analysis.isRunning {
            // 送ったあとは、止めてもポイントを使う
            if balanceBefore != nil, !isPaid {
                confirmsStop = true
            } else {
                stopBuild(close: false)
            }
        }
    }

    // MARK: 頼みを読む

    /// 送った頼みが、まだ動画になっていないか(続けて書いたら、前の頼みに足す)
    private var isPending: Bool {
        switch chat.stage {
        case .offer, .trouble: return true
        case .start, .reading, .working, .result: return false
        }
    }

    /// AI に頼むか、作り直してよいかを、選んでもらっているところか(止まった・作れなかったあとは含めない)
    private var isChoosing: Bool {
        switch chat.stage {
        case .offer, .trouble(.points, _), .trouble(.signIn, _): return true
        default: return false
        }
    }

    private var checkpoint: Checkpoint {
        Checkpoint(settings: settings, orderSummary: orderSummary,
                   lengthIsExplicit: lengthIsExplicit, lengthPickedByHand: lengthPickedByHand)
    }

    /// 作らずに終わった頼みの分を、設定から外す
    private func dropPending() {
        wasStopped = false
        forgetSaidStyle()
        forgetAnswer()
        photosOnly = false
        guard let point = beforeWish else { return }
        beforeWish = nil
        if let picked = point.trend, trend == picked.used {
            trend = picked.before
        } else if let title = point.title, trend.title == title.used {
            trend.title = title.before
        }
        settings = point.settings
        orderSummary = point.orderSummary
        lengthIsExplicit = point.lengthIsExplicit
        lengthPickedByHand = point.lengthPickedByHand
    }

    /// 何も頼んでいないときの設定
    private func startSettings() -> AutoEditSettings {
        if let pattern = activeVideoPattern {
            return VideoPatternRules.settings(pattern: pattern, footage: sourceTotal, vertical: isVerticalProject)
        }
        var plain = Self.freshSettings
        // タイトルが空ならスタイルの既定のタイトル(「ある日の記録」など)を使う。
        // クリップ名は写真アプリの元のファイル名(IMG_1234 など)なので、初期値には入れない
        if project.audio.bgmURL == nil { plain.useBGMBeats = false }
        plain.targetDuration = automaticTarget
        return plain
    }

    /// 新しく作る(最初・作り方を選び直したとき・はじめから作り直すとき)。
    /// preset: 押すだけの頼みの設定(文としては読み取らない)
    /// style: 文で頼まれた、作り方の選び直し
    private func begin(_ wish: String, style asked: StyleWish? = nil, preset: ((inout AutoEditSettings) -> Void)? = nil) {
        // できあがりへの直しを選んでもらっている間に、作り方を選んだときも、その直しを黙って捨てない
        let continues = isPending && !round.isRedo
        // 作り方が替わったら、前に書いた頼みも、新しい作り方の設定の上に、順に読み直す(長さなどは、あとに書いた方になる)
        let rereads = continues && preset == nil && (round.isChange || asked != nil || activeTrend != talk.trend)
        let adds = continues && !rereads && !round.isChange
        // できあがりへの直しとして読んであった頼み。「10秒短くして」の長さや「最初の5秒」は、いまの動画のものなので、読み直さない
        let open = rereads && round.isChange ? round : nil
        // 前に送った文は、1 つずつ読む。まとめて読むと、「曲なしで」のあとの「やっぱり曲を付けて」などが分からなくなる。
        // いま書いた文は、改行してあっても、分けずに読む(前後の関係が分かるように。1 つ読むたびに、端末の中の AI に聞く)
        let earlier = rereads && open == nil ? AutoEditTalk.lines(of: round.wish) : []
        let wishes = (earlier.count > 4 ? [round.wish] : earlier) + (wish.isEmpty ? [] : [wish])
        cancelTalk()
        player.pause()
        usesAI = false
        if adds {
            forgetAnswer()
            round.wish = [round.wish, wish].filter { !$0.isEmpty }.joined(separator: "\n")
            // シートで同じ作り方をもう一度選んだときも、キャンセルしたら、できあがりの作り方に戻す
            if showsMade, saidStyle == nil, changesStyle, beforeWish?.trend == nil { beforeWish?.trend = (before: used.trend, used: trend) }
        } else {
            dropPending()
            // キャンセルしたら、できあがりの設定に戻す(前は、「1分以内で」などの、先に頼んだことを忘れていた)
            var before = checkpoint
            if let asked { choose(asked) }
            if showsMade {
                // 会話で付けたタイトルは、作り方を選んでも、始まりに出す
                if activeTrend != nil, trend.title.isEmpty, settings.addTitleCard {
                    before.title = (before: trend.title, used: settings.titleText)
                    trend.title = settings.titleText
                }
                // できあがりの設定ではなく、何も頼んでいないときの設定から(「こだわり設定」で変えた所はそのまま)
                settings = manualChanges.reduce(startSettings()) { $0.takingChanges(from: $1.previous, to: $1.current) }
                lengthIsExplicit = !settings.automaticLength
                // カードで選んだ作り方は、キャンセルしたら、できあがりの作り方に戻す
                // (前は、次の「もう少し短く」で、全部がその作り方になった)
                if asked == nil, changesStyle { before.trend = (before: used.trend, used: trend) }
            }
            beforeWish = before
            let all: [String] = [open?.wish ?? ""] + wishes
            round = Round(wish: all.filter { !$0.isEmpty }.joined(separator: "\n"))
            reading = AutoEditOrder.Reading()
            orderSummary = []
        }
        round.startsOver = showsMade || startsFromFirst || activeTrend != nil
        talk = AutoEditTalk(request: round.wish)
        talk.trend = activeTrend
        talk.initialRequest = round.wish
        chat.stage = .reading
        talkTask = Task { @MainActor in
            if round.startsOver { await loadFirst() }
            guard !Task.isCancelled else { return }
            if !adds, let style = activeTrend {
                // 先に作り方の設定を入れて、書いてくれた文で上書きする
                settings = style.applying(to: settings, keeping: manualChanges.map { (previous: $0.previous, current: $0.current) })
            }
            if settings.automaticLength { settings.targetDuration = automaticTarget }
            var found = AutoEditOrder.Reading()
            if lengthPickedByHand {
                round.stated = settings.targetDuration
                // 選んだ長さをやめたら、文で頼まれた長さにする
                let made = showsMade ? CompositionBuilder.playbackDuration(for: project.snapshot()) : nil
                round.typed = AutoEditTalk.askedLength(in: round.wish, current: automaticTarget, footage: sourceTotal) { line in
                    AutoEditTalk.firstLength(line, automatic: automaticTarget, footage: sourceTotal, made: made)
                }
            }
            if let preset {
                preset(&settings)
                lengthIsExplicit = !settings.automaticLength
                if lengthIsExplicit { round.stated = settings.targetDuration }
            } else {
                if let open {
                    if !open.wish.isEmpty {
                        let next = await read(open.wish, wasChange: true)
                        guard !Task.isCancelled else { return }
                        found.addMissed(next)
                    }
                    takeLength(of: open)
                }
                // 「短めに」「半分に」: 数字で言っていなければ、おまかせの長さから決める。できあがりがあれば、いまの動画の長さから
                // (前は、30 秒のできあがりへの「スノボ風にして、5秒短くして」が、2 分の元の動画から 5 秒短い長さになった)
                let made = showsMade ? CompositionBuilder.playbackDuration(for: project.snapshot()) : nil
                for wish in wishes {
                    let (length, wasAutomatic, most) = (settings.targetDuration, settings.automaticLength, settings.most)
                    let next = await read(wish)
                    guard !Task.isCancelled else { return }
                    found.addMissed(next)
                    if !lengthPickedByHand, takeLastLength(of: wish, length: wasAutomatic ? nil : length, most: most, made: made) { continue }
                    if !lengthPickedByHand, !wasAutomatic, let limit = AutoEditTalk.ceiling(in: wish),
                       AutoEditTalk.AskedLength(length: length, stated: round.stated, most: most).fits(under: limit, wish) {
                        settings.targetDuration = length
                        settings.limit(to: limit)
                        continue
                    }
                    if !settings.automaticLength, wasAutomatic || settings.targetDuration != length {
                        round.stated = AutoEditTalk.saysLimit(wish) ? nil : settings.targetDuration
                    } else if !wasAutomatic, !lengthPickedByHand,
                              let changed = AutoEditTalk.followUpLength(wish, current: length > 0 ? length : sourceTotal, footage: sourceTotal),
                              changed != length {
                        // 「30秒で」のあとの「もっと短く」「10秒長く」は、頼まれた長さから数える
                        settings.targetDuration = changed
                        if let most, changed > 0, changed <= most + 0.04 { settings.limit(to: most) }
                        round.stated = nil
                    }
                    if settings.automaticLength,
                       let length = AutoEditTalk.firstLength(wish, automatic: automaticTarget, footage: sourceTotal, made: made) {
                        settings.targetDuration = length
                        settings.automaticLength = false
                        lengthIsExplicit = true
                    }
                }
                if let made {
                    let wantsLonger = wishes.contains(where: AutoEditTalk.wantsLonger) || AutoEditTalk.wantsLonger(open?.wish ?? "")
                    takeUsedLength(made: made, wantsLonger: wantsLonger)
                }
            }
            guard !Task.isCancelled else { return }
            decide(found)
        }
    }

    /// 作り方を替えても、先に頼まれた長さは守る(「20秒で」のあとの「スケボー風にして」)。made: いまの長さ。
    /// 「スケボー風にして、30秒以内で」のように上限だけを言われて、もう収まっているときも、長くはしない(前は、30 秒近くまで長くしていた)
    private func takeUsedLength(made: Double, wantsLonger: Bool) {
        let asked = AutoEditTalk.AskedLength(length: settings.targetDuration, stated: round.stated, most: settings.most)
        let isLimit = !settings.automaticLength && !lengthPickedByHand && asked.isLimitOnly
        let fits = isLimit && !wantsLonger && made <= (asked.most ?? 0) + 0.04
        guard settings.automaticLength || fits else { return }
        let most = settings.most ?? used.settings.most
        if !used.settings.automaticLength, used.settings.targetDuration > 0 {
            settings = settings.withLength(of: used.settings)
            // 「20秒で」と頼まれた動画は、作り方を替えても、ちょうど 20 秒にする
            let length = settings.targetDuration
            let isExact = used.settings.most == nil && length == length.rounded()
            round.stated = isExact && length <= (most ?? .infinity) + 0.04 ? length : nil
        } else if fits {
            settings.automaticLength = true
            settings.targetDuration = automaticTarget
        }
        settings.limit(to: most)
        lengthIsExplicit = !settings.automaticLength
    }

    /// 改行して続けて書いた頼みの長さは、1 行ずつ数える(「30秒で」の次の行の「5秒短くして」は 25 秒)。戻り値: 長さを決めたか。
    /// length・most: その前に頼まれていた長さ
    private func takeLastLength(of wish: String, length: Double?, most: Double?, made: Double?) -> Bool {
        guard AutoEditTalk.lines(of: wish).count > 1 else { return false }
        let before = AutoEditTalk.AskedLength(length: length, stated: round.stated, most: most)
        let asked = AutoEditTalk.askedLength(in: wish, current: automaticTarget, footage: sourceTotal, after: before) { line in
            AutoEditTalk.firstLength(line, automatic: automaticTarget, footage: sourceTotal, made: made)
        }
        guard asked != before, let goal = asked.length else { return false }
        settings.targetDuration = goal
        settings.automaticLength = false
        if let most = asked.most { settings.limit(to: most) }
        lengthIsExplicit = true
        round.stated = asked.stated
        return true
    }

    /// できあがりに頼まれていた長さとテンポを、新しく作るときにも使う
    private func takeLength(of open: Round) {
        if let length = open.length {
            settings.targetDuration = length
            settings.automaticLength = false
            lengthIsExplicit = true
            round.stated = open.stated
        }
        if let most = open.most { settings.limit(to: most) }
        switch open.remake?.change ?? open.quick {
        case .faster: settings.pace = .fast
        case .slower: settings.pace = .slow
        default: break
        }
    }

    /// できあがりを直す。その場で終わる直しは先に済ませて、残りだけを作り直しに回す。
    /// isRest: その残りか。remake: その場では直せなかったもの。
    /// open: 選んでもらっていた頼みに足して、もう一度選んでもらうとき(「10秒短くして」は、頼まれたときに数えた長さのまま)
    private func change(_ wish: String, isRest: Bool = false, remake: Remake? = nil, open: Round? = nil) {
        let split = AutoEditChat.split(wish, tightens: settings.cutNonSpeech)
        if !isRest { keep(split.keepTimes) }
        if !split.actions.isEmpty, open == nil {
            fix(split.actions, rest: split.rest)
            return
        }
        // 「字幕は消さないで」だけなら、することは無い(AI に頼むところなら、その頼みに足す)
        if open == nil, split.leaves, split.rest.isEmpty, !isPending, picks.isEmpty {
            chat.say(String(localized: "そのままにします。"))
            forgetWish()
            return
        }
        let adds = isPending && round.isChange && !round.isRedo
        cancelTalk()
        usesAI = false
        let present = project.snapshot()
        let current = CompositionBuilder.playbackDuration(for: present)
        let footage = max(current, firstBase.map { CompositionBuilder.playbackDuration(for: $0) } ?? 0)
        // 選んでもらっている頼みがあれば、その続き: 「30秒にして、弟の技だけ使って」のあとの「5秒短くして」は 25 秒
        // (前は、いまの動画の長さから数えていた)
        let earlier = open ?? (adds ? round : nil)
        let before = earlier?.asked ?? AutoEditTalk.AskedLength()
        let said = AutoEditTalk.askedLength(in: wish, current: current, footage: footage, after: before)
        let asked = said == before ? nil : said.length
        let most = said.most.map { max(5, $0) }
        // 「2分以内にして」で、もう 2 分より短い: 長くはしない(前は、2 分まで長くしていた)。これから作り直すときの上限にする。
        // 先に「40秒にして」と、いまより長く頼まれていたら、その上限まで
        let isLimit = said == before ? (before.length == nil || before.isLimitOnly) : said.isLimitOnly
        let asksMore = !before.isLimitOnly && before.length.map { $0 <= 0 || $0 > current + 0.04 } == true
        let wantsLonger = asksMore || AutoEditTalk.wantsLonger(wish) || AutoEditTalk.wantsLonger(earlier?.wish ?? "")
        let isWithin = most.map { current <= $0 + 0.04 } == true
        let fits = isLimit && isWithin && !wantsLonger
        if open == nil, fits, let most, remake == nil, !isPending, picks.isEmpty,
           AutoEditOrder.parts(wish).allSatisfy(AutoEditOrder.onlyLength) {
            dropPending()
            remember(most: most)
            if !isRest { chat.say(String(localized: "もう、そうしてあります。")) }
            forgetWish()
            return
        }
        // 言い直していなければ、先に頼まれた長さのまま
        var length = (fits ? nil : asked) ?? remake?.length ?? (asked == nil ? before.length : nil)
        // 「30秒以内で」を選んでもらっている間に「もう少し短く」して、もう収まっているときも、30 秒まで長くはしない
        if fits, remake?.change.addsFootage != true, let goal = length, goal <= 0 || goal > current + 0.04 { length = nil }
        if let most, let goal = length, goal > most { length = most }
        let stated = asked != nil && length == asked ? said.stated : (length != nil && length == before.length ? before.stated : nil)
        let whole = [open?.wish ?? "", wish].filter { !$0.isEmpty }.joined(separator: "\n")
        /// 読む文に、長さが書いてあるか(先に決まっていた長さだけなら、「もっとエモくして」を読み取れたことにしない)
        let saysLength = asked != nil
            || open.map { AutoEditTalk.askedLength(in: $0.wish, current: current, footage: footage).length != nil } == true
        if adds {
            forgetAnswer()
            round.wish = [round.wish, wish].filter { !$0.isEmpty }.joined(separator: "\n")
            // 元の動画から作り直すか・手で直した所が消えるかは、足した頼みと合わせて、もう一度決める
            round.startsOver = false
            round.knowsLoss = false
            round.quick = nil
            round.asked = AutoEditTalk.AskedLength(length: length, stated: stated, most: most)
            if asked != nil { dropPickedLength() }
        } else {
            let picked = lengthPickedByHand ? min(settings.targetDuration, most ?? .infinity) : nil
            let typed = length == nil && picked != nil ? AutoEditTalk.AskedLength(most: most) : open?.typed
            startChange(Round(wish: whole, isChange: true, startsOver: remake?.startsOver ?? false, length: length ?? picked,
                              stated: length == nil ? picked : stated, most: most, remake: remake, typed: typed))
            if asked != nil { dropPickedLength() }
            if whole.isEmpty { round.quick = remake?.change }
            if remake?.change == .faster { settings.pace = .fast }
            if remake?.change == .slower { settings.pace = .slow }
        }
        // 何も書かずに送っても、選んでもらっている頼みは、AI に渡す(前は、ポイントを使って、その頼みの入っていない動画ができた)
        talk = followUp(round.wish.isEmpty ? remake?.change.label ?? "" : round.wish)
        chat.stage = .reading
        talkTask = Task { @MainActor in
            var found = AutoEditOrder.Reading()
            if !whole.isEmpty { found = await read(whole, saysLength: saysLength) }
            guard !Task.isCancelled else { return }
            if wantsCutTalkBack { round.startsOver = true }
            decide(found)
        }
    }

    /// 「1分以内に」と言われて、もう収まっているとき: 動画は変えずに、このあとの直しで超えないようにする
    private func remember(most: Double) {
        settings.limit(to: most)
        used.settings.limit(to: most)
        project.autoEditReport?.recipe?.settings.limit(to: most)
    }

    /// 「30秒にして」と言われて、もうその長さのとき: 動画は変えずに、あとで作り方を替えても、その長さにする
    private func remember(length: Double) {
        guard used.settings.automaticLength, length > 0 else { return }
        settings = settings.lasting(length)
        used.settings = used.settings.lasting(length)
        if let kept = project.autoEditReport?.recipe?.settings { project.autoEditReport?.recipe?.settings = kept.lasting(length) }
        lengthIsExplicit = true
    }

    /// できあがりへの、新しい直しを始める
    private func startChange(_ next: Round) {
        dropPending()
        beforeWish = checkpoint
        round = next
        reading = AutoEditOrder.Reading()
        orderSummary = []
        // 前の「BGM なし」や曲の選び方を、いまの曲に当てはめない
        let present = project.snapshot()
        settings.wantsMusic = EditMusic.hasMusic(present)
        if present.audio.bgmURL == nil { settings.useBGMBeats = false }
        round.before = settings
    }

    /// 「最初の5秒は切らないで」: いまの動画のその所を、これからの直しで切らない
    private func keep(_ times: [AutoEditChat.Cut]) {
        let present = project.snapshot()
        let scenes = AutoEditChat.hints(for: times, in: present, keeps: true)
        guard !scenes.isEmpty else { return }
        keeps = AutoEditScenes.merged(keeps + scenes)
        used.keeps = AutoEditScenes.merged(used.keeps + scenes)
        // その場で短くするとき(AutoEditQuickEditor)は、記録の方を見る
        guard let report = project.autoEditReport, let recipe = report.recipe, let original = report.original.first else { return }
        project.autoEditReport?.recipe?.keeps = AutoEditScenes.merged(recipe.keeps + VM3Keep.rebase(scenes, from: present, to: original))
    }

    /// 切ってある言い直しや無言の所を、残すように頼まれたか(いまの動画にはもう無いので、元の動画から作り直す)
    private var wantsCutTalkBack: Bool {
        guard let before = round.before, first != nil, let report = project.autoEditReport else { return false }
        // 2 回目からの記録には、前の回に切った所が無い
        let isFirstRound = report.original.first?.clips == report.firstOriginal?.clips
        let cut = Set(report.reasons.compactMap(\.kind))
        func isBack(_ switchOn: KeyPath<AutoEditSettings, Bool>, _ kinds: Set<String>) -> Bool {
            before[keyPath: switchOn] && !settings[keyPath: switchOn] && !(isFirstRound && cut.isDisjoint(with: kinds))
        }
        return isBack(\.cutRetakes, ["retake"]) || isBack(\.cutNonSpeech, ["silence", "thinking"]) || isBack(\.cutLookups, ["lookup"])
    }

    /// 直しのときに AI に渡す文(前に作ったときの頼みに足す)
    private func followUp(_ wish: String) -> AutoEditTalk {
        let recipe = project.autoEditReport?.recipe
        var next = AutoEditTalk(request: wish)
        next.isFollowUp = true
        next.previousOrder = recipe?.order ?? ""
        next.initialRequest = recipe?.initialOrder ?? recipe?.order ?? ""
        return next
    }

    /// 書いた文を読み取って設定に入れ、AI に頼まないと伝わらないことなどを返す。saysLength: 直しの長さが書いてあるか。
    /// wasChange: できあがりへの直しだった文を、新しく作る頼みとして読むか(長さは takeLength、残す所は keeps に、もう入っている)
    private func read(_ wish: String, saysLength: Bool = false, wasChange: Bool = false) async -> AutoEditOrder.Reading {
        let before = orderSummary
        let title = (text: settings.titleText, isShown: settings.addTitleCard)
        let isMeasured = round.isChange || wasChange
        // 直しの長さは followUpLength が決める(ほかの秒を、長さとして読めたことにしない)
        await interpret(wish, keepsLength: isMeasured || lengthPickedByHand, notesLength: !isMeasured)
        guard !Task.isCancelled else { return AutoEditOrder.Reading() }
        if round.isChange {
            // 直しのタイトルは、できあがりにかける(reading.title)
            settings.titleText = title.text
            settings.addTitleCard = title.isShown
        }
        var understood = orderSummary
        // 作り方を選んであるときは、「話を中心に」だけを足す(並べ方と雰囲気は作り方で決まっている)
        if !round.isChange, let purpose = AutoEditTalk.Purpose.inferred(from: wish), talk.trend == nil || purpose == .speech {
            settings = purpose.applying(to: settings)
            talk.inferredPurpose = purpose
            understood.append(purpose.label)
        }
        let leftBoard = used.trend.style?.board != nil || saidStyle?.before?.board != nil
        var found = AutoEditOrder.reading(wish, isChange: round.isChange, inClip: onlyClipID != nil, onBoard: talk.trend?.board != nil,
                                          leftBoard: leftBoard)
        // 1 つだけの頼みを、端末の中の AI が読み取れたとき
        if found.scenes.isEmpty, !understood.isEmpty || saysLength, AutoEditOrder.parts(wish).count == 1 { found.others = [] }
        reading.scenes += found.scenes
        reading.others += found.others
        reading.unsupported += found.unsupported
        if let captions = found.captions { reading.captions = captions }
        reading.touches += found.touches
        reading.cuts += found.cuts
        if !wasChange { reading.keepTimes += found.keepTimes }
        if found.title == .unclear, round.isChange {
            chat.say(Self.titleHint)
        } else if let wish = found.title {
            reading.title = wish
        }
        if found.wantsAI { reading.wantsAI = true }
        if found.changesSettings { reading.changesSettings = true }
        if found.changesMore { reading.changesMore = true }
        if found.wantsSong || (round.isChange && AutoEditOrder.wantsOtherSong(wish)) {
            reading.wantsSong = true
            settings.wantsMusic = true
        }
        orderSummary = before + understood.filter { !before.contains($0) }
        return found
    }

    /// 字幕・明るさ・切る時刻など、設定に入れない頼みがあるか
    private var changesAfter: Bool {
        reading.captions != nil || reading.title != nil || !reading.touches.isEmpty || !reading.cuts.isEmpty
    }

    /// 読み取った設定で作り直すことがあるか。
    /// 「笑っている所を多めに」の「笑って」だけを拾って、頼まれていない作り直しをしない
    private var changesSettings: Bool {
        reading.changesSettings || (!orderSummary.isEmpty && reading.unread.isEmpty)
    }

    /// 直しで頼まれたことが、もう全部入っているか(無料で作り直しても、同じ動画になる)
    private var isAlreadySo: Bool {
        guard round.isChange, !round.isRedo, !round.startsOver, round.quick == nil, round.length == nil, !round.wish.isEmpty, settings == round.before,
              !changesAfter, !reading.wantsSong, !reading.wantsAI, reading.keepTimes.isEmpty, reading.unread.isEmpty, picks.isEmpty,
              project.autoEditReport?.usedAI == false else { return false }
        // 「スケボー風にして」: もう、その作り方で作ってある
        let board = trend.style?.board
        return AutoEditOrder.parts(round.wish).allSatisfy {
            AutoEditOrder.onlySettings($0) || (board != nil && AutoEditOrder.board(in: $0, isChange: true) == board && AutoEditOrder.onlyAsksBoard($0))
        }
    }

    /// アプリだけで、頼みの一部でもかなえられるか
    private var canDoSomething: Bool {
        !round.isChange || changesSettings || round.length != nil || changesAfter || picks.contains { $0.kind != .style }
    }

    /// 読み終わったあと: アプリだけで作れるならすぐ作る。AI に頼まないと伝わらないことがあれば、選んでもらう
    private func decide(_ found: AutoEditOrder.Reading) {
        talkTask = nil
        if onlyClipID != nil, !lengthPickedByHand, AutoEditOrder.requestsAllFootage(round.wish) {
            chat.say(String(localized: "全部使うなら、このままで大丈夫です。"))
            forgetWish()
            return
        }
        // この画面ではできないこと・どこのことか分からないこと
        let outside = found.unsupported.count + found.unclear.count
        let nothing = found.scenes.isEmpty && found.others.count + outside == AutoEditOrder.parts(round.wish).count
        if outside == 0, let reply = AutoEditChat.reply(to: round.wish, isRead: !nothing) {
            chat.say(reply)
            // あいさつや質問だけなら、選んである作り方は、そのまま
            beforeWish?.trend = nil
            forgetWish()
            return
        }
        for name in found.unsupported {
            chat.say(AutoEditChat.outside(name))
        }
        for name in found.unclear { chat.say(AutoEditChat.unclear(name)) }
        if isAlreadySo {
            // もう切る設定なのに残っている「えー」などは、どこかを書いてもらう
            let left = AutoEditOrder.parts(round.wish).first(where: AutoEditOrder.cutsTalk)
            chat.say(left.map { AutoEditChat.unclear(AutoEditOrder.shortName($0)) } ?? String(localized: "もう、そうしてあります。"))
            let most = round.most
            forgetWish()
            if let most { remember(most: most) }
            return
        }
        let missed = reading.unread
        guard !missed.isEmpty || reading.wantsAI else {
            if round.isChange, !canDoSomething {
                if outside == 0 { chat.say(String(localized: "どこを直すか、もう少し書いてください。")) }
                forgetWish()
            } else if nothing || onlyClipID != nil, outside > 0, !round.isChange, !round.wish.isEmpty {
                // できないことだけを頼まれた: 黙って作り始めない(クリップ 1 つのときは、できたら閉じるので、先に読んでもらう)
                refreshOffer(withAI: false)
                chat.stage = .offer
            } else {
                makeFree()
            }
            return
        }
        refreshOffer()
        let names = AutoEditChat.quoted(missed)
        let asksScene = !reading.scenes.isEmpty
        if offer.price != nil {
            if missed.isEmpty {
                chat.say(String(localized: "AIで作るときは、ポイントを使います。"))
            } else {
                chat.say(asksScene ? String(localized: "\(names)は、AIに頼むと探せます。") : String(localized: "\(names)は、AIに頼むと伝わります。"))
            }
            if round.isChange, hasHandEdits {
                chat.say(String(localized: "手で直した所は、作り直しになります。"))
                // 無料で作るときも元の動画からなら、もう一度は言わない
                round.knowsLoss = round.startsOver
            }
            chat.stage = .offer
            return
        }
        if missed.isEmpty {
            chat.say(String(localized: "いまは、AIに頼めません。"))
        } else {
            chat.say(asksScene ? String(localized: "\(names)は、自動では探せません。") : String(localized: "\(names)は、自動では読み取れません。"))
        }
        if canAskAI, aiSource.clips.count > AICutEditor.maxClips, let reason = AICutError.tooManyClips.errorDescription { chat.say(reason) }
        if !round.isChange {
            chat.stage = .offer
        } else if canDoSomething {
            makeFree()
        } else {
            forgetWish()
        }
    }

    /// 何も作らないで終わる頼み
    private func forgetWish() {
        endWish()
        settle()
    }

    /// いまの頼みを、終わりにする
    private func endWish() {
        dropPending()
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
    }

    /// 会話を、いまできることの所へ戻す
    private func settle() {
        if showsMade {
            refreshResult()
            chat.showResult()
        } else {
            chat.hideResult()
            chat.stage = .start
        }
    }

    /// できあがったあとに、手で直した・足したものがあるか(元の動画から作り直すと消える)
    private var hasHandEdits: Bool { HandEdits.exist(in: project.snapshot()) }

    // MARK: 元の動画

    /// おまかせ編集をかける前の動画(どの回もかける前のもの)。
    /// あとから足した動画があるとき・ファイルが見つからないときは nil(いまの動画から作る)
    private var first: ProjectSnapshot? {
        guard onlyClipID == nil, !lostFirst, let original = project.autoEditReport?.firstOriginal,
              TrendFinisher.canRestart(from: original, present: project.clips) else { return nil }
        return original
    }

    private func refreshFirstBase() {
        firstBase = first.map {
            TrendFinisher.restart(from: $0, present: project.snapshot(), added: project.autoEditReport?.additions, next: trend.style)
        }
    }

    /// 元の動画を使えるようにする。切った場面だけで使う写真ライブラリの動画は、作品を開いたときには読み込んでいない
    private func loadFirst() async {
        guard let original = first, let report = project.autoEditReport else {
            refreshFirstBase()
            return
        }
        await loadVideos(of: original, in: report)
        guard !Task.isCancelled else { return }
        if let loaded = first, loaded.clips.contains(where: { ProjectStore.isMissingMedia($0) }) {
            lostFirst = true
            chat.say(String(localized: "元の動画が見つからないので、いまの動画から作ります。"))
        }
        refreshFirstBase()
    }

    /// 切った場面を戻せるように、その動画を読み込む
    private func loadCutVideos() async {
        guard let report = project.autoEditReport, let original = report.original.first else { return }
        await loadVideos(of: original, in: report)
    }

    /// iCloud にあるときは時間がかかるので、何をしているかを出して、止められるようにする
    private func loadVideos(of original: ProjectSnapshot, in report: AutoEditReport) async {
        let missing = AutoEditReport.videosToLoad(in: original)
        guard !missing.isEmpty else { return }
        let stage = chat.stage
        quickWork = AutoEditChatWork(text: String(localized: "元の動画を読み込んでいます…"))
        chat.stage = .working
        let fresh = await report.loadingVideos(missing)
        guard !Task.isCancelled else { return }
        quickWork = nil
        chat.stage = stage
        guard let fresh, let current = project.autoEditReport, let merged = current.replacingLoadedOriginal(from: fresh) else { return }
        project.autoEditReport = merged
    }

    /// 直しのために元の動画から作り直すときの元: 切る前の動画に、いまの曲・字幕の見た目・画面の形・案件の約束を入れたもの
    private var firstForChange: ProjectSnapshot? {
        guard let first else { return nil }
        let present = project.snapshot()
        var base = EditMusic.copyTracks(from: present, into: first)
        base.canvas = present.canvas
        base.subtitleStyle = present.subtitleStyle
        base.sponsorBrief = present.sponsorBrief
        // 消した字幕を、作り直しで出さない
        if present.subtitles.isEmpty { base.subtitles = [] }
        return base
    }

    /// いまの動画から作るときの元: 前の回に足したもの(文字・色・泡の音など)を外したもの。外すものが無ければ nil
    private var presentWithoutAdditions: ProjectSnapshot? {
        guard let added = project.autoEditReport?.additions else { return nil }
        let present = project.snapshot()
        // 新しい文字を出さないなら、自分で直した文字は残す
        let hasNoTitle = trend.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let plain = TrendFinisher.removing(added, from: present, next: trend.style, keepsEditedOpening: hasNoTitle)
        return plain == present ? nil : plain
    }

    /// AI に見せる動画
    private var aiSource: ProjectSnapshot {
        if round.isChange { return firstForChange ?? project.snapshot() }
        return source
    }

    /// これから作る元の動画と、その設定
    private func makeJob(ai: Bool) -> Job {
        let present = project.snapshot()
        if !round.isChange {
            if round.startsOver, let firstBase { return rebuild(from: firstBase, settings: settings, present: present) }
            let base = (activeTrend == nil ? nil : presentWithoutAdditions) ?? present
            return Job(source: base, settings: settings, keeps: VM3Keep.rebase(keeps, from: present, to: base))
        }
        var wanted = settings
        if let length = round.length {
            wanted.targetDuration = length
            wanted.automaticLength = false
            // 長さを数字で言い直すまでは、「1分以内で」と頼まれた長さを守る
            if round.stated == nil, let most = settings.most, length <= most + 0.04 { wanted.limit(to: most) }
        } else if !round.isRedo, !round.startsOver {
            // 言われたこと以外は変えない(長さも、いまの長さから始める)
            wanted.targetDuration = max(5, CompositionBuilder.totalDuration(for: present).rounded())
            wanted.automaticLength = false
        }
        if let most = round.most { wanted.limit(to: most) }
        let base = firstForChange
        guard ai || (round.startsOver && base != nil) else {
            // 無料の直しは、いまの動画をもとに、手で直した所を守る
            wanted.planHints = nil
            wanted.addTitleCard = false
            return Job(source: present, settings: wanted, keeps: keeps, protected: present)
        }
        var job = Job(source: present, settings: wanted, keeps: keeps)
        if let base {
            job = rebuild(from: base, settings: wanted, present: present)
            job.looks = project.autoEditReport?.recipe?.looks ?? []
        }
        if ai, !round.isRedo { job.current = AutoEditChat.presentCut(present.clips, in: job.source.clips) }
        return job
    }

    /// 元の動画 base から作り直す。あとから手で付けたモザイクは、同じ絵の所に写しておく(隠した顔を、出したり AI に見せたりしない)
    private func rebuild(from base: ProjectSnapshot, settings: AutoEditSettings, present: ProjectSnapshot) -> Job {
        let source = first.map { MosaicCarry.keepHidden(in: base, original: $0, present: present) } ?? base
        return Job(source: source, settings: settings, keeps: VM3Keep.rebase(keeps, from: present, to: source),
                   checkHint: MosaicCarry.checkHint(before: base.textClips, after: source.textClips))
    }

    // MARK: できあがり

    /// できあがりの設定から続ける。keepsPick: カードで選んだだけで、まだ送っていない作り方は、入力欄の文と同じで、消さない
    private func adoptRecipe(keepsPick: Bool = false) {
        guard let report = project.autoEditReport, let recipe = report.recipe else { return }
        let picked = keepsPick && changesStyle ? trend : nil
        settings = recipe.settings
        trend = recipe.trendPick
        saidStyle = nil
        let scenes = AutoEditScenes.merged(recipe.keeps + (recipe.restoredKeeps ?? []))
        keeps = report.original.first.map { VM3Keep.rebase(scenes, from: $0, to: project.snapshot()) } ?? []
        manualChanges = []
        orderSummary = []
        beforeWish = nil
        lengthIsExplicit = !settings.automaticLength
        lengthPickedByHand = false
        used = Used(trend: trend, keeps: keeps, settings: settings)
        if let picked { trend = picked }
    }

    /// 作る前の動画に戻ったとき: また最初から頼めるようにする
    private func leaveMade() {
        showsMade = false
        startsFromFirst = false
        result = nil
        forgetAnswer()
        beforeWish = nil
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
        trend = TrendPick()
        saidStyle = nil
        keeps = []
        manualChanges = []
        orderSummary = []
        lengthIsExplicit = false
        lengthPickedByHand = false
        refreshFirstBase()
        settings = startSettings()
        used = Used(settings: settings)
    }

    private func refreshResult() {
        let present = project.snapshot()
        let report = project.autoEditReport
        let after = CompositionBuilder.playbackDuration(for: present)
        let original = report?.firstOriginal ?? report?.original.first
        var card = AutoEditChatResult(before: original.map { CompositionBuilder.playbackDuration(for: $0) } ?? after, after: after)
        card.rows = AutoEditChat.rows(report?.requests ?? [])
        card.moments = Array((report?.shownMoments(in: present) ?? []).prefix(2))
        card.cuts = report?.cutScenes(current: present.clips).count ?? 0
        card.doubts = report?.openDoubts(in: present).count ?? 0
        card.canUndo = history.canUndo && history.steps > stepsAtOpening
        if canAskAI, report?.usedAI == false {
            let base = firstForChange ?? present
            if base.clips.count <= AICutEditor.maxClips {
                redoPoints = points(for: base, settings: adding(VM3Keep.rebase(keeps, from: present, to: base), to: settings, for: base))
                card.aiPrice = priceText(redoPoints, for: base)
            }
        }
        result = card
    }

    /// その場の直しや「くわしい結果」での変更のあと、残す場面などを、いまの動画に合わせる
    private func follow(from before: ProjectSnapshot) {
        HandEdits.settle(project, from: before)
        noteSong(before)
        // 短く・長くした長さとテンポは、次に作るときにも使う(前は、そのあと AI で作り直すと、頼む前の長さに戻っていた)
        if let old = before.autoEditReport?.recipe?.settings, let new = project.autoEditReport?.recipe?.settings, old != new {
            let present = settings
            settings = present.takingChanges(from: old, to: new)
            // 自分で選んだ長さ(まだ作っていないもの)は、そのまま
            if lengthPickedByHand { settings = settings.withLength(of: present) }
            lengthIsExplicit = !settings.automaticLength
            used.settings = used.settings.takingChanges(from: old, to: new)
            if var point = beforeWish {
                point.settings = point.settings.takingChanges(from: old, to: new)
                point.lengthIsExplicit = !point.settings.automaticLength
                beforeWish = point
            }
        }
        let now = project.snapshot()
        keeps = VM3Keep.rebase(keeps, from: before, to: now)
        used.keeps = VM3Keep.rebase(used.keeps, from: before, to: now)
        refreshFirstBase()
        onApplied(nil)
    }

    private func openReport() {
        player.pause()
        beforeReport = project.snapshot()
        showsReport = true
    }

    private func refreshAfterReport() {
        guard let before = beforeReport else { return }
        beforeReport = nil
        guard project.snapshot() != before else { return }
        follow(from: before)
        // 戻した場面は、次に作り直しても残す
        if let report = project.autoEditReport, let original = report.original.first, let restored = report.recipe?.restoredKeeps {
            let scenes = VM3Keep.rebase(restored, from: original, to: project.snapshot())
            keeps = AutoEditScenes.merged(keeps + scenes)
            used.keeps = AutoEditScenes.merged(used.keeps + scenes)
        }
        if showsMade { refreshResult() }
        // 戻した場面で話していることにも、字幕を付ける
        let added = TrendFinisher.uncaptioned(in: project.snapshot(), since: before)
        guard !added.isEmpty, quickTask == nil, !analysis.isRunning, chat.stage == .result else { return }
        player.pause()
        quickTask = Task { @MainActor in
            await addCaptions(to: added)
            guard !Task.isCancelled else { return }
            quickTask = nil
            quickWork = nil
            settle()
        }
    }

    // MARK: その場で終わる直し

    /// できあがりを、その場で直す。選んでもらっている頼みがあれば、黙って捨てない:
    /// できあがりへの直しなら、終わったら、もう一度選んでもらう。新しく作る頼み・作れなかった頼みなら、文を入力欄に戻す。
    /// rest: 同じ文にあった、作り直しに回す頼み
    private func fix(_ actions: [AutoEditChat.Action], rest: String = "") {
        let open = round
        // 元に戻す・書き出すなどは、いまの動画から離れること
        let leaves = actions.contains { [.undo, .export, .cuts, .restart].contains($0) }
        let canAsk = open.isChange && isChoosing && !leaves
        // 「もう少し長く」だけを選んでもらっているときに「もう少し短く」と頼まれたら、そちらにする
        let isQuick = actions.contains { if case .quick = $0 { return true } else { return false } }
        let hasWish = !open.wish.isEmpty || (open.waiting != nil && !isQuick)
        let waits = isPending && !wasStopped && !open.isRedo && hasWish
        if waits, actions == [.thanks], rest.isEmpty {
            chat.say(String(localized: "ありがとうございます。"))
            return
        }
        let asksAgain = waits && canAsk
        if waits, !asksAgain {
            returnToField(open)
            // カードで選んだ作り方も、選んだまま
            if !open.isChange { beforeWish?.trend = nil }
        }
        endWish()
        waitingWish = asksAgain ? open : nil
        guard asksAgain else {
            perform(actions, next: rest.isEmpty ? nil : { change(rest, isRest: true, remake: $0) })
            return
        }
        perform(actions) { left in
            waitingWish = nil
            if let left, rest.isEmpty {
                // 「もう少し短く」は、その場でできなければ、すぐ作り直す。選んでもらっていた文は、入力欄に戻す
                returnToField(open, except: left.change)
                make(left)
            } else {
                askAgain(open, rest: rest, left: left)
            }
        }
    }

    /// 選んでもらっていた頼みを、もう一度選んでもらう。left: いま頼まれて、その場ではできなかったもの
    private func askAgain(_ open: Round, rest: String = "", left: Remake? = nil) {
        var again = left ?? open.waiting
        if left == nil, let length = open.length { again?.length = length }
        change(rest, isRest: true, remake: again, open: open)
    }

    /// 選んでもらっていた頼みの文を、入力欄に戻す(書きかけの文があれば、その前に)。except: これからするので、書かなくてよいもの
    private func returnToField(_ open: Round, except change: AutoEditTalk.QuickChange? = nil) {
        let quick = open.waiting.flatMap { $0.change == change ? nil : $0.change.label } ?? ""
        orderText = [quick, open.wish, orderText].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// 順に行う(どれも無料で、「元に戻す」で 1 つずつ戻せる)。seconds: 長くする秒数。
    /// next: そのあとに続けて作り直すとき(渡すのは、その場では直せなかったもの)
    private func perform(_ actions: [AutoEditChat.Action], seconds: Double? = nil, next: ((Remake?) -> Void)? = nil) {
        guard quickTask == nil, !analysis.isRunning else { return }
        player.pause()
        chat.stage = .reading
        quickTask = Task { @MainActor in
            var left: Remake?
            for action in actions {
                guard !Task.isCancelled else { return }
                switch action {
                case .undo: undo()
                case .quick(let change):
                    guard let found = await adjust(change, seconds: seconds) else { continue }
                    // 「短く、テンポよく」のどちらもできなかったときは、短い方の長さで
                    left = Remake(change: found.change, length: min(found.length, left?.length ?? found.length),
                                  startsOver: found.startsOver || left?.startsOver == true)
                case .tighten(let wish): _ = await adjust(.faster, seconds: nil, wish: wish)
                case .captions: await addCaptions()
                case .noCaptions: removeCaptions()
                case .cut(let cut): cutOut(cut)
                case .touch(let touch):
                    if touch == .clean(nil) { await SoundKindFinder.learn(project.clips) }
                    guard !Task.isCancelled else { return }
                    change(touch)
                case .title(let wish): changeTitle(wish)
                case .song(let mood): await changeSong(mood)
                case .noSong: removeSong()
                case .previousSong: returnSong()
                case .thanks: chat.say(String(localized: "ありがとうございます。"))
                case .cuts, .export, .restart: break
                }
            }
            guard !Task.isCancelled else { return }
            quickTask = nil
            quickWork = nil
            if let next {
                // 続けて選んでもらう間も、できあがりの長さなどを、いまの動画に合わせておく
                if showsMade { refreshResult() }
                next(left)
                return
            }
            if let left {
                make(left)
                return
            }
            settle()
            // ほかの画面へ移る頼みは、最後に
            if actions.contains(.export) {
                export()
            } else if actions.contains(.restart) {
                restart()
            } else if actions.contains(.cuts) {
                openReport()
            }
        }
    }

    private func undo() {
        guard history.canUndo, history.steps > stepsAtOpening else {
            chat.say(String(localized: "これ以上は戻せません。"), as: .trouble)
            return
        }
        history.undo(project)
        onApplied(nil)
        player.seek(to: 0)
        chat.say(String(localized: "元に戻しました。"))
        if project.autoEditReport?.recipe == nil {
            let picked = changesStyle ? trend : nil
            leaveMade()
            if let picked {
                trend = picked
                if settings.automaticLength { settings.targetDuration = automaticTarget }
                refreshFirstBase()
            }
        } else {
            adoptRecipe(keepsPick: true)
            refreshFirstBase()
        }
    }

    /// 技を並べて作った動画(スケボー・スノボ)か。長さやテンポは、いまの動画を詰めたり、のばしたりせずに、元の動画から並べ直す
    /// (その場で直すと、技と曲の拍がずれる)。手で直した所があれば、いまの動画のまま直す
    private var rearrangesTricks: Bool {
        used.trend.style?.board != nil && first != nil && !hasHandEdits && project.autoEditReport?.isFromAI != true
    }

    /// 声の無い所や切った場面だけでは直せなかったとき: 残す所を選び直して作り直す(無料)
    private func make(_ remake: Remake) {
        startChange(Round(isChange: true, startsOver: remake.startsOver, length: remake.length, quick: remake.change))
        if remake.change == .faster { settings.pace = .fast }
        if remake.change == .slower { settings.pace = .slow }
        talk = followUp(remake.change.label)
        makeFree()
    }

    /// 戻り値: その場では直せないので、作り直すもの。seconds: 長くする秒数(頼まれた長さがあるとき)。
    /// wish: 「無言の所を切って」。もう見つからなければ、作り直さずに、時刻を書いてもらう
    private func adjust(_ change: AutoEditTalk.QuickChange, seconds: Double?, wish: String? = nil) async -> Remake? {
        if change.addsFootage { await loadCutVideos() }
        guard !Task.isCancelled else { return nil }
        let before = project.snapshot()
        let present = CompositionBuilder.playbackDuration(for: before)
        let whole = first.map { CompositionBuilder.playbackDuration(for: $0) } ?? present
        /// その場では直せないときに、作り直すもの。長くするのは、いまより長い元の動画があるときだけ
        /// (前の回に切った場面や、重ねた素材をまたぐ場面は、その場では戻せない)
        var remake: Remake? {
            guard !change.addsFootage || whole > present + 1 else { return nil }
            if let seconds {
                if !change.addsFootage { return Remake(change: change, length: max(5, present - seconds)) }
                return Remake(change: change, length: seconds.isFinite ? min(present + seconds, whole) : 0, startsOver: true)
            }
            // 「1分以内で」と頼まれた動画は、まだ余りがあれば、その長さまで
            let most = before.autoEditReport?.recipe?.settings.most ?? .infinity
            let limit = most - present >= 2 ? most : .infinity
            return AutoEditTalk.remakeLength(change, current: present, footage: whole)
                .map { Remake(change: change, length: min($0, limit), startsOver: change.addsFootage) }
        }
        if wish == nil, rearrangesTricks {
            if change == .slower, whole > present + 1 {
                // 1 場面を長く見せる。「1分以内で」と頼まれた動画は、その長さのまま、場面を減らす
                let most = min(whole, before.autoEditReport?.recipe?.settings.most ?? .infinity)
                return Remake(change: change, length: max(min(most, (present * 1.2).rounded()), min(most, present)), startsOver: true)
            }
            if var again = remake {
                again.startsOver = true
                return again
            }
        }
        do {
            let found = try await AutoEditQuickEditor.make(change: change, snapshot: before, seconds: seconds,
                                                           isLimit: seconds != nil && round.most != nil)
            guard !Task.isCancelled else { return nil }
            if found == nil, let wish {
                chat.say(AutoEditChat.unclear(wish))
                return nil
            }
            // 「短く」なのに少ししか短くならないときも、残す所を選び直す
            let isSmall = change == .shorter && seconds == nil
                && found.map { CompositionBuilder.playbackDuration(for: $0.snapshot) > present * 0.95 } == true
            // 頼まれた長さまで戻せないときも。手で直した所があれば、消さないように、戻せた分だけにする
            let isShort = change.addsFootage && found.map { fallsShort($0, asked: seconds, from: present, whole: whole) } == true
            if found == nil || isSmall || isShort, let remake { return remake }
            guard var made = found else {
                chat.say(AutoEditChat.cannot(change), as: .trouble)
                return nil
            }
            // 元動画の読み込みだけが先に終わった場合は、その情報を維持する。
            if let latest = project.autoEditReport, let edited = made.snapshot.autoEditReport, latest.id == edited.id,
               let merged = edited.replacingLoadedOriginal(from: latest) {
                made.snapshot.autoEditReport = merged
            }
            // 「1分以内に」は、このあとの直しでも守る
            if seconds != nil, let most = round.most { made.snapshot.autoEditReport?.recipe?.settings.limit(to: most) }
            guard AutoEditQuickEditor.commit(made, replacing: before, project: project, history: history) else {
                if !Task.isCancelled { chat.say(String(localized: "直せませんでした。"), as: .trouble) }
                return nil
            }
            follow(from: before)
            player.seek(to: made.seekTime)
            EditorHaptics.success()
            if change == .shorter, seconds != nil {
                chat.say(AutoEditChat.fitted(CompositionBuilder.playbackDuration(for: made.snapshot)))
            } else {
                chat.say(wish == nil ? AutoEditChat.done(change) : String(localized: "切りました。"))
            }
            if change.addsFootage {
                if made.snapshot.textClips.contains(where: { $0.isMosaic }) {
                    chat.say(String(localized: "モザイクの位置を確かめてください。"))
                } else if let hint = MosaicCarry.checkHint(before: before.textClips, after: made.snapshot.textClips) {
                    chat.say(hint)
                }
            }
            if seconds != nil, let stated = round.stated {
                round.stated = nil
                if let short = AutoEditChat.shortfall(asked: stated, actual: CompositionBuilder.playbackDuration(for: made.snapshot)) {
                    chat.say(short, as: .trouble)
                }
            }
            let added = change.addsFootage ? TrendFinisher.uncaptioned(in: made.snapshot, since: before) : []
            if !added.isEmpty { await addCaptions(to: added) }
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return nil }
            chat.say(String(localized: "直せませんでした。"), as: .trouble)
        }
        return nil
    }

    /// 頼まれた長さに届かないまま、戻せていない場面が残っているか
    private func fallsShort(_ made: AutoEditQuickEditor.Result, asked: Double?, from present: Double, whole: Double) -> Bool {
        guard let asked, !hasHandEdits, project.autoEditReport?.isFromAI != true else { return false }
        let left = (made.snapshot.autoEditReport?.recipe?.automaticCuts ?? []).reduce(0) { $0 + $1.end - $1.start }
        let goal = min(asked, whole - present)
        return left > 1 && CompositionBuilder.playbackDuration(for: made.snapshot) - present < goal - max(1, goal * 0.1)
    }

    /// 話した言葉を iPhone の中で文字にして、字幕を付ける。
    /// added: 長くして足した場面だけに付けるとき(前は、足した所だけ字幕が無かった)。話していなければ、何も言わない
    private func addCaptions(to added: Set<UUID>? = nil) async {
        let present = project.snapshot()
        var places = added
        if added == nil {
            switch TrendFinisher.CaptionWork(present) {
            case .make: break
            case .align:
                // 字幕の無い場面が残っていれば、そこにだけ付ける(足した場面に、付けられなかったときなど)
                let bare = TrendFinisher.uncaptioned(in: present)
                guard !bare.isEmpty else {
                    chat.say(String(localized: "字幕は、もう付いています。"))
                    return
                }
                places = bare
            case .hidden:
                chat.say(String(localized: "字幕にできる声がありません。"), as: .trouble)
                return
            }
        }
        // 付いている字幕と同じ言語で読む
        let language = SpokenReader.language(of: present.subtitles)
        let making = String(localized: "字幕を作っています。")
        quickWork = AutoEditChatWork(text: making)
        chat.stage = .working
        defer {
            if !Task.isCancelled {
                quickWork = nil
                chat.stage = .reading
            }
        }
        let reader = SpokenReader(originals: present.clips, captions: [],
                                  options: SpokenTidy.Options(retakes: false, fillers: false), language: language) { title in
            if quickWork != nil { quickWork?.text = title ?? making }
        }
        do {
            let scopes = CaptionScopes(project: recoveryProjectID, hasBrief: project.sponsorBrief != nil)
            let made = try await TrendFinisher.captions(for: present, reader: reader, scopes: scopes,
                                                         only: places, followsRest: added != nil,
                                                         canRead: places == nil || language != nil, started: {
                if quickWork != nil { quickWork?.text = making }
            }, progress: { fraction in
                if quickWork != nil { quickWork?.fraction = fraction }
            })
            guard !Task.isCancelled else { return }
            if places != nil, made.trouble == .silent {
                if added == nil { chat.say(String(localized: "字幕は、もう付いています。")) }
                return
            }
            guard !made.cues.isEmpty, project.snapshot() == present else {
                chat.say((made.trouble ?? .failed).shortText, as: .trouble)
                return
            }
            // 付いている字幕は変えない(変えると、手で直した字幕に見える)
            let cues = present.subtitles.isEmpty ? made.cues : CaptionCleanup.fitted(made.cues, around: present.subtitles)
            guard !cues.isEmpty else {
                if added == nil { chat.say(String(localized: "字幕は、もう付いています。")) }
                return
            }
            // 足した場面の分は、長くしたのと一緒に、1 回で元に戻せる
            if added == nil {
                history.record(project)
                project.canvas.burnInSubtitles = true
            }
            project.subtitles = (present.subtitles + cues).sorted { $0.start < $1.start }
            VM4Baseline.register(cues, in: project)
            follow(from: present)
            EditorHaptics.success()
            if added == nil { chat.say(String(localized: "字幕を付けました。")) }
            if made.trouble == .partial { chat.say(TrendFinisher.CaptionTrouble.partial.shortText) }
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            chat.say(TrendFinisher.CaptionTrouble.failed.shortText, as: .trouble)
        }
    }

    private func removeCaptions() {
        let present = project.snapshot()
        guard !present.subtitles.isEmpty else {
            chat.say(String(localized: "字幕は付いていません。"))
            return
        }
        history.record(project)
        project.subtitles.removeAll()
        // 元の動画から作り直しても、また付けない
        if used.trend.style != nil {
            let isPicked = changesStyle
            used.trend.captions = false
            if !isPicked { trend = used.trend }
            project.autoEditReport?.recipe?.trendPick = used.trend
        }
        follow(from: present)
        chat.say(String(localized: "字幕を消しました。"))
    }

    /// 言われた時刻の所を切る(「切った場面」から戻せる)
    private func cutOut(_ cut: AutoEditChat.Cut) {
        let before = project.snapshot()
        let ranges = cut.ranges(in: CompositionBuilder.totalDuration(for: before))
        guard !ranges.isEmpty else {
            chat.say(String(localized: "そこは切れません。"), as: .trouble)
            return
        }
        history.record(project)
        guard project.removeOutputRanges(ranges) > 0.05 else {
            history.discardLastIfUnchanged(project)
            chat.say(String(localized: "そこは切れません。"), as: .trouble)
            return
        }
        if var report = project.autoEditReport {
            report.recipe?.followSplits(in: project.clips, before: Set(before.clips.map(\.id)))
            report.rememberAskedCuts(AutoEditChat.hints(for: [cut], in: before), in: before, shown: project.clips)
            report.fillReasons(current: project.clips)
            project.autoEditReport = report
        }
        // 始まりを切っても、タイトルと「最初の文字」は最初に出す
        let now = project.snapshot()
        let opened = TrendFinisher.keepingOpeningCards(of: before, in: TrendFinisher.keepingOpening(before.autoEditReport?.additions, of: before, in: now))
        if opened.textClips != now.textClips { project.textClips = opened.textClips }
        if opened.titleCards != now.titleCards { project.titleCards = opened.titleCards }
        follow(from: before)
        player.seek(to: ranges.count == 1 ? max(0, ranges[0].start - 0.5) : 0)
        EditorHaptics.success()
        chat.say(String(localized: "切りました。"))
    }

    /// 明るさ・色・曲と声の大きさ・画面の向きを変える
    private func change(_ touch: AutoEditChat.Touch) {
        let before = project.snapshot()
        var after = touch.apply(to: before)
        guard after != before else {
            chat.say(touch.unchanged(hasMusic: EditMusic.hasMusic(before)))
            return
        }
        if let name = touch.recordName { after.autoEditReport?.recipe?.looks = (before.autoEditReport?.recipe?.looks ?? []) + [name] }
        history.record(project)
        project.restore(after)
        follow(from: before)
        chat.say(touch.done(hasMusic: EditMusic.hasMusic(before)))
    }

    private static var titleHint: String { String(localized: "出す文字も書いてください。例: タイトルは「夏の思い出」") }

    /// 「流行りの作り方」で、始まりに出した文字(消してあれば nil)
    private static func shownOpening(_ added: AutoEditReport.Additions?, in snapshot: ProjectSnapshot) -> UUID? {
        added?.opening.flatMap { id in snapshot.textClips.contains { $0.id == id } ? id : nil }
    }

    /// 始まりに出るタイトルを、付ける・替える・消す
    private func changeTitle(_ wish: AutoEditChat.TitleWish) {
        guard wish != .unclear else {
            chat.say(Self.titleHint)
            return
        }
        let before = project.snapshot()
        let opening = Self.shownOpening(before.autoEditReport?.additions, in: before)
        var after = AutoEditChat.titled(before, wish, settings: settings, opening: opening)
        guard after != before else {
            chat.say(wish == .remove ? String(localized: "タイトルは付いていません。") : String(localized: "もう、そのタイトルです。"))
            return
        }
        // 元の動画から作り直しても、このタイトルで作る
        AutoEditChat.remember(wish, replacesOpening: opening != nil, settings: &settings, trend: &trend)
        if opening != nil || wish == .remove { used.trend.title = trend.title }
        let added = before.autoEditReport?.additions?.followingOpening(from: before, to: after)
        after.autoEditReport?.additions = added
        after.autoEditReport?.recipe?.settings.titleText = settings.titleText
        after.autoEditReport?.recipe?.settings.addTitleCard = settings.addTitleCard
        after.autoEditReport?.recipe?.trendPick = trend
        history.record(project)
        project.restore(after)
        follow(from: before)
        player.seek(to: 0)
        chat.say(wish == .remove ? String(localized: "タイトルを消しました。") : String(localized: "タイトルを出しました。"))
    }

    /// 曲を替える。mood: 頼まれた雰囲気
    private func changeSong(_ mood: BGMMood?) async {
        let present = project.snapshot()
        let hadMusic = EditMusic.hasMusic(present)
        var wanted = settings
        var hints = wanted.planHints ?? AutoEditPlanHints()
        used.trend.style?.apply(to: &hints, pace: wanted.pace)
        if let mood {
            hints.musicMood = mood.rawValue
            hints.songs = []
        }
        wanted.planHints = hints
        do {
            let length = CompositionBuilder.totalDuration(for: present)
            guard let picked = try await AutoEditMusicPicker.pick(settings: wanted, length: length, avoiding: present.audio.bgmName),
                  !Task.isCancelled, project.snapshot() == present else {
                if !Task.isCancelled { chat.say(String(localized: "合う曲が見つかりませんでした。"), as: .trouble) }
                return
            }
            history.record(project)
            var next = EditMusic.removed(from: present)
            next.audio.bgmURL = picked.url
            next.audio.bgmName = picked.name
            next.audio.bgmSourceStart = 0
            var additions = next.autoEditReport?.additions ?? AutoEditReport.Additions()
            additions.song = picked.url.lastPathComponent
            next.autoEditReport?.additions = additions
            project.restore(next)
            settings.wantsMusic = true
            follow(from: present)
            player.seek(to: 0)
            EditorHaptics.success()
            chat.say(hadMusic ? String(localized: "曲を変えました。") : String(localized: "曲を付けました。"))
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            chat.say(String(localized: "曲を読み込めませんでした。"), as: .trouble)
        }
    }

    /// 曲が替わったら、前の曲を覚えておく
    private func noteSong(_ before: ProjectSnapshot) {
        if EditMusic.hasMusic(before), before.audio.bgmURL != project.audio.bgmURL { songBefore = before }
    }

    /// 「さっきの曲に戻して」。曲だけを戻す(ほかの直しはそのまま)
    private func returnSong() {
        let present = project.snapshot()
        guard let songBefore, songBefore.audio.bgmURL != present.audio.bgmURL else {
            chat.say(String(localized: "前の曲は、もう残っていません。"), as: .trouble)
            return
        }
        history.record(project)
        var next = EditMusic.copyTracks(from: songBefore, into: present)
        if present.audio.bgmURL != nil { next.audio.bgmVolume = present.audio.bgmVolume }
        next.autoEditReport?.additions?.song = songBefore.autoEditReport?.additions?.song
        project.restore(next)
        settings.wantsMusic = true
        follow(from: present)
        player.seek(to: 0)
        EditorHaptics.success()
        chat.say(String(localized: "曲を戻しました。"))
    }

    private func removeSong() {
        let present = project.snapshot()
        guard EditMusic.hasMusic(present) else {
            chat.say(String(localized: "曲は入っていません。"))
            return
        }
        history.record(project)
        project.restore(EditMusic.removed(from: present))
        settings.wantsMusic = false
        follow(from: present)
        chat.say(String(localized: "曲を外しました。"))
    }

    // MARK: 作る

    /// アプリだけで作る(無料)
    private func makeFree() {
        guard !analysis.isRunning, !isConfirming else { return }
        usesAI = false
        if let onlyClipID {
            buildClip(onlyClipID)
            return
        }
        let present = CompositionBuilder.playbackDuration(for: project.snapshot())
        let isMet = round.isChange && !round.startsOver && round.length.map { hasLength($0, at: present) } == true
        if isMet, round.quick == nil, !wantsMore {
            // 作り直すと、かえって短くなることがある
            let remark = lengthRemark(at: present)
            chat.say(remark.text)
            let (length, most, isRelative) = (round.length, round.most, round.stated == nil)
            forgetWish()
            // 「10秒短くして」を選んでもらっている間に、もっと短くなっていれば、いまの長さ
            if remark.isThere, let length { remember(length: isRelative ? min(length, present) : length) }
            if let most { remember(most: most) }
            return
        }
        if round.isChange, rearrangesTricks { round.startsOver = true }
        // 「30秒で、テンポよくして」で、もう 30 秒: 長さを変えずに 1 場面の長さを変えるには、元の動画から選び直す
        if round.isChange, changesTempo, let length = round.length, length <= 0 || length > present - 0.3,
           first != nil, !hasHandEdits, project.autoEditReport?.isFromAI != true {
            round.startsOver = true
        }
        if round.isChange, !round.startsOver, let length = round.length {
            // 長くするときは、切った場面を戻す(いまの動画から作り直しても、長くはならない)
            if !isMet, length <= 0 || length > present + 0.3 {
                let reach = project.autoEditReport?.original.first.map { CompositionBuilder.playbackDuration(for: $0) } ?? present
                let whole = first.map { CompositionBuilder.playbackDuration(for: $0) } ?? reach
                // 「全部使って」は、前に切ってもらった所も使う(その場では戻さない所なので、元の動画から作り直す)
                let bringsAll = length <= 0 && first != nil && project.autoEditReport?.recipe?.askedCuts?.isEmpty == false
                if !bringsAll, (length <= 0 ? whole : min(length, whole)) <= reach + 1 {
                    putBack(upTo: length, from: present)
                    return
                }
                // 前の回に切った場面は、元の動画にしか無い
                round.startsOver = true
            } else if round.quick == nil, !wantsMore, length < present - 0.02, present - length <= max(3, present * 0.12) {
                tighten(to: length, from: present)
                return
            }
        }
        if round.isChange, round.startsOver {
            remakeFromFirst()
        } else {
            startBuild(makeJob(ai: false))
        }
    }

    /// 動画がもう、頼まれた長さか。「5秒短くして」は、選んでもらっている間に、それより短くなっていてもよい
    /// (「30秒にして」「倍の長さに」は、その長さまで長くする)
    private func hasLength(_ length: Double, at present: Double) -> Bool {
        guard length > 0, length >= present - 0.02 else { return false }
        // 5 秒より短くはしない。「3秒にして」で、4 秒の動画を 5 秒にのばさない
        if length <= present + 0.3 || round.stated.map({ $0 < 4.7 && present > $0 - 0.3 }) == true { return true }
        guard round.stated == nil, round.waiting?.change.addsFootage != true else { return false }
        let footage = max(present, firstBase.map { CompositionBuilder.playbackDuration(for: $0) } ?? 0)
        guard let again = AutoEditTalk.askedLength(in: round.wish, current: present, footage: footage).length else { return round.waiting != nil }
        return again > 0 && again < present
    }

    /// もう頼まれた長さのときの一言。元の動画がそこまで長くないときや、これより短くはできないときは、そう伝える。
    /// isThere: 本当に、頼まれた長さになっているか
    private func lengthRemark(at present: Double) -> (text: String, isThere: Bool) {
        if let stated = round.stated {
            if stated < 4.7, present > stated + 0.3 { return (AutoEditChat.cannot(.shorter), false) }
            if let left = AutoEditChat.shortfall(asked: stated, actual: present) { return (left, false) }
        } else if let share = AutoEditTalk.askedLength(in: round.wish, current: 100, footage: 200).length, share > 0 {
            // 「10秒長くして」「半分にして」: 元の動画を使いきっている・これより短くはできない
            let footage = firstBase.map { CompositionBuilder.playbackDuration(for: $0) } ?? present
            if share > 100, footage <= present + 1 { return (AutoEditChat.cannot(.longer), false) }
            if share < 100, present <= 5.3 { return (AutoEditChat.cannot(.shorter), false) }
        }
        return (String(localized: "もう、その長さになっています。"), true)
    }

    /// その場では直せなかった「テンポよく」「ゆっくり」が、いまの頼みに入っているか
    private var changesTempo: Bool {
        round.remake?.change == .faster || round.remake?.change == .slower
    }

    /// 長さのほかにも、作り直して変えることがあるか
    private var wantsMore: Bool {
        // 端末の中の AI が読み取ったこと(長さしか書いていなければ、見ない)
        let isRead = !orderSummary.isEmpty && reading.unread.isEmpty
            && !AutoEditOrder.parts(round.wish).allSatisfy(AutoEditOrder.onlyLength)
        return changesTempo || reading.changesMore || isRead || changesAfter || manualChanges.contains { $0.changesMore } || keeps != used.keeps
    }

    /// 少しだけ短くするとき: 静かな所を詰めて、頼まれた長さにちょうど合わせる。足りなければ、残す場面を選び直す
    private func tighten(to length: Double, from present: Double) {
        round.length = nil
        perform([.quick(.shorter)], seconds: present - length) { remake in
            if let remake {
                round.length = remake.length
                startBuild(makeJob(ai: false))
            } else {
                adoptRecipe(keepsPick: true)
                forgetWish()
            }
        }
    }

    /// 切った場面を戻して、頼まれた長さ(0 = 全部)まで長くする
    private func putBack(upTo length: Double, from present: Double) {
        let more = wantsMore
        round.length = nil
        perform([.quick(.longer)], seconds: length <= 0 ? .infinity : length - present) { remake in
            if let remake {
                round.length = remake.length
                round.startsOver = true
                remakeFromFirst()
            } else if more {
                startBuild(makeJob(ai: false))
            } else {
                adoptRecipe(keepsPick: true)
                forgetWish()
            }
        }
    }

    /// 直しを、元の動画から作り直す(無料)。手で直した所・ポイントを使って AI が選んだ場面があれば、消えることを先に伝えて、選んでもらう
    private func remakeFromFirst() {
        let losesChoice = project.autoEditReport?.isFromAI == true
        if hasHandEdits || losesChoice, !round.knowsLoss {
            round.knowsLoss = true
            if hasHandEdits { chat.say(String(localized: "手で直した所は、作り直しになります。")) }
            if losesChoice { chat.say(String(localized: "AIが選んだ場面は、選び直しになります。")) }
            refreshOffer(withAI: losesChoice)
            chat.stage = .offer
            return
        }
        chat.stage = .reading
        talkTask = Task { @MainActor in
            await loadFirst()
            guard !Task.isCancelled else { return }
            talkTask = nil
            if first == nil {
                // 元の動画が見つからないので、いまの動画でできるだけのことをする
                round.startsOver = false
                makeFree()
            } else {
                startBuild(makeJob(ai: false))
            }
        }
    }

    /// AI に見せるもの(動画を送れなかったら、写真と言葉にする)
    private func look(_ snapshot: ProjectSnapshot) -> AICutSource {
        cutSource == .video && !photosOnly && AICutEditor.canUseVideo(snapshot) ? .video : .quick
    }

    /// AI に頼むときのポイント。写真と言葉なら決まった数、動画まるごとなら多くてもこの数
    private func points(for snapshot: ProjectSnapshot, settings: AutoEditSettings) -> Int {
        let source = look(snapshot)
        guard source == .video else { return AICutEditor.price(snapshot) }
        let wishes = cutWishes(settings, snapshot: snapshot, current: [])
        return AICutEditor.estimate(snapshot: snapshot, source: source, wishes: wishes).maximum
    }

    private func priceText(_ points: Int, for snapshot: ProjectSnapshot) -> String {
        look(snapshot) == .video ? String(localized: "最大\(points.formatted())ポイント") : String(localized: "\(points.formatted())ポイント")
    }

    /// 「AI で作る」と「無料で作る」のボタンを、いまの頼みに合わせる
    private func refreshOffer(withAI: Bool = true) {
        var next = AutoEditChatOffer(canMakeFree: canDoSomething && !round.isRedo, canPickKeeps: !reading.scenes.isEmpty,
                                     canForget: round.isChange)
        offerPoints = 0
        if withAI, canAskAI {
            let job = makeJob(ai: true)
            if job.source.clips.count <= AICutEditor.maxClips {
                let wanted = adding(job.keeps, to: job.settings, for: job.source)
                offerPoints = points(for: job.source, settings: wanted)
                next.price = priceText(offerPoints, for: job.source)
                next.note = look(job.source) == .video
                    ? String(localized: "小さくした動画をAIに送ります。使った分だけ引きます。")
                    : String(localized: "写真と話した言葉をAIに送ります。")
                if !reading.unread.isEmpty { next.freeNote = String(localized: "\(AutoEditChat.quoted(reading.unread))は入りません。") }
            }
        }
        offer = next
    }

    /// できあがりの「AIで作り直す」: 同じ頼みのまま、元の動画から AI に作り直してもらう
    private func redoWithAI() {
        guard canAskAI else { return }
        let shown = redoPoints
        startChange(Round(isChange: true, startsOver: true, isRedo: true))
        talk = followUp("")
        chat.say(String(localized: "AIで作り直す"), as: .user)
        refreshOffer()
        // 押したボタンに出ていた数より、多くは使わない
        offerPoints = min(offerPoints, shown)
        if hasHandEdits {
            chat.say(String(localized: "手で直した所は、作り直しになります。"))
            chat.stage = .offer
        } else {
            makeWithAI()
        }
    }

    /// AI に頼んで作る。押したボタンに出ていたポイントより多くは使わない
    private func makeWithAI() {
        guard canAskAI, !analysis.isRunning, !isConfirming else { return }
        player.pause()
        usesAI = true
        // 答えを受け取ったあとで止まったときは、その答えの続きから作る(もう一度ポイントを使わない)
        if answer != nil {
            startBuild(makeJob(ai: true), points: offerPoints)
            return
        }
        if sending?.package.isFresh == false {
            let wasPaid = isPaid
            forgetAnswer()
            if wasPaid {
                // 「もう一度」に値段を出していなかったので、そのまま使わない
                chat.say(String(localized: "時間がたったので、もう一度ポイントが必要です。"))
                refreshOffer()
                chat.stage = .offer
                return
            }
        }
        let shown = offerPoints
        let before = chat.stage
        isConfirming = true
        chat.stage = .reading
        talkTask = Task { @MainActor in
            defer { isConfirming = false }
            if round.isChange || round.startsOver { await loadFirst() }
            guard !Task.isCancelled else { return }
            guard !AICutEditor.needsSignIn else {
                tell(String(localized: "サインインが必要です。"), fix: .signIn, offersFree: offer.canMakeFree)
                return
            }
            guard await CloudAIGateway.ensureCutConsent(video: look(aiSource) == .video) else {
                guard !Task.isCancelled else { return }
                if before == .result { forgetWish() } else { chat.stage = before }
                return
            }
            let known = await AICutEditor.balance()
            guard !Task.isCancelled else { return }
            refreshOffer()
            guard case .points(let points) = known else {
                if known == .signedOut {
                    tell(String(localized: "サインインが必要です。"), fix: .signIn, offersFree: offer.canMakeFree)
                } else {
                    tell(String(localized: "残りのポイントを確認できませんでした。"), offersFree: offer.canMakeFree)
                }
                return
            }
            // 前に送ったときに引かれていたら、送り直しても、もう引かれない
            if let before = sending?.balance { sending?.isPaid = points < before }
            if !isPaid {
                guard offerPoints <= shown else {
                    forgetAnswer()
                    chat.say(String(localized: "必要なポイントが変わりました。"))
                    chat.stage = .offer
                    return
                }
                guard points >= offerPoints else {
                    GrowthRules.blocked(.cut)
                    tell(String(localized: "あと\((offerPoints - points).formatted())ポイント必要です。"), fix: .points, offersFree: offer.canMakeFree)
                    return
                }
            }
            balance = points
            startBuild(makeJob(ai: true), points: offerPoints)
        }
    }

    /// ポイントの画面を閉じたとき: 足りるようになっていたら、選ぶ所へ戻す
    private func checkBalance() {
        guard case .trouble(let fix, _) = chat.stage, fix == .points || fix == .signIn, canAskAI,
              let balance = AccountService.shared.points else { return }
        refreshOffer()
        if balance >= offerPoints {
            chat.stage = .offer
        } else {
            tell(String(localized: "あと\((offerPoints - balance).formatted())ポイント必要です。"), fix: .points, offersFree: offer.canMakeFree)
        }
    }

    // MARK: うまくいかなかったとき

    private func tell(_ text: String, fix: AutoEditChat.Fix = .retry, offersFree: Bool = false) {
        chat.say(text, as: .trouble)
        if fix == .none, !offersFree {
            // 押せるものが無いときは、いまのできあがり(まだ無ければ、最初のボタン)をもう一度出す
            forgetWish()
        } else {
            chat.stage = .trouble(fix, offersFree: offersFree)
        }
    }

    /// 止まったあとの、ポイントのことの一言(できあがりのカードは、いつもいちばん下に置く)
    private func addNote(_ text: String) {
        chat.say(text)
        if chat.stage == .result { chat.showResult() }
    }

    /// AI に頼んで止まったとき: ポイントが使われたかも、確かめて伝える。forgets: 届いた答えからは作れないので捨てる
    private func tellAI(_ text: String, fix: AutoEditChat.Fix = .retry, forgets: Bool = false) {
        let before = balanceBefore
        let wasPaid = isPaid
        if forgets { forgetAnswer() }
        let hasAnswer = answer != nil
        let continues = canContinue
        balanceBefore = nil
        tell(text, fix: fix, offersFree: offer.canMakeFree)
        guard let before, !hasAnswer else {
            // 答えは届いている・送る前に止まった
            if continues {
                addNote(String(localized: "続きは、ポイントなしで作れます。"))
            } else if !wasPaid {
                addNote(String(localized: "ポイントは使っていません。"))
            }
            return
        }
        Task { @MainActor in
            let known = await AICutEditor.balance()
            // 待っている間に次のことを始めていたら、何も言わない
            guard !analysis.isRunning, quickTask == nil, chat.stage != .reading else { return }
            guard case .points(let now) = known else {
                addNote(String(localized: "残りのポイントを確認できませんでした。"))
                return
            }
            sending?.isPaid = now < before
            if now >= before {
                addNote(String(localized: "ポイントは使っていません。"))
            } else if canContinue {
                addNote(String(localized: "続きは、ポイントなしで作れます。"))
            } else {
                forgetAnswer()
                addNote(String(localized: "\((before - now).formatted())ポイント使いました。"))
            }
        }
    }

    /// AI に送れなかった・答えが返らなかったとき。別の作り方に黙って変えない
    private func fail(_ error: Error, sendingVideo: Bool) {
        if (error as? AICutError)?.mayHaveBeenAnswered != true { forgetAnswer() }
        if case AICutError.priceChanged = error {
            // 1 ポイントも引かれていない。新しい値段を見せて、もう一度選んでもらう
            balanceBefore = nil
            chat.say(String(localized: "必要なポイントが変わりました。"))
            isConfirming = true
            chat.stage = .reading
            Task { @MainActor in
                await AccountService.shared.refresh()
                isConfirming = false
                refreshOffer()
                chat.stage = .offer
            }
            return
        }
        if sendingVideo, balanceBefore == nil, AICutEditor.mayWorkWithStills(error) {
            photosOnly = true
            chat.say(String(localized: "動画を送れませんでした。写真と言葉なら頼めます。"), as: .trouble)
            refreshOffer()
            chat.stage = .offer
            return
        }
        switch CloudAIGateway.recovery(for: error) {
        case .points: tellAI(String(localized: "ポイントが足りません。"), fix: .points)
        case .signIn: tellAI(String(localized: "サインインが必要です。"), fix: .signIn)
        default:
            let cut = error as? AICutError
            tellAI(cut?.errorDescription ?? String(localized: "AIで編集できませんでした。"), fix: cut?.canRetry == false ? .none : .retry)
        }
    }

    // MARK: こだわり設定

    /// 「こだわり設定」: 決めなくても作れるもの。変えたものは、会話の入力欄の上に出る
    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VM.Space.xl) {
                if let clip = onlyClip, VM3Window.supports(clip) { windowSection(clip) }
                lengthSection
                // 動画まるごとは、送れる長さのときだけ選べる
                if canAskAI, AICutEditor.canUseVideo(aiSource) {
                    AutoEditAISourceCard(source: $cutSourceRaw, price: AICutEditor.price(aiSource),
                                         whole: AICutEditor.estimate(snapshot: aiSource, source: .video).maximum,
                                         megabytes: AICutEditor.videoUploadMB(aiSource))
                }
                if let style = activeTrend {
                    TrendStyleNote(style: style)
                } else {
                    styleSection
                }
                // 作り直しのときの曲は、前に作ったときのものをそのまま使う(選び直すといまの作品の曲が変わるため)
                if onlyClipID == nil, !showsMade, !startsFromFirst, !removesMusic {
                    bgmSection
                }
                switchSection
            }
            .padding(VM.Space.l)
            .frame(maxWidth: AutoEditChatLayout.maxWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// クリップの一部だけを編集する(クリップ 1 つのとき)
    private func windowSection(_ clip: Clip) -> some View {
        VM3WindowControls(window: $window, clip: clip) { offset in
            guard let slot = project.outputRange(ofClip: clip.id) else { return }
            player.pause()
            player.seek(to: min(slot.end, slot.start + offset))
        }
        .vmCard(padding: VM.Space.m)
    }

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("スタイル", systemImage: "paintpalette.fill")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: VM.Space.m) {
                    // おまかせ: 縦の動画はショート、話が中心なら解説、それ以外は Vlog に(作るときに素材を見て決める)
                    AutoEditAutoStyleCard(isSelected: !settings.styleIsExplicit) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            settings.styleIsExplicit = false
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    ForEach(AutoEditStyle.allCases) { style in
                        AutoEditStyleCard(style: style, isSelected: settings.styleIsExplicit && settings.style == style) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                settings.style = style
                                settings.styleIsExplicit = true
                            }
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
            }
        }
    }

    private var lengthSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("長さ", systemImage: "timer")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            // 3 つとも横に流さずに見えるようにする(前は「自由に決める」が右端に隠れていた)
            Picker("長さ", selection: lengthModeBinding) {
                Text("おまかせ").tag(LengthMode.automatic)
                Text("長さ調整").tag(LengthMode.custom)
                if onlyClipID == nil { Text("全部使う").tag(LengthMode.all) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if lengthMode == .custom {
                customLengthPicker
                EditorChipFlow {
                    ForEach(quickLengths, id: \.self) { option in
                        EditorChip(title: autoEditSeconds(option), isSelected: abs(settings.targetDuration - option) < 0.5) {
                            setLength(option)
                        }
                    }
                }
            }
            if let lengthCaption {
                Text(lengthCaption)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
    }

    private func setLength(_ seconds: Double, automatic: Bool = false) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            settings.targetDuration = seconds
            settings.automaticLength = automatic
            settings.limit(to: nil)
        }
        lengthIsExplicit = !automatic
        lengthPickedByHand = !automatic
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private var lengthModeBinding: Binding<LengthMode> {
        Binding<LengthMode>(
            get: { lengthMode },
            set: { mode in
                guard mode != lengthMode else { return }
                switch mode {
                case .automatic: setLength(automaticTarget, automatic: true)
                // 素材から決めた目安から始めて、分と秒を変えてもらう
                case .custom: setLength(max(5, automaticTarget.rounded()))
                case .all: setLength(0)
                }
            }
        )
    }

    /// 分と秒を回して決める
    private var customLengthPicker: some View {
        let total = Int(settings.targetDuration.rounded())
        let minutes = Binding<Int>(get: { min(60, total / 60) },
                                   set: { value in setCustomLength(value * 60 + total % 60) })
        let seconds = Binding<Int>(get: { total % 60 },
                                   set: { value in setCustomLength(total / 60 * 60 + value) })
        return HStack(spacing: 0) {
            Picker("分", selection: minutes) {
                ForEach(0...60, id: \.self) { Text("\($0) 分").tag($0) }
            }
            Picker("秒", selection: seconds) {
                ForEach(0..<60, id: \.self) { Text("\($0) 秒").tag($0) }
            }
        }
        .pickerStyle(.wheel)
        .frame(height: 110)
        .clipped()
    }

    private func setCustomLength(_ seconds: Int) {
        settings.targetDuration = Double(min(max(seconds, 5), 3600))
        settings.automaticLength = false
        settings.limit(to: nil)
        lengthIsExplicit = true
        lengthPickedByHand = true
    }

    /// 長さの下の一言(選んだものを見れば分かるときは、何も出さない)
    private var lengthCaption: String? {
        let target = settings.targetDuration
        if settings.automaticLength { return String(localized: "約 \(autoEditSeconds(target))") }
        if target <= 0 { return String(localized: "素材をすべて使い、間だけ詰めます") }
        if target >= sourceTotal { return String(localized: "素材より長いので、ほぼすべて使います") }
        return nil
    }

    private var bgmSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("音楽", systemImage: "music.note")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            Button {
                isBGMImporterPresented = true
            } label: {
                HStack(spacing: VM.Space.m) {
                    Text(songName)
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                .vmCard(padding: VM.Space.m)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("BGMを選ぶ"))
        }
    }

    /// 選んである曲(選んでいなければ、作るときに合う曲を選ぶ)
    private var songName: String {
        if let name = project.audio.bgmName, project.audio.bgmURL != nil { return BGMTrack.displayName(forStoredName: name) }
        return settings.wantsMusic == false || EditMusic.hasMusic(source) ? String(localized: "BGMを選ぶ") : String(localized: "おまかせ")
    }

    /// 自動でやること(1 行に 1 つ)
    private var switchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("自動でやること", systemImage: "sparkles")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            VStack(spacing: 0) {
                AutoEditSwitchRow(title: String(localized: "顔が映っている場面を優先"), isOn: $settings.preferFaces)
                Divider()
                AutoEditSwitchRow(title: String(localized: "話している場面を優先"), isOn: $settings.preferSpeech)
                if onlyClipID == nil {
                    talkSwitches
                    finishSwitches
                }
                if removesMusic {
                    EmptyView()
                } else if project.audio.bgmURL != nil {
                    Divider()
                    AutoEditSwitchRow(title: String(localized: "BGM のビートに合わせて切り替える"), isOn: $settings.useBGMBeats)
                } else if onlyClipID == nil, !EditMusic.hasMusic(source) {
                    // 曲が無いときは、用意された曲から選ぶ(オフなら BGM なしで作る)
                    Divider()
                    AutoEditSwitchRow(title: String(localized: "合う曲を選んでつける"), isOn: autoMusicBinding)
                }
            }
            .vmCard(padding: 0)
            if onlyClipID == nil, settings.cutNonSpeech || settings.cutRetakes {
                Text("声を文字にするのは、iPhoneの中だけです（無料）。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 話の整理(作品全体のとき)
    @ViewBuilder
    private var talkSwitches: some View {
        Divider()
        AutoEditSwitchRow(title: String(localized: "話していない所を切る"), isOn: $settings.cutNonSpeech)
        Divider()
        AutoEditSwitchRow(title: String(localized: "言い直しは最後だけ残す"), isOn: $settings.cutRetakes)
        if settings.cutRetakes {
            Divider()
            DoubtTasteRow()
            Divider()
            VM3SpeakerPicker()
        }
        Divider()
        AutoEditSwitchRow(title: String(localized: "調べ物の場面を切る"), isOn: $settings.cutLookups)
    }

    /// 仕上げ(作品全体のとき)
    @ViewBuilder
    private var finishSwitches: some View {
        Divider()
        AutoEditSwitchRow(title: String(localized: "トランジションを入れる"), isOn: $settings.addTransitions)
        Divider()
        AutoEditSwitchRow(title: String(localized: "スタイルに合った色味にする"), isOn: $settings.applyLook)
        Divider()
        AutoEditSwitchRow(title: String(localized: "最初にタイトルを入れる"), isOn: $settings.addTitleCard)
        if settings.addTitleCard {
            TextField("タイトル", text: $settings.titleText)
                .textFieldStyle(.plain)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .padding(VM.Space.m)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                .padding([.horizontal, .bottom], VM.Space.m)
        }
    }

    // MARK: クリップ 1 つのとき

    /// クリップの中で編集する区間
    @State private var window = VM3Window()

    /// 文章を読み取って設定に入れる(読み取った内容は orderSummary)
    @MainActor
    private func interpret(_ order: String, keepsLength: Bool, notesLength: Bool = true) async {
        let result = await AutoEditOrder.interpret(
            order, current: settings, keepsLength: keepsLength, notesLength: notesLength,
            clipHasBGM: onlyClipID == nil ? nil : (source.audio.bgmURL != nil)
        )
        guard !Task.isCancelled else { return }
        let hasBGM = source.audio.bgmURL != nil
        // 曲が無くても、BGM なしと頼まれていなければ AI が曲を選ぶので、ビートに合わせられる
        let musicComing = (onlyClipID != nil || !AutoEditOrder.explicitlyRemovesMusic(order))
            && (hasBGM || result.settings.wantsMusic != false)
        let beatsLabel = String(localized: "BGM のビートに合わせて切り替える")
        // 長さが「おまかせ」で、オーダーに長さが書いてあればそれを使う(長さの欄にも出る)
        if result.usesOrderLength { lengthIsExplicit = true }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            settings = result.settings
            if lengthIsExplicit { settings.automaticLength = false }
            if !hasBGM { settings.useBGMBeats = false }
            // 曲が来ないときはビートの項目を出さない(使えないので)
            orderSummary = musicComing ? result.summary : result.summary.filter { $0 != beatsLabel }
        }
    }

    // MARK: 曲・クリップ 1 つの編集

    /// 「BGMを選ぶ」のシートを閉じたあと: ファイルで選んだ曲を取り込む。用意された曲に変えたらビート合わせをオンにする
    private func finishBGMPicker() {
        history.discardLastIfUnchanged(project)
        if let picked = pickedBGMFile {
            pickedBGMFile = nil
            handleBGMImport(picked)
        } else if let url = project.audio.bgmURL, url != bgmURLBeforePicker {
            settings.useBGMBeats = true
        }
    }

    private func handleBGMImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorText = String(localized: "もう一度「BGMを選ぶ」から曲を選び直してください。\n\n詳細: ") + error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let localURL = try MediaStore.importExternalFile(url)
                history.record(project)
                project.audio.bgmURL = localURL
                project.audio.bgmName = url.deletingPathExtension().lastPathComponent
                project.audio.bgmSourceStart = 0
                // 前の曲の拍のマーカーは、新しい曲には合わないので消す
                project.markers.removeAll { $0.fromBGM }
                settings.useBGMBeats = true
            } catch {
                errorText = String(localized: "端末の空き容量を確かめて、もう一度曲を選んでください(Apple Music の曲は使えません)。\n\n詳細: ") + error.localizedDescription
            }
        }
    }

    /// 作る直前の設定: スタイルを人が選んでいなければ、素材から決める
    /// (声の区間を先に調べる。縦 → ショート、話が中心 → 解説、それ以外 → Vlog。AutoEditor.inferStyle)
    @MainActor
    private static func resolvedSettings(_ settings: AutoEditSettings, snapshot: ProjectSnapshot,
                                         progress: @escaping (Double) -> Void) async throws -> AutoEditSettings {
        var resolved = settings
        guard !resolved.styleIsExplicit else { return resolved }
        try await HighlightAnalyzer.ensureVoiceRuns(snapshot: snapshot) { fraction in progress(fraction) }
        try Task.checkCancellation()
        resolved.style = AutoEditor.inferStyle(snapshot: snapshot)
        return resolved
    }

    /// このクリップだけのときに解析・作成に渡す、そのクリップだけのプロジェクト
    /// (字幕はクリップの先頭からの時刻に直す。重ねた素材・テキストなどは入れない)
    private func clipOnlySnapshot(_ id: UUID) -> ProjectSnapshot? {
        var snapshot = project.snapshot()
        guard var clip = snapshot.clips.first(where: { $0.id == id }),
              let range = project.outputRange(ofClip: id) else { return nil }
        let slice = window.offsets(clip.outputDuration)
        if window.active {
            guard VM3Window.supports(clip) else { return nil }
            let end = clip.sourceTime(atOutputOffset: slice.upperBound)
            clip.startTime = clip.sourceTime(atOutputOffset: slice.lowerBound)
            clip.endTime = end
        }
        clip.transition = ClipTransition()
        snapshot.clips = [clip]
        snapshot.subtitles = project.subtitles(inClip: id).compactMap { cue in
            if window.active {
                return VM3Window.shift(cue, from: range.start + slice.lowerBound, to: range.start + slice.upperBound)
            }
            var shifted = cue
            shifted.start = max(0, cue.start - range.start)
            shifted.end = max(shifted.start, cue.end - range.start)
            return shifted
        }
        snapshot.titleCards = []
        snapshot.lowerThirds = []
        snapshot.overlays = []
        snapshot.narration = []
        snapshot.textClips = []
        snapshot.drawings = []
        snapshot.markers = []
        snapshot.videoEffects = []
        return snapshot
    }

    /// BGM が鳴り始める所(clipOnlySnapshot の 0 秒から数えた秒。前から鳴っていれば負)。
    /// 前は、どのクリップでも曲の頭のビートに合わせていて、途中のクリップでは切れ目がビートとずれていた
    private func songStart(inClip id: UUID) -> Double {
        guard let clip = project.clips.first(where: { $0.id == id }), let range = project.outputRange(ofClip: id) else { return 0 }
        let head = window.active ? window.offsets(clip.outputDuration).lowerBound : 0
        return project.audio.bgmStart - (range.start + head)
    }

    /// このクリップだけを編集する: おまかせ編集が選んだ見どころ(このクリップの素材の区間)を残し、
    /// それ以外を出力タイムラインから詰める(字幕・テキストなどもクリップを詰めたときと同じように動く)
    private func buildClip(_ id: UUID) {
        guard buildID == nil, !analysis.isRunning else { return }
        guard let reduced = clipOnlySnapshot(id) else {
            tellFailure()
            return
        }
        let expected = project.snapshot()
        let selection = window
        let current = adding(keeps + AutoEditChat.hints(for: reading.keepTimes, in: reduced, keeps: true), to: settings, for: reduced)
            .forClipCut(hasBGM: reduced.audio.bgmURL != nil)
        let musicStart = songStart(inClip: id)
        player.pause()
        let idForBuild = UUID()
        buildID = idForBuild
        buildingWithAI = false
        readingTitle = nil
        chat.stage = .working
        analysis.run(title: String(localized: "おまかせ編集で作成中")) { report in
            let meter = AutoBuildMeasure(ai: false, clip: true)
            defer {
                meter.end(cancelled: Task.isCancelled)
                if buildID == idForBuild && !Task.isCancelled {
                    buildID = nil
                    buildingWithAI = false
                }
            }
            var resolved = try await Self.resolvedSettings(current, snapshot: reduced) { fraction in report(0.05 * fraction) }
            // 「10秒以内に」は、その少し手前を目ざす
            if let most = resolved.most, CompositionBuilder.totalDuration(for: reduced) > most {
                resolved.targetDuration = min(resolved.targetDuration, LengthFit.aim(under: most))
            }
            var missedBeats = false
            let result = try await AutoEditor.build(snapshot: reduced, settings: resolved, highlights: nil,
                                                    foundBeats: { missedBeats = !$0 }, songStart: musicStart,
                                                    progress: { fraction in report(0.05 + 0.95 * fraction) })
            if Task.isCancelled { return }
            guard expected == project.snapshot(), selection == window,
                  let selected = reduced.clips.first,
                  let original = project.clips.first(where: { $0.id == id }),
                  let placement = project.outputRange(ofClip: id) else {
                tellFailure()
                return
            }
            // 残す元の動画の区間(できあがりの切れ端のうち、このクリップの素材のもの。重なりはまとめる)
            let pieces: [(start: Double, end: Double)] = result.clips
                .filter { $0.url == original.url }
                .map { (start: max($0.startTime, original.startTime), end: min($0.endTime, original.endTime)) }
                .filter { $0.end > $0.start + 0.05 }
                .sorted { $0.start < $1.start }
            var kept: [(start: Double, end: Double)] = []
            for piece in pieces {
                if let last = kept.last, piece.start <= last.end + 0.02 {
                    kept[kept.count - 1].end = max(last.end, piece.end)
                } else {
                    kept.append(piece)
                }
            }
            guard !kept.isEmpty else {
                tell(String(localized: "残す所を選べませんでした。長さを変えてみてください。"), fix: .none)
                return
            }
            // 残さない区間を出力タイムラインの秒に直す(速度・速度カーブを考慮)
            func output(_ source: Double) -> Double { placement.start + original.outputOffset(atSourceTime: source) }
            var removed: [(start: Double, end: Double)] = []
            var cursor = selected.startTime
            for range in kept {
                if range.start > cursor + 0.05 { removed.append((start: output(cursor), end: output(range.start))) }
                cursor = max(cursor, range.end)
            }
            if selected.endTime > cursor + 0.05 { removed.append((start: output(cursor), end: output(selected.endTime))) }
            if selection.active {
                let bounds = output(selected.startTime)...output(selected.endTime)
                guard removed.allSatisfy({ bounds.contains($0.start) && bounds.contains($0.end) }) else {
                    tellFailure()
                    return
                }
            }
            guard !removed.isEmpty else {
                meter.completed = true
                chat.say(String(localized: "詰める所がありませんでした。"))
                forgetWish()
                return
            }
            history.record(project)
            // 記録は、いまの作品から新しく作る(前の記録に足すと、そのあとに付けたモザイクや直した字幕が戻らない)
            var edit = AutoEditReport(original: project.snapshot())
            edit.inheritFirst(from: project.autoEditReport)
            if project.autoEditReport != nil {
                edit.notes = [String(localized: "カットした場面の一覧は、このクリップの編集のものに変わりました。前の一覧は「元に戻す」で戻ります")]
            }
            let start = project.snapshot()
            let seconds = project.removeOutputRanges(removed)
            // 始まりを詰めても、おまかせ編集で出した「最初の文字」は最初に出す
            let shortened = project.snapshot()
            let opened = TrendFinisher.keepingOpening(start.autoEditReport?.additions, of: start, in: shortened)
            if opened.textClips != shortened.textClips { project.textClips = opened.textClips }
            project.titleCards = TrendFinisher.keepingOpeningCards(of: start, in: shortened).titleCards
            edit.additions = AutoEditReport.Additions.merged(nil, start.autoEditReport?.additions, in: opened)
            edit.fillReasons(current: project.clips)
            project.autoEditReport = edit
            meter.completed = true
            player.seek(to: placement.start)
            round = Round()
            AutoEditDraft.order = ""
            let done = String(localized: "このクリップの \(String(format: "%.1f", seconds)) 秒を詰めて、見どころだけにしました")
            chat.say(done)
            chat.stage = .result
            dismiss()
            let left = output(selected.endTime) - output(selected.startTime) - seconds
            let isLong = resolved.most.map { left > $0 + 0.04 } == true
            onApplied([done, isLong ? String(localized: "これ以上は短くできません。") : nil, missedBeats ? Self.missedBeatsNote : nil]
                .compactMap { $0 }.joined(separator: "\n"))
        } onError: { _ in
            tellFailure()
        }
    }

    // MARK: 組み立て

    private func preserveManualChanges(from previous: AutoEditSettings, to current: AutoEditSettings) {
        guard previous != current else { return }
        manualChanges.append(ManualChange(previous: previous, current: current))
        if var point = beforeWish {
            point.settings = point.settings.takingChanges(from: previous, to: current)
            if previous.targetDuration != current.targetDuration || previous.automaticLength != current.automaticLength {
                // 札を消したあとに「キャンセル」しても、消した札は出さない
                point.lengthIsExplicit = lengthIsExplicit
                point.lengthPickedByHand = lengthPickedByHand
            }
            beforeWish = point
        }
        forgetAnswer()
    }

    /// AI カットに渡す注文
    private func cutWishes(_ settings: AutoEditSettings, snapshot: ProjectSnapshot, current: [AutoEditShotHint]) -> AICutEditor.Wishes {
        let footage = CompositionBuilder.totalDuration(for: snapshot)
        return AICutEditor.Wishes(order: talk.orderText, automaticLength: settings.automaticLength,
                                  longest: ceiling(for: settings).flatMap { footage > $0 * 0.9 ? $0 : nil }, keeps: settings.planHints?.keeps ?? [],
                                  must: snapshot.sponsorBrief?.mustSay ?? [], avoid: snapshot.sponsorBrief?.avoid ?? [], current: current)
    }

    /// 設定に、必ず残す場面(人が選んだ所・手で直した所・案件で入れる約束の言葉がある所)と、作り方や文で頼まれた目安を足したもの
    private func adding(_ scenes: [AutoEditShotHint], to settings: AutoEditSettings, protected: ProjectSnapshot? = nil,
                        for snapshot: ProjectSnapshot) -> AutoEditSettings {
        let handmade = protected.map(VM3Keep.hints) ?? []
        let all = AutoEditScenes.merged(handmade + scenes + SponsorCheck.mustSayKeeps(project.sponsorBrief, snapshot: snapshot))
        let mood = onlyClipID == nil ? AutoEditOrder.musicMood(talk.request) : nil
        let subject = AutoEditOrder.subject(in: talk.request)
        guard !all.isEmpty || settings.planHints != nil || roundStyle != nil || protected != nil || mood != nil || subject != nil else {
            return settings
        }
        var hints = settings.planHints ?? AutoEditPlanHints()
        hints.keeps = all
        roundStyle?.apply(to: &hints, pace: settings.pace)
        if let mood {
            hints.musicMood = mood.rawValue
            hints.songs = []
        }
        if let subject { hints.subject = subject }
        // 手直しを守る作り直しは、前に作った作品がそのまま元になる。曲の下で小さくした音を、もう一度小さくしない。技も並べ直さない
        if protected != nil {
            hints.ambientLevel = 1
            hints.board = nil
        }
        var result = settings
        result.planHints = hints
        return result
    }

    /// 作って、いまの動画と置き換える。points: AI に頼むとき、ボタンに出したポイント(nil なら無料で作る)
    private func startBuild(_ job: Job, points: Int? = nil) {
        guard buildID == nil, !analysis.isRunning else { return }
        let aiCut = points != nil
        let beforeBuilding = project.snapshot()
        // 手で直した所が消える作り直しでは、先に控えを残す
        if job.protected == nil, beforeBuilding.autoEditReport != nil {
            guard let id = recoveryProjectID, ProjectLibrary.shared.saveBeforeRebuild(id: id, snapshot: beforeBuilding) else {
                tell(String(localized: "控えを保存できませんでした。空き容量を確かめてください。"), offersFree: false)
                return
            }
        }
        let original = reading.wantsSong ? EditMusic.removed(from: job.source) : EditMusic.input(job.source, request: talk.request)
        /// 「曲を変えて」と頼まれたときの、いまの曲(同じ曲を選ばない)
        let oldSong = reading.wantsSong ? job.source.audio.bgmName : nil
        let chosenSettings = EditMusic.settings(job.settings, for: original, request: talk.request)
        let submittedTalk = talk
        let submittedReading = reading
        let submittedRound = round
        /// 作り直しに使わなくても、記録には残す決めごと(タイトルなど)
        let keptSettings = settings
        /// できあがりの設定
        let usedSettings = used.settings
        // 「最初の5秒は切らないで」(直しのときは、もう残す場面に入っている)
        let jobKeeps = submittedTalk.isFollowUp ? job.keeps
            : AutoEditScenes.merged(job.keeps + AutoEditChat.hints(for: submittedReading.keepTimes, in: original, keeps: true))
        let requested = adding(jobKeeps, to: chosenSettings, protected: job.protected, for: original)
        let keptScenes = requested.planHints?.keeps ?? []
        let wishes = cutWishes(requested, snapshot: original, current: job.current)
        /// 切ってほしいと言われた時刻の所(直しのときは、いまの動画の時刻)
        let seen = job.protected == nil && submittedTalk.isFollowUp ? beforeBuilding : original
        let askedCuts = AutoEditChat.hints(for: submittedReading.cuts, in: seen)
        /// 前に切ってもらった所の記録(直しでは、また出さない。「全部使って」と言われたら忘れる)
        let cutBefore = submittedTalk.isFollowUp && !AutoEditOrder.requestsAllFootage(submittedRound.wish) ? beforeBuilding.autoEditReport : nil
        let unasked = VM3Keep.rebase(askedCuts, from: seen, to: original)
            + (job.protected == nil ? EditKeeps.subtracting(jobKeeps, from: cutBefore?.askedCuts(in: original) ?? []) : [])
        let firstOrder = submittedTalk.isFollowUp
            ? beforeBuilding.autoEditReport?.recipe?.initialOrder ?? submittedTalk.initialRequest
            : submittedTalk.request
        let previousRestored = submittedTalk.isFollowUp
            ? beforeBuilding.autoEditReport?.recipe?.restoredKeeps.map { EditKeeps.intersection($0, jobKeeps) }
            : nil
        let sendsVideo = aiCut && look(original) == .video
        player.pause()
        let speaker = aiCut ? 0 : VM3Retake.speaker
        var cleanup = TalkCleanupOptions(settings: requested)
        cleanup.retakeLevel = VM3Retake.level(VM3Retake.votes(speaker))
        // 話が中心のクリップ(声が 35% 以上)だけ整理する。一言二言しか話していない旅行・家族の動画は触らない
        cleanup.minimumSpeechShare = 0.35
        let buildEnd = cleanup.isEnabled ? 0.8 : 1.0
        let buildStart = aiCut ? 0.42 : 0.08
        // 「流行りの作り方」の仕上げ(字幕・色・音・最初の文字)。手直しを守る作り直しでは、いまの作品に付いているのでしない
        let madeTrend = roundTrend
        let usesTrend = roundStyle != nil
        let pick = usesTrend && job.protected == nil ? madeTrend : TrendPick()
        // 前に付けた字幕は、元の動画から作り直しても付ける
        let hadCaptions = submittedTalk.isFollowUp && !beforeBuilding.subtitles.isEmpty
        /// 作り方で付けた字幕を、編集画面で消してあるか
        let deletedCaptions = submittedTalk.isFollowUp && !hadCaptions && HandEdits.exist(in: beforeBuilding)
        let wantsCaptions = !submittedReading.removesCaptions
            && (submittedReading.wantsCaptions || hadCaptions || (pick.style != nil && pick.makesCaptions && !deletedCaptions))
        let makesCaptions = wantsCaptions && TrendFinisher.CaptionWork(original) == .make
        let captionScopes = CaptionScopes(project: recoveryProjectID, hasBrief: project.sponsorBrief != nil)
        let appliedPattern = activeVideoPattern
        let idForBuild = UUID()
        buildID = idForBuild
        wasStopped = false
        buildingWithAI = aiCut
        balanceBefore = nil
        readingTitle = nil
        confirmsStop = false
        chat.stage = .working
        analysis.run(title: String(localized: "おまかせ編集で作成中")) { reportAll in
            // 最後に字幕を作るときは、その分を残しておく
            let report: (Double) -> Void = { value in
                reportAll(makesCaptions && value > 0.42 ? 0.42 + (value - 0.42) * 0.8 : value)
            }
            let meter = AutoBuildMeasure(ai: aiCut, clip: false)
            defer {
                meter.end(cancelled: Task.isCancelled)
                if buildID == idForBuild && !Task.isCancelled {
                    buildID = nil
                    buildingWithAI = false
                    readingTitle = nil
                }
            }
            // 1) スタイルが「おまかせ」なら素材から決める
            var snapshot = VideoPatternRules.prepared(original, pattern: appliedPattern)
            var current = try await Self.resolvedSettings(requested, snapshot: snapshot) { fraction in report(0.04 * fraction) }
            // 色は、スタイルの色味の代わりに、作り方の色を仕上げで付ける
            let colorsClips = current.applyLook
            if usesTrend { current.applyLook = false }
            var pickedSong: String? = nil
            var candidates: [HighlightSegment]? = nil
            var aiNotes: [String] = []
            var talkOptions = cleanup
            /// AI が「詰めずに残す」と選んだ間
            var aiPauses: [AutoEditShotHint] = []
            var requests: [AutoEditReport.Request] = []
            var reasons: [AutoEditReport.Reason] = []
            var moments: [AutoEditReport.Moment] = []
            // 話した言葉を端末の中で文字にして、言い直し・言いよどみを探す係(ポイントは使わない)
            let reader = SpokenReader(originals: original.clips, captions: original.subtitles,
                                      options: SpokenTidy.Options(retakes: cleanup.cutRetakes,
                                                                  fillers: cleanup.cutNonSpeech && cleanup.cutFillers,
                                                                  level: cleanup.retakeLevel)) { title in
                guard buildID == idForBuild else { return }
                readingTitle = title
            }
            // 1.5) AI カット: 写真と言葉(または小さくした動画)を送り、起承転結で残す所を受け取って planHints(shots だけを使う)に入れる。
            //      うまくいかなければ、ここで止めて伝える(黙って別の作り方にしない)
            if let points {
                do {
                    let received: CutAnswer
                    if let answer, answer.clips == snapshot.clips {
                        received = answer
                    } else {
                        let package: AICutEditor.Sent
                        if let sending, sending.package.clips == snapshot.clips, sending.package.isVideo == sendsVideo {
                            // 答えが届かなかっただけなので、同じものを送り直す
                            package = sending.package
                        } else {
                            let wasPaid = isPaid
                            forgetAnswer()
                            // 続きから作れないときは、値段を出し直す(ボタンに出していないポイントを使わない)
                            if wasPaid { throw AICutError.priceChanged }
                            // 字幕が無ければ、端末の中で聞き取った言葉を文字で渡す(ボタンの下に、送ることを書いてある)
                            let heard = sendsVideo ? [:] : try await reader.lines(in: snapshot) { fraction in report(0.04 + 0.1 * fraction) }
                            let input = try await AICutEditor.collect(snapshot: snapshot, source: sendsVideo ? .video : .quick, heard: heard) { fraction in
                                report(sendsVideo ? 0.04 + 0.16 * fraction : 0.14 + 0.06 * fraction)
                            }
                            package = try AICutEditor.prepare(input, targetSeconds: current.targetDuration, wishes: wishes,
                                                              clips: snapshot.clips, price: points)
                            guard buildID == idForBuild else {
                                package.discard()
                                throw CancellationError()
                            }
                            sending = Sending(package: package, balance: balance)
                        }
                        try Task.checkCancellation()
                        report(0.22)
                        // 送り直したときも、初めに送る前のポイントと比べる
                        balanceBefore = sending?.balance ?? balance
                        let plan = try await AICutEditor.answer(to: package)
                        received = CutAnswer(clips: package.clips, plan: plan, usesHeard: package.usesHeard)
                        if buildID == idForBuild {
                            answer = received
                            sending = nil
                        }
                    }
                    try Task.checkCancellation()
                    report(0.4)
                    guard let applied = AICutEditor.hints(from: received.plan, clips: snapshot.clips, base: current.planHints) else {
                        tellAI(String(localized: "使える場面が見つかりませんでした。"), forgets: true)
                        return
                    }
                    current.planHints = applied.hints
                    current.targetDuration = max(1, applied.seconds)
                    candidates = []
                    // 話の中身が分かる AI が残す所を選んだときは、字幕の言葉だけでの推測では言い直しを切らない。
                    // 端末で読んだ言葉と音の間の両方で確かめた所だけを切る(AI の選ぶ秒は粗く、前の回が残ることがある)
                    if sendsVideo || received.usesHeard || !snapshot.subtitles.isEmpty { talkOptions.retakesByWordsOnly = true }
                    aiPauses = AICutEditor.pauses(from: received.plan, clips: snapshot.clips)
                    requests = AutoEditFreeVerification.fromAI(received.plan.requests ?? [])
                    if requests.isEmpty, !wishes.order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        aiNotes.append(String(localized: "希望どおりに編集できたか、プレビューで確認してください。"))
                    }
                    reasons = (received.plan.removed ?? []).map {
                        AutoEditReport.Reason(clip: $0.clip, start: $0.start, end: $0.end, text: $0.reason, kind: "ai")
                    }
                    moments = (received.plan.moments ?? []).map {
                        AutoEditReport.Moment(clip: $0.clip, start: $0.start, end: $0.end, text: $0.words)
                    }
                    let summary = AICutEditor.summary(received.plan)
                    if !summary.isEmpty { aiNotes.append(summary) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    fail(error, sendingVideo: sendsVideo)
                    return
                }
            }
            // 2) 曲が無く「BGM なし」と頼まれていなければ、用意された曲から合う曲を選んでつける
            //    (ビート合わせに使うので組み立ての前に。選べなくても BGM なしで作り、そう伝える)
            var musicNote: String? = nil
            if !EditMusic.hasMusic(snapshot), current.wantsMusic != false {
                report(aiCut ? 0.41 : buildStart - 0.03)
                let length = current.targetDuration > 0 ? current.targetDuration : snapshot.totalDuration
                do {
                    if let picked = try await AutoEditMusicPicker.pick(settings: current, length: length, avoiding: oldSong) {
                        snapshot.audio.bgmURL = picked.url
                        snapshot.audio.bgmName = picked.name
                        snapshot.audio.bgmSourceStart = 0
                        pickedSong = picked.url.lastPathComponent
                        // 前の曲の拍のマーカーは、新しい曲には合わないので消す
                        snapshot.markers.removeAll { $0.fromBGM }
                        current.useBGMBeats = appliedPattern == nil ? true : chosenSettings.useBGMBeats
                        musicNote = String(localized: "BGM に「\(BGMTrack.displayName(forStoredName: picked.name))」をつけました。あとで別の曲に変えられます")
                    } else {
                        musicNote = String(localized: "合う曲を用意できなかったため、BGM なしで作りました")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    musicNote = String(localized: "曲を読み込めなかったため、BGM なしで作りました。通信できる場所で「BGMを選ぶ」から入れられます")
                }
            }
            try Task.checkCancellation()
            // 切るか迷って残した所で、前の回に選んだ答え(作り直しても、また聞かずにそのとおりにする)
            let answered = AutoEditReport.answeredDoubts(beforeBuilding.autoEditReport, originals: original.clips)
            // 詰めず、聞きもしない所: 必ず残す場面・AI が「詰めずに残す」と選んだ間・前の回に「そのまま」を選んだ所
            let untouched = keptScenes + aiPauses
                + answered.filter { $0.removed == false }.compactMap { $0.hint(in: original.clips) }
            let unwanted = answered.filter { $0.removed == true }.compactMap { $0.hint(in: original.clips) }
            // 超えてはいけない長さがあるときは、その少し手前を目ざす。前は、5 分 4 秒の動画に「5分に収めて」と頼んでも、
            // ほとんど同じ長さなので全部使ってよいことになり、書き出せない長さのまま「できた」と出ていた
            let most = ceiling(for: requested)
            // 余裕があれば(5 分まで書き出せて、頼まれたのは 1 分)、頼まれた長さをそのまま目ざす。できあがりは、頼まれた長さより 1 割ほど長くなることがある
            if !aiCut, let most, current.targetDuration > 0, current.targetDuration * 1.15 + 5 > most,
               CompositionBuilder.totalDuration(for: snapshot) > most {
                current.limit(to: most)
                current.targetDuration = min(current.targetDuration, LengthFit.aim(under: most))
            }
            let buildSnapshot = snapshot
            let buildSettings = current
            let buildHighlights = candidates
            var missedBeats = false
            /// スケボー・スノボで、技を並べて作ったときの、場面の役割など
            var board: BoardCut? = nil
            let made = try await AutoEditor.build(snapshot: buildSnapshot,
                                                  settings: buildSettings,
                                                  highlights: buildHighlights,
                                                  readSpoken: { clips in
                                                      try await reader.plan(in: clips) { fraction in
                                                          report(buildStart + (buildEnd - buildStart) * (0.72 + 0.13 * fraction))
                                                      }
                                                  },
                                                  foundBeats: { missedBeats = !$0 },
                                                  foundBoard: { board = $0 },
                                                  progress: { fraction in
                                                      report(buildStart + (buildEnd - buildStart) * fraction)
                                                  })
            if Task.isCancelled { return }
            // 話の整理(声の無い所・言い直し・調べ物)。「全部使う」でも同じようにかける。
            // 整理に失敗しても作った動画はそのまま使う(途中で止めたときだけ何もしない)
            var plan = TalkCleanupPlan()
            if talkOptions.isEnabled {
                do {
                    let spoken = try await reader.dropsForCleanup(in: made.clips, share: talkOptions.minimumSpeechShare) { fraction in
                        report(0.8 + 0.1 * fraction)
                    }
                    plan = try await TalkCleanup.plan(snapshot: made, subtitles: made.subtitles, options: talkOptions,
                                                      spoken: spoken) { fraction in
                        report(0.9 + 0.1 * fraction)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    plan = TalkCleanupPlan()
                }
                if Task.isCancelled { return }
                let safe = AutoEditScenes.outputRanges(of: untouched, originals: original.clips, in: made)
                plan.protect(safe)
                func isFree(_ item: (start: Double, end: Double)) -> Bool {
                    !safe.contains { $0.start < item.end && $0.end > item.start }
                }
                if talkOptions.cutRetakes {
                    // 詰めたあとの並びで聞き直して、続けて聞こえてしまう言い直しの前の回を外す
                    let again = try await reader.retakes(in: made, cuts: plan.cuts.map { (start: $0.start, end: $0.end) })
                    plan.add(again.filter(isFree), reason: .retake)
                }
                // 前の回に「外す」を選んだ所
                plan.add(AutoEditScenes.outputRanges(of: unwanted, originals: original.clips, in: made).filter(isFree), reason: .chosen)
                // 整理で、頼んだ長さから大きく縮まないようにする
                if current.targetDuration > 0 {
                    plan.limit(to: CompositionBuilder.timelineLayout(for: made).last?.end ?? 0)
                }
            }
            // 残す話を決めるときに外した、言い直し・言いよどみ(お知らせの数と、カットした場面の理由に入れる)
            let dropped = AutoEditReport.droppedTalk(reader.planned, originals: original.clips, built: made.clips)
            plan.count(dropped)
            // 作品のコピーにすべての変更を適用する。
            // 失敗、中止、解析中の別編集では現在の作品を置き換えない。
            guard !Task.isCancelled, project.snapshot() == beforeBuilding, !made.clips.isEmpty else {
                if !Task.isCancelled { tellFailure() }
                return
            }

            let completed = EditorProject()
            completed.restore(made)
            TalkCleanup.mark(dropped, built: made, on: completed)
            if !plan.isEmpty { TalkCleanup.apply(plan, to: completed) }

            // 切ってよいか決めきれない所は、切らずに結果の画面で選んでもらう(DoubtTaste で、聞かないことも選べる)
            var doubts = answered
            var removedUnasked: [AutoEditReport.Doubt] = []
            if talkOptions.cutRetakes, DoubtTaste.current != .keep {
                let tidy = completed.snapshot()
                let decided = AutoEditScenes.outputRanges(of: untouched, originals: original.clips, in: tidy)
                let unsure = try await reader.doubts(in: tidy).filter { item in
                    !decided.contains { $0.start < item.end && $0.end > item.start }
                }
                var found = AutoEditReport.doubts(unsure, built: tidy, originals: original.clips)
                if DoubtTaste.current == .remove {
                    found = completed.removeDoubts(found, originals: original.clips)
                    removedUnasked = found.filter { $0.removed == true }
                }
                doubts += found
            }

            let builtCopy = TrendFinisher.keepingOpeningCards(of: made, in: completed.snapshot())
            let mergedCopy = EditMusic.hasMusic(original) ? EditMusic.copyTracks(from: original, into: builtCopy) : builtCopy
            var completedSnapshot = VideoPatternRules.finished(mergedCopy, pattern: appliedPattern, settings: chosenSettings)
            let preferences = appliedPattern.map { PatternChoice.read($0.id).accepted }
            preferences?.applyPreferredVolume(to: &completedSnapshot, settings: chosenSettings)
            if let saved = job.protected {
                completedSnapshot.subtitleStyle = saved.subtitleStyle
                guard VM3Keep.valid(saved, completedSnapshot) else {
                    tell(String(localized: "手で直した所を守れないので、変えていません。"), fix: .none)
                    return
                }
            }
            if submittedReading.removesCaptions { completedSnapshot.subtitles = [] }
            // 「最初の5秒を切って」: 選んだ場面に、まだ残っていれば外す
            let leftovers = AutoEditScenes.outputRanges(of: unasked, originals: original.clips, in: completedSnapshot)
            if !leftovers.isEmpty {
                let trimmed = EditorProject()
                trimmed.restore(completedSnapshot)
                if trimmed.removeOutputRanges(leftovers) > 0.05, !trimmed.clips.isEmpty {
                    completedSnapshot = TrendFinisher.keepingOpeningCards(of: completedSnapshot, in: trimmed.snapshot())
                }
            }
            // 字幕は、切り終わった動画の言葉から作る(作れなくても動画は出す)
            var captionTrouble: TrendFinisher.CaptionTrouble? = nil
            if makesCaptions {
                let captions = try await TrendFinisher.captions(for: completedSnapshot, reader: reader, scopes: captionScopes, started: {
                    if buildID == idForBuild { readingTitle = String(localized: "字幕を作っています。") }
                }, progress: { fraction in
                    reportAll(0.88 + 0.12 * fraction)
                })
                completedSnapshot.subtitles = captions.cues
                if !captions.cues.isEmpty { completedSnapshot.canvas.burnInSubtitles = true }
                captionTrouble = captions.trouble
            }
            var close = Set<UUID>()
            if let board { close = await BoardFinisher.closeShots(in: completedSnapshot, cut: board) }
            try Task.checkCancellation()
            let finished = TrendFinisher.finish(completedSnapshot, pick: pick, colors: colorsClips, pickedMusic: pickedSong != nil,
                                                addsBed: !submittedTalk.isFollowUp, board: board, close: close)
            completedSnapshot = finished.snapshot
            var added = finished.added ?? AutoEditReport.Additions()
            added.song = pickedSong
            if pick.style == nil {
                completedSnapshot = TrendFinisher.keepingOpening(beforeBuilding.autoEditReport?.additions, of: original, in: completedSnapshot)
            }
            let kept = job.looks.compactMap(AutoEditChat.Touch.init(recorded:))
            if (kept + submittedReading.touches).contains(.clean(nil)) { await SoundKindFinder.learn(completedSnapshot.clips) }
            for look in kept {
                completedSnapshot = look.apply(to: completedSnapshot, onlyClips: true)
            }
            for touch in submittedReading.touches { completedSnapshot = touch.apply(to: completedSnapshot) }
            // 直しと一緒に頼まれたタイトル(最初に作るときは、設定に入っている)
            let titleWish = submittedTalk.isFollowUp ? submittedReading.title : nil
            let opening = Self.shownOpening(added, in: completedSnapshot)
                ?? Self.shownOpening(beforeBuilding.autoEditReport?.additions, in: completedSnapshot)
            var addedBefore = beforeBuilding.autoEditReport?.additions
            if let titleWish {
                let plain = completedSnapshot
                completedSnapshot = AutoEditChat.titled(plain, titleWish, settings: chosenSettings, opening: opening)
                added = added.followingOpening(from: plain, to: completedSnapshot)
                addedBefore = addedBefore?.followingOpening(from: plain, to: completedSnapshot)
            }
            // 超えてはいけない長さを少しだけ超えたときは、静かな所を詰めて収める(前は、1 秒超えただけでも書き出せなかった)。
            // 「15秒に」のように数字で頼まれた長さも、詰められるなら、ちょうどにする(前は、16 秒のままのことがあった)。
            // 動画の型に合わせて切ったときは、型をくずさない
            let goals = [appliedPattern == nil ? submittedRound.stated : nil, most].compactMap { $0 }
            for goal in Set(goals).sorted() where goal > 0 && CompositionBuilder.playbackDuration(for: completedSnapshot) > goal + 0.04 {
                let untouched = AutoEditScenes.merged(keptScenes + aiPauses + LengthFit.hints(for: moments, in: original.clips)
                    + (board?.tries ?? []))
                let fitted = try await LengthFit.fit(completedSnapshot, to: goal,
                                                     keeps: AutoEditScenes.outputRanges(of: untouched, originals: original.clips, in: completedSnapshot),
                                                     onBeat: current.useBGMBeats)
                // 手で直した所を守れないときは、長いままにする
                if case .done(let result) = fitted, job.protected.map({ VM3Keep.valid($0, result.snapshot) }) ?? true {
                    reasons += LengthFit.reasons(for: result.cuts, in: completedSnapshot, originals: original.clips)
                    completedSnapshot = result.snapshot
                }
            }
            // 切った所に、隠してあった顔などがあれば、つなぎの効果の間に見えないようにする
            MosaicCarry.removeRevealingEffects(from: &completedSnapshot.clips,
                                               known: [original] + MosaicCarry.states(of: beforeBuilding))
            let finalLength = CompositionBuilder.playbackDuration(for: completedSnapshot)
            guard !completedSnapshot.clips.isEmpty, finalLength.isFinite, finalLength > 0.05 else {
                let text = String(localized: "残せる場面がなかったので、変えていません。")
                if aiCut {
                    tellAI(text, fix: .none, forgets: true)
                } else {
                    tell(text, fix: .none)
                }
                return
            }
            // 「もう少し短く」なのに短くならないようなときは、何も変えない
            if !aiCut, let quick = submittedRound.quick {
                let difference = finalLength - CompositionBuilder.playbackDuration(for: beforeBuilding)
                // 技を並べた動画の「もっとゆっくり」は、1 場面の長さで見る(「15秒以内で」と頼まれた動画は、長さが変わらない)
                func pace(_ made: ProjectSnapshot) -> Double { CompositionBuilder.playbackDuration(for: made) / Double(max(1, made.clips.count)) }
                let isCalmer = quick == .slower && board != nil && pace(completedSnapshot) > pace(beforeBuilding) * 1.05
                let isDone = quick.addsFootage ? difference > 0.4 || isCalmer : difference < -0.4
                guard isDone else {
                    tell(AutoEditChat.cannot(quick), fix: .none)
                    return
                }
            }
            // 素材が頼んだ長さに足りないときは、そう伝える(黙って短い動画になると、長さを無視したように見える)
            var notes: [String] = aiNotes
            /// 会話に出す一言(ほかの細かいことは「くわしい結果」に)
            var remarks: [String] = []
            if let style = pick.style { notes.insert(String(localized: "「\(style.name)」の作り方で仕上げました"), at: 0) }
            if job.protected != nil, VM3Keep.missed(target: requested.targetDuration, actual: finalLength, automatic: requested.automaticLength),
               finalLength > requested.targetDuration * 1.1 {
                let seconds = Int(finalLength.rounded(.up))
                notes.append(String(localized: "手で直した所を守った結果、仕上がりは約\(seconds)秒です。もっと短くするには「はじめから作り直す」を選んでください。"))
                remarks.append(String(localized: "これ以上は短くできません。"))
            } else if !aiCut, !keptScenes.isEmpty, requested.targetDuration > 0, !requested.automaticLength,
               finalLength > requested.targetDuration * 1.15 {
                notes.append(String(localized: "必ず残す場面を優先したため、選んだ長さより長くなりました"))
            }
            if let stated = submittedRound.stated, let short = AutoEditChat.shortfall(asked: stated, actual: finalLength) { remarks.append(short) }
            // 「1分以内に」は、短くてもよい。無料で作るときの current は、上限の少し手前にしてあることがある
            let aimed = aiCut ? current.targetDuration : requested.targetDuration
            if !requested.automaticLength, requested.most == nil, aimed > 0, finalLength < aimed * 0.8 {
                notes.append(String(localized: "素材が足りないため、\(AutoEditOrder.durationText(aimed))ではなく\(AutoEditOrder.durationText(finalLength))になりました。クリップを足すと長くできます"))
            }
            if let summary = plan.summaryText { notes.append(summary) }
            if !removedUnasked.isEmpty {
                notes.append(String(localized: "切るか迷った所を \(removedUnasked.count) か所、聞かずに外しました"))
            }
            // 同じ理由(許可が無いなど)で言い直しも調べられなかったときは、字幕のほうの一言だけにする
            if let trouble = reader.troubleText, captionTrouble?.isAboutReading != true { notes.append(trouble) }
            if let captionTrouble {
                notes.append(captionTrouble.text)
                remarks.append(captionTrouble.shortText)
            } else if submittedReading.wantsCaptions, completedSnapshot.subtitles.isEmpty {
                remarks.append(String(localized: "字幕にできる声がありません。"))
            }
            if let musicNote { notes.append(musicNote) }
            if missedBeats { notes.append(Self.missedBeatsNote) }
            if let preferences {
                let matched = preferences.matchingResult(completedSnapshot, settings: chosenSettings, seconds: finalLength)
                if let line = PatternChoice.appliedNote(matched, music: EditMusic.hasMusic(completedSnapshot)) {
                    notes.append(line)
                }
            }

            /// 長さを頼まれたか(直しのときの長さは、頼まれなければ、いまの長さ)
            let asksLength = !submittedTalk.isFollowUp || submittedRound.length != nil
            if !aiCut {
                var checked = requested
                if case .set(let title)? = titleWish {
                    checked.addTitleCard = true
                    checked.titleText = title
                } else if titleWish == .remove {
                    checked.addTitleCard = false
                }
                requests = AutoEditFreeVerification.evaluate(original: original, output: completedSnapshot, settings: checked,
                                                             keeps: keptScenes, wish: submittedTalk.request, reading: submittedReading,
                                                             before: submittedTalk.isFollowUp ? submittedRound.before : nil, asksLength: asksLength,
                                                             limit: most)
            } else {
                // AI の自己申告とは別に、完成したタイムライン上でも長さと保護区間を照合する。
                if !requested.automaticLength, asksLength {
                    requests.insert(AutoEditFreeVerification.lengthResult(
                        original: original, output: completedSnapshot, settings: requested, actual: finalLength,
                        originalSeconds: CompositionBuilder.playbackDuration(for: original), limit: most
                    ), at: 0)
                }
                requests += keptScenes.map {
                    AutoEditFreeVerification.keepResult(hint: $0, original: original, output: completedSnapshot)
                }.filter { !submittedTalk.isFollowUp || $0.result != .done }
            }
            if submittedReading.wantsCaptions {
                requests.append(AutoEditFreeVerification.captionResult(output: completedSnapshot))
            }
            // 何をカットしたかの記録(結果の画面と、あとから「戻す」ため)
            reasons += AutoEditReport.reasons(for: dropped)
            reasons += AutoEditReport.reasons(for: plan, built: made, originals: original.clips)
            reasons += removedUnasked.map(\.reason)
            var recorded = chosenSettings
            recorded.useBGMBeats = current.useBGMBeats
            if job.protected != nil {
                // 手直しを守る作り直しでは使わなかったもの。元の動画から作り直すときに要る
                recorded.addTitleCard = keptSettings.addTitleCard
                recorded.planHints = keptSettings.planHints
            }
            if !asksLength, !submittedRound.isRedo, !submittedRound.startsOver {
                // いまの長さを目ざして作っただけなので、頼まれた長さとしては残さない
                // (前は、このあと「スケボー風にして」と頼むと、だれも頼んでいない長さちょうどの動画になった)
                recorded = recorded.withLength(of: usedSettings)
                if let most = submittedRound.most { recorded.limit(to: most) }
            }
            var recordedTrend = madeTrend
            if let titleWish { AutoEditChat.remember(titleWish, replacesOpening: opening != nil, settings: &recorded, trend: &recordedTrend) }
            if let captions = submittedReading.captions { recordedTrend.captions = captions }
            var edit = AutoEditReport(
                original: VideoPatternRules.prepared(original, pattern: appliedPattern),
                reasons: reasons, requests: requests, notes: notes, usedAI: aiCut,
                recipe: AutoEditReport.Recipe(settings: recorded, order: submittedTalk.completeOrderText,
                                              keeps: AutoEditScenes.merged(jobKeeps), initialOrder: firstOrder,
                                              restoredKeeps: previousRestored)
            )
            edit.recipe?.retakeSpeaker = speaker
            let looks = (submittedTalk.isFollowUp ? beforeBuilding.autoEditReport?.recipe?.looks ?? [] : [])
                + submittedReading.touches.compactMap(\.recordName)
            edit.recipe?.looks = looks.isEmpty ? nil : looks
            if usesTrend { edit.recipe?.trendPick = recordedTrend }
            edit.additions = AutoEditReport.Additions.merged(added, addedBefore, in: completedSnapshot)
            edit.inheritFirst(from: beforeBuilding.autoEditReport)
            if aiCut {
                edit.moments = moments.isEmpty ? nil : moments
            } else {
                edit.inheritMoments(from: beforeBuilding.autoEditReport)
            }
            if let cutBefore, let first = cutBefore.firstOriginal {
                edit.rememberAskedCuts(cutBefore.recipe?.askedCuts ?? [], in: first, shown: completedSnapshot.clips)
            }
            edit.rememberAskedCuts(askedCuts, in: seen, shown: completedSnapshot.clips)
            // 手直しを守る作り直しは、いまの動画から選ぶだけなので、AI が選んだ場面のまま
            if aiCut || (job.protected != nil && beforeBuilding.autoEditReport?.isFromAI == true) { edit.recipe?.fromAI = true }
            edit.doubts = doubts.isEmpty ? nil : doubts
            edit.fillReasons(current: completedSnapshot.clips)
            VideoPatternRules.stamp(&edit, pattern: appliedPattern,
                                    previousID: original.autoEditReport?.recipe?.patternID ?? beforeBuilding.autoEditReport?.recipe?.patternID,
                                    result: completedSnapshot)
            edit.recipe?.manualBaseline = VM4Baseline.capture(completedSnapshot, carrying: job.protected)
            var finalSnapshot = completedSnapshot
            finalSnapshot.autoEditReport = edit

            guard !Task.isCancelled, project.snapshot() == beforeBuilding else {
                if !Task.isCancelled { tellFailure() }
                return
            }
            // 一度だけ記録する。作り直し前の手動編集と編集記録をまとめて戻せる。
            history.record(project)
            project.restore(finalSnapshot)
            HandEdits.remember(project, kept: job.protected != nil && HandEdits.exist(in: beforeBuilding))
            if let id = recoveryProjectID {
                CorrectionMeter.begin(id, finalSnapshot, retry: submittedTalk.isFollowUp)
            }
            if appliedPattern != nil {
                Analytics.shared.track("style_apply", ["mode": aiCut ? "ai" : "free"])
            }
            player.seek(to: 0)
            meter.completed = true
            finishRound(before: beforeBuilding, remarks: remarks, hint: job.checkHint)
            onApplied(nil)
        } onError: { _ in
            if aiCut {
                tellAI(String(localized: "動画を作れませんでした。"))
            } else {
                tell(String(localized: "動画を作れませんでした。"))
            }
        }
    }

    private func tellFailure() {
        if onlyClipID != nil {
            tell(String(localized: "直せませんでした。"))
        } else if usesAI {
            tellAI(String(localized: "動画を作れませんでした。"))
        } else {
            tell(String(localized: "動画を作れませんでした。"))
        }
    }

    /// できあがりを会話に出して、直したい所を聞けるようにする。remarks: うまくいかなかったこと。hint: 見てほしいこと
    private func finishRound(before: ProjectSnapshot, remarks: [String], hint: String? = nil) {
        let wasChange = round.isChange && !round.isRedo
        let quick = usesAI ? nil : round.quick
        let keepsPick = round.isChange
        showsMade = true
        startsFromFirst = false
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
        forgetAnswer()
        balanceBefore = nil
        photosOnly = false
        AutoEditDraft.order = ""
        AutoEditDraft.trend = TrendPick()
        adoptRecipe(keepsPick: keepsPick)
        // 入力欄に戻してある文は、閉じても残す
        if !orderText.isEmpty { saveDraft() }
        refreshFirstBase()
        refreshResult()
        noteSong(before)
        let after = project.snapshot()
        let seconds = CompositionBuilder.playbackDuration(for: after)
        if !wasChange {
            chat.say(AutoEditChat.headline(seconds: seconds, original: result?.before ?? seconds))
        } else if AutoEditChat.looksSame(before, after) {
            chat.say(String(localized: "変わった所はありませんでした。"))
        } else {
            chat.say(quick.map(AutoEditChat.done) ?? String(localized: "直しました。"))
        }
        for remark in remarks { chat.say(remark, as: .trouble) }
        if let hint { chat.say(hint) }
        chat.showResult()
        EditorHaptics.success()
    }

    /// ビートに合わせると選んであるのに、曲のビートを読み取れなかったときの一言
    static var missedBeatsNote: String {
        String(localized: "曲のビートを読み取れなかったので、カットはビートに合わせていません")
    }
}

extension PatternPreferences {
    func applyPreferredVolume(to result: inout ProjectSnapshot, settings: AutoEditSettings) {
        guard settings.wantsMusic != false else { return }
        sound(&result)
    }

    // 完成時に採用内容と一致する項目だけを報告する。保存済みの好みは書き換えない。
    func matchingResult(_ result: ProjectSnapshot, settings: AutoEditSettings, seconds: Double) -> Self {
        let style = result.subtitleStyle
        let hasText = !result.subtitles.isEmpty
        let hasMusic = EditMusic.hasMusic(result) && settings.wantsMusic != false
        let matched = fields.filter { field -> Bool in
            switch field {
            case .size:
                return hasText && size == Double(style.sizeRatio)
            case .position:
                return hasText && position == style.position.rawValue
                    && (x ?? 0) == style.offsetX && (y ?? 0) == style.offsetY
            case .design:
                return hasText && color == style.color.rawValue
                    && (background == nil || background == style.hasBackground)
                    && (template == nil || template == style.template.rawValue)
            case .music:
                return hasMusic && music == true
            case .volume:
                guard hasMusic, let volume else { return false }
                return (result.audio.bgmURL == nil || result.audio.bgmVolume == Float(volume))
                    && result.narration.allSatisfy { !$0.isMusic || $0.volume == Float(volume) }
            case .pace:
                return pace == settings.pace.rawValue
            case .length:
                guard let length, !settings.automaticLength else { return false }
                return settings.targetDuration == length.rounded() && abs(seconds - length.rounded()) < 1
            case .silence:
                return !settings.cutNonSpeech
            case .retakes:
                return !settings.cutRetakes
            }
        }
        var reported = PatternPreferences()
        reported.accept(self, fields: Set(matched))
        return reported
    }
}

// MARK: - おまかせ編集の部品

/// おまかせ編集・スライドショーの「BGMを選ぶ」: 用意された曲(BGMLibrarySection。「使う」で project の BGM になる)と、
/// ファイルアプリから選ぶ。ファイルで選んだ結果は onFilePicked で返し、シートが閉じてから呼んだ側で取り込む
private struct AutoEditBGMPickerSheet: View {
    @Bindable var project: EditorProject
    let onFilePicked: (Result<[URL], Error>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isImporterPresented = false
    /// 「用意された曲」の試聴(シートを閉じたときに止める。BGMLibrarySection は再生を持たない)
    @State private var bgmPreview = BGMPreviewPlayer()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        isImporterPresented = true
                    } label: {
                        Label("ファイルから選ぶ", systemImage: "folder")
                    }
                } footer: {
                    Text("Apple Music の曲は使えません")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                .listRowBackground(VM.Palette.surface)
                BGMLibrarySection(project: project, player: bgmPreview)
            }
            .scrollContentBackground(.hidden)
            .vmScreenBackground()
            // 曲の一覧の読み込みと試聴の停止は、行ごとではなく画面全体で(BGMLibrarySection.swift)
            .task { await BGMTrackStore.shared.loadCatalog() }
            .onDisappear { bgmPreview.stop() }
            .navigationTitle("BGMを選ぶ")
            .navigationBarTitleDisplayMode(.inline)
            .vmBarBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
            .fileImporter(isPresented: $isImporterPresented,
                          allowedContentTypes: autoEditAudioTypes,
                          allowsMultipleSelection: false) { result in
                onFilePicked(result)
                dismiss()
            }
        }
        .vmScheme()
    }
}

#if DEBUG
/// 会話を通しで動かすテスト(AutoEditChatFlowTests)の手と目。書く・押す代わりに頼みを入れ、会話の様子を受け取る
@MainActor
final class AutoEditChatProbe {
    /// これから行うこと(1 つ終わるごとに、次へ進む)
    var waiting: [AutoEditChatAction] = []
    fileprivate(set) var isBusy = true
    fileprivate(set) var chat = AutoEditChat()
    fileprivate(set) var offer = AutoEditChatOffer()
    fileprivate(set) var result: AutoEditChatResult?
    /// 「もう一度」に出ているポイント
    fileprivate(set) var retryPrice: String?
    /// 引かれたポイントの続きがあるか
    fileprivate(set) var continues = false
    /// 「続きを作らなくていいですか？」と聞いているか
    fileprivate(set) var asksToGiveUp = false
    /// それへの答え(true: 作らない)
    var givesUp: Bool? { didSet { if givesUp != nil { isBusy = true } } }
    /// 作り方のシートで選ぶこと(makes: 「この作り方で作る」を押すか)
    var styles: (pick: TrendPick, makes: Bool)? { didSet { if styles != nil { isBusy = true } } }
    /// 「こだわり設定」で選ぶ長さ
    var length: Double? { didSet { if length != nil { isBusy = true } } }
    /// 入力欄に残っている文
    fileprivate(set) var text = ""
    /// 入力欄に書くだけで、まだ送らない文
    var typed: String? { didSet { if typed != nil { isBusy = true } } }
    /// いまの設定と作り方
    fileprivate(set) var settings = AutoEditSettings()
    fileprivate(set) var trend = TrendPick()
    /// 次に作り始めたら、途中で「キャンセル」を押す
    var stopsNext = false
}
#endif

/// おまかせ編集の書きかけ(アプリを閉じるまで覚えておく。別の作品では使わない)
@MainActor
enum AutoEditDraft {
    static var keeps: [AutoEditShotHint] = []
    static var order = ""
    static var trend = TrendPick()
    static var clipIDs: Set<UUID> = []
    /// クリップ 1 つの編集の書きかけなら、そのクリップ
    static var onlyClipID: UUID?
    /// 開いたらすぐ送る頼み(編集画面の「5分に収める」で、静かな所だけでは足りなかったとき)
    static var wish: String?
}

/// スタイルの見本カード(見本 + 名前)
private struct AutoEditStyleCard: View {
    let style: AutoEditStyle
    let isSelected: Bool
    let action: () -> Void

    private static let width: CGFloat = 104

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                AutoEditStylePreview(style: style)
                    .frame(width: Self.width, height: 138)
                    .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                            .strokeBorder(isSelected ? VM.Palette.accent : VM.Palette.hairline,
                                          lineWidth: isSelected ? 3 : 1)
                    )
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(VM.Font.title)
                                .foregroundStyle(VM.Palette.onAccent, VM.Palette.accent)
                                .padding(6)
                        }
                    }
                Text(style.displayName)
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(1)
            }
            .frame(width: Self.width, alignment: .leading)
            .scaleEffect(isSelected ? 1 : 0.94)
            .opacity(isSelected ? 1 : VM.unselectedCardOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// スタイルの「おまかせ」カード(素材を見てスタイルを決める)
struct AutoEditAutoStyleCard: View {
    let isSelected: Bool
    let action: () -> Void

    private static let width: CGFloat = 104

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                        .fill(VM.Palette.robotSoft)
                    Image(systemName: "sparkles")
                        .font(VM.Font.largeTitle)
                        .foregroundStyle(VM.Palette.robot)
                }
                .frame(width: Self.width, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                        .strokeBorder(isSelected ? VM.Palette.accent : VM.Palette.hairline,
                                      lineWidth: isSelected ? 3 : 1)
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(VM.Font.title)
                            .foregroundStyle(VM.Palette.onAccent, VM.Palette.accent)
                            .padding(6)
                    }
                }
                Text("おまかせ")
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(1)
            }
            .frame(width: Self.width, alignment: .leading)
            .scaleEffect(isSelected ? 1 : 0.94)
            .opacity(isSelected ? 1 : VM.unselectedCardOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 「自動でやること」の 1 行
struct AutoEditSwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(VM.Palette.accent)
        .padding(.horizontal, VM.Space.m)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
    }
}

/// 「自動でやること」の、右のメニューから選ぶ 1 行
struct AutoEditChoiceRow<Choice: View>: View {
    let title: String
    @ViewBuilder let choice: Choice

    var body: some View {
        HStack(spacing: VM.Space.m) {
            Text(title)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            choice
        }
        .padding(.horizontal, VM.Space.m)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
    }
}

/// その行の右に出す、いま選んでいるもの(押すとメニューが開く)
struct AutoEditChoiceLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: VM.Space.xs) {
            Text(text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.up.chevron.down")
                .imageScale(.small)
        }
        .font(VM.Font.caption.weight(.semibold))
        .foregroundStyle(VM.Palette.accent)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }
}

// MARK: - テンプレート(下部パネル)

struct EditorAutoEditTemplatePanel: View {
    let project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    let analysis: EditorAnalysisRunner
    /// 置き換えが終わった後に呼ぶ
    let onApplied: () -> Void

    @State private var pending: AutoEditor.Template?
    @State private var errorText: String?
    @State private var message: String?
    /// 最初にテンプレを適用する前の状態と、最後に適用した結果。パネルを開いたまま続けて別のテンプレを選んだときは、
    /// 前の結果に重ねず最初の状態から作り直す(重ねると素材が前のテンプレの範囲だけになり、タイトルも重なっていた)
    @State private var templateBase: ProjectSnapshot?
    @State private var lastTemplateResult: ProjectSnapshot?
    /// 言いよどみカットを使えないプランで、言いよどみを詰めるテンプレートを選んだ(使うか聞く)
    @State private var fillerChoice: AutoEditor.Template?
    /// いま適用している回(止めたあとに遅れて届いた見出しで、次の回の見出しを書き替えないように)
    @State private var runID = UUID()

    private var confirmIsPresented: Binding<Bool> {
        Binding<Bool>(
            get: { pending != nil },
            set: { newValue in
                if !newValue { pending = nil }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if project.isEmpty {
                Text("クリップを追加してから使えます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else {
                ForEach(AutoEditor.templates) { template in
                    templateRow(template)
                }
            }

            if let errorText {
                Text(errorText)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let message {
                Text(message)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
        .confirmationDialog(String(localized: "言いよどみカットは Standard の機能です"),
                            isPresented: Binding(get: { fillerChoice != nil }, set: { if !$0 { fillerChoice = nil } }),
                            titleVisibility: .visible) {
            Button(String(localized: "言いよどみカットも使う")) {
                if let template = fillerChoice {
                    fillerChoice = nil
                    // 無料プランは試用のポイント(払う前に確認が出る)。払えたら適用する
                    PlanTrial.offer(.fillerCut) {
                        apply(template, cutsFillers: true, trial: true)
                    }
                }
            }
            Button(String(localized: "言いよどみカットなしで適用")) {
                if let template = fillerChoice {
                    fillerChoice = nil
                    apply(template, cutsFillers: false, trial: false)
                }
            }
            Button("キャンセル", role: .cancel) { fillerChoice = nil }
        } message: {
            Text("このテンプレートは、話の中の「えー」「あのー」も詰めます。言いよどみカットを使わずに適用することもできます。")
        }
        .confirmationDialog("「\(pending?.name ?? "")」を適用しますか?",
                            isPresented: confirmIsPresented,
                            titleVisibility: .visible) {
            Button("適用する") {
                if let template = pending {
                    pending = nil
                    // 言いよどみを詰めるテンプレートは、言いよどみカットを使えるプランか試用のポイントが要る
                    // (前はテンプレートからなら無料で使えていた)
                    if usesFillerCut(template), !PlanStore.shared.allows(.fillerCut) {
                        fillerChoice = template
                    } else {
                        apply(template, cutsFillers: true, trial: false)
                    }
                }
            }
            Button("キャンセル", role: .cancel) {
                pending = nil
            }
        } message: {
            Text(confirmMessage)
        }
    }

    /// 適用する前の確認(置き換わるものと、このままではできないこと・時間がかかること)
    private var confirmMessage: String {
        var lines = [String(localized: "クリップの並びや色味が置き換わります。「元に戻す」で戻せます。")]
        if let template = pending {
            if template.settings.useBGMBeats, project.audio.bgmURL == nil {
                lines.append(String(localized: "BGM が無いので、カットはビートに合いません。合わせるときは、先に「BGM・音量」で曲を入れてください。"))
            }
            if readsTalk(template) {
                lines.append(String(localized: "字幕が無いので、iPhone の中で声を文字にして「えー」や言い直しを探します。長い動画では少し時間がかかります。"))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func summary(_ template: AutoEditor.Template) -> String {
        var parts: [String] = [template.settings.style.displayName]
        parts.append(autoEditSeconds(template.settings.targetDuration))
        if let kind = template.kind {
            parts.append(kind.displayName)
        }
        return parts.joined(separator: " ・ ")
    }

    private func templateRow(_ template: AutoEditor.Template) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                Text(summary(template))
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            Spacer(minLength: VM.Space.s)
            EditorPillButton(title: String(localized: "適用"), systemImage: "wand.and.stars", prominent: true) {
                pending = template
            }
            .disabled(analysis.isRunning)
            .opacity(analysis.isRunning ? 0.5 : 1)
        }
        .vmCard(padding: VM.Space.m)
    }

    /// 言いよどみを詰めるのが売りのテンプレートで、字幕が無いか(iPhone の中で話を文字にして探す)
    private func readsTalk(_ template: AutoEditor.Template) -> Bool {
        template.finish == .tempoTalk && project.subtitles.isEmpty
            && project.clips.contains { $0.hasAudio && !$0.isMuted && !$0.isStill && !$0.isReversed }
    }

    /// このテンプレートが言いよどみを詰めるか(字幕があれば、字幕の言葉で探す)
    private func usesFillerCut(_ template: AutoEditor.Template) -> Bool {
        guard !project.subtitles.isEmpty else { return readsTalk(template) }
        let cleanupCuts = template.settings.preferSpeech && template.settings.cutNonSpeech
        return template.finish == .tempoTalk || cleanupCuts
    }

    /// trial: 言いよどみカットの試用のポイントを払った(言いよどみを 1 つも詰めなかったら返す)
    private func apply(_ template: AutoEditor.Template, cutsFillers: Bool, trial: Bool) {
        errorText = nil
        message = nil
        player.pause()
        // 適用する直前の状態(止めたとき・失敗したときはここへ戻す)
        let before = project.snapshot()
        // 直前に適用したテンプレの結果のままなら、そのテンプレをかける前の状態から作り直す。
        // 手で直したあと(結果と違うとき)は、いまの状態を元にする
        let snapshot: ProjectSnapshot
        if let base = templateBase, let last = lastTemplateResult, last == before {
            snapshot = base
        } else {
            snapshot = before
            templateBase = before
        }
        var settings = template.settings
        let lacksMusic = settings.useBGMBeats && project.audio.bgmURL == nil
        if lacksMusic {
            settings.useBGMBeats = false
        }
        // タイトルが空ならスタイルの既定のタイトル(「ある日の記録」など)を使う
        // (前はクリップ名 = 写真アプリの元のファイル名(IMG_1234 など)が入っていた)
        let chosenSettings = settings
        let name = template.name
        let finish = template.finish
        // 話の整理(TalkCleanup.swift)は、話を優先するテンプレだけにかける(風景中心のテンプレを刻まないように)
        let cleanup: TalkCleanupOptions = {
            var options = chosenSettings.preferSpeech ? TalkCleanupOptions(settings: chosenSettings) : TalkCleanupOptions(cutNonSpeech: false, cutRetakes: false, cutLookups: false)
            // 言いよどみは、言いよどみカットを使えるプランか試用のポイントがあるときだけ詰める
            options.cutFillers = cutsFillers
            return options
        }()
        // この回で払った試用
        let paidTrial = trial ? PlanTrial.hold(.fillerCut) : nil
        // 字幕が無いときは、話を文字にして言いよどみを探す(前は、字幕が無いと何も言わずに詰めていなかった)
        let readsSpoken = finish == .tempoTalk && cutsFillers && snapshot.subtitles.isEmpty
        let afterBuild: Double = (finish == nil && !cleanup.isEnabled) ? 1 : 0.7
        let buildShare = readsSpoken ? 0.4 : afterBuild
        let id = UUID()
        runID = id
        analysis.run(title: String(localized: "テンプレートを適用中")) { report in
            // 途中で止めた・失敗したときは、試用のポイントを返す(うまくいったときは、下で決める)
            var heldTrial = paidTrial
            defer { PlanTrial.finish(held: heldTrial, used: false) }
            // 詰めた言いよどみの数(試用のポイントを確定するか返すかに使う)
            var fillerCount = 0
            var missedBeats = false
            let result = try await AutoEditor.build(snapshot: snapshot,
                                                    settings: chosenSettings,
                                                    highlights: nil,
                                                    foundBeats: { missedBeats = !$0 },
                                                    progress: { fraction in
                                                        report(buildShare * fraction)
                                                    })
            if Task.isCancelled { return }
            // 話した言葉を端末の中で文字にして、言いよどみ・言い直しを探す(どこにも送らず、文字にするのにポイントは使わない)
            var spokenPlan = TalkCleanupPlan()
            var spokenTrouble: String?
            if readsSpoken {
                try await HighlightAnalyzer.ensureVoiceRuns(snapshot: result, progress: nil)
                let reader = SpokenReader(originals: snapshot.clips, captions: [],
                                          options: SpokenTidy.Options(retakes: cleanup.cutRetakes, fillers: true)) { title in
                    guard runID == id else { return }
                    analysis.progress?.title = title ?? String(localized: "テンプレートを適用中")
                }
                let spoken = try await reader.dropsForCleanup(in: result.clips, share: 0.35) { fraction in
                    report(buildShare + (afterBuild - buildShare) * fraction)
                }
                if Task.isCancelled { return }
                spokenPlan = TalkCleanup.spokenPlan(snapshot: result, options: cleanup, spoken: spoken)
                spokenTrouble = reader.troubleText
            }
            history.record(project)
            project.restore(result)
            if !spokenPlan.isEmpty {
                fillerCount += spokenPlan.thinkingCount
                TalkCleanup.apply(spokenPlan, to: project)
            }
            if let finish {
                // リール風の仕上げ(無音カット・寄り引き・フラッシュ・キャプションの見た目など)。
                // 途中で止めたら、適用前に戻す(履歴は上で 1 回だけ記録済み)
                do {
                    let summary = try await ReelFinisher.apply(finish, to: project, cutsFillers: cutsFillers) { fraction in
                        report(0.7 + (cleanup.isEnabled ? 0.2 : 0.3) * fraction)
                    }
                    fillerCount += summary.fillerCuts
                } catch {
                    project.restore(before)
                    throw error
                }
            }
            var cleanupNote = spokenPlan.summaryText
            if cleanup.isEnabled {
                // 仕上げのあとに話の整理。途中で止めたら適用前に戻し、ほかの失敗はそのまま使う
                do {
                    let current = project.snapshot()
                    // 仕上げが無いときは、組み立ての続き(buildShare)から進める
                    let base = finish == nil ? afterBuild : 0.9
                    let plan = try await TalkCleanup.plan(snapshot: current, subtitles: current.subtitles, options: cleanup) { fraction in
                        report(base + (1 - base) * fraction)
                    }
                    if Task.isCancelled {
                        project.restore(before)
                        return
                    }
                    if !plan.isEmpty {
                        fillerCount += plan.cuts.filter { $0.reason == .thinking }.count
                        TalkCleanup.apply(plan, to: project)
                        // 先に詰めた言い直し・言いよどみも、数に入れて伝える
                        var counted = plan
                        counted.plannedRetakes += spokenPlan.retakeCount
                        counted.plannedFillers += spokenPlan.thinkingCount
                        cleanupNote = counted.summaryText
                    }
                } catch is CancellationError {
                    project.restore(before)
                    throw CancellationError()
                } catch {
                    // 話の整理ができなくても、適用した分はそのまま使う
                }
            }
            player.seek(to: 0)
            var lines: [String] = []
            if finish != nil && project.subtitles.isEmpty {
                lines.append(String(localized: "「\(name)」を適用しました。「自動字幕」で字幕を入れると、このテンプレの見た目で出ます。"))
            } else {
                lines.append(String(localized: "「\(name)」を適用しました"))
            }
            if let cleanupNote { lines.append(cleanupNote) }
            if let spokenTrouble { lines.append(spokenTrouble) }
            // 言いよどみカットの試用: 詰めたら確定、1 つも無ければポイントを返す
            if heldTrial != nil {
                PlanTrial.finish(held: heldTrial, used: fillerCount > 0)
                heldTrial = nil
                if fillerCount == 0 {
                    lines.append(String(localized: "言いよどみは見つからなかったので、ポイントを戻しました。"))
                }
            }
            if lacksMusic {
                lines.append(String(localized: "BGM が無いので、カットはビートに合わせていません。合わせるときは「元に戻す」で戻し、曲を入れてからもう一度適用してください。"))
            } else if missedBeats {
                lines.append(AutoEditSheetView.missedBeatsNote)
            }
            message = lines.joined(separator: "\n")
            lastTemplateResult = project.snapshot()
            onApplied()
        } onError: { error in
            errorText = String(localized: "もう一度「適用」を押してください。続くときは別のテンプレートをお試しください。\n\n詳細: ") + error.localizedDescription
        }
    }
}

// MARK: - スライドショー

struct SlideshowSheetView: View {
    /// 選んだ写真(アプリ内にコピー済み)
    let images: [URL]
    /// 選んだのに受け取れなかった写真の枚数(この画面で伝える。前は黙って減っていた)
    var skippedCount: Int = 0
    @Bindable var project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    /// note: 読み込めなかった写真があったときの一言(無ければ nil)
    let onApplied: (_ note: String?) -> Void

    @Environment(\.dismiss) private var dismiss

    /// 1 枚あたりの秒数の早見(0.1 秒はコマ撮り用)
    private static let perImageChoices: [Double] = [0.1, 0.2, 0.5, 1, 2, 3, 5]

    private enum Mode: String, CaseIterable, Identifiable {
        case replace, append
        var id: String { rawValue }
        var title: String { self == .replace ? String(localized: "置き換える") : String(localized: "末尾に追加") }
    }

    @State private var perImageSeconds: Double = 3
    @State private var settings: AutoEditSettings = {
        var s = AutoEditSettings()
        s.style = .family
        s.targetDuration = 0
        s.addTitleCard = false
        s.useBGMBeats = false
        return s
    }()
    @State private var useProjectBGM = true
    /// この画面で選んだ BGM(プロジェクトに BGM がないとき)
    @State private var pickedBGM: URL?
    @State private var pickedBGMName: String?
    /// 「BGMを選ぶ」のシート(用意された曲とファイル。AutoEditBGMPickerSheet)を開いているか
    @State private var isBGMImporterPresented = false
    /// シートでファイルから選んだ曲(シートを閉じてから取り込む)
    @State private var pickedBGMFile: Result<[URL], Error>?
    /// 用意された曲を受け取る仮のプロジェクト(スライドショーを作るまで、いまのプロジェクトの BGM は変えない)
    @State private var bgmScratch = EditorProject()
    @State private var mode: Mode = .replace
    @State private var analysis = EditorAnalysisRunner()
    @State private var errorText: String?
    @State private var thumbnails: [URL: UIImage] = [:]

    private var estimatedTotal: Double {
        Double(images.count) * perImageSeconds
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Form {
                    photosSection
                    timingSection
                    styleSection
                    bgmSection
                    if !project.isEmpty {
                        modeSection
                    }
                }
                .scrollContentBackground(.hidden)
                .vmScreenBackground()
                .safeAreaInset(edge: .bottom) {
                    createBar
                }
                if let progress = analysis.progress {
                    ClipFXProgressOverlay(progress: progress) {
                        analysis.cancel()
                    }
                }
            }
            .navigationTitle("スライドショー")
            .navigationBarTitleDisplayMode(.inline)
            .vmBarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") {
                        analysis.cancel()
                        dismiss()
                    }
                }
            }
            // 作成中はスワイプで閉じられないようにする(閉じたあとに結果がプロジェクトに入らないように)
            .interactiveDismissDisabled(analysis.isRunning)
            // 「BGMを選ぶ」: 用意された曲(BGMLibrarySection)と、ファイルから選ぶ(前はファイルアプリしか開かなかった)
            .sheet(isPresented: $isBGMImporterPresented, onDismiss: finishBGMPicker) {
                AutoEditBGMPickerSheet(project: bgmScratch) { result in
                    pickedBGMFile = result
                }
            }
            .onChange(of: isBGMImporterPresented) { _, presented in
                if presented {
                    // 用意された曲の「使用中」の印を、いまこの画面で選んでいる曲に合わせる
                    bgmScratch.audio.bgmURL = pickedBGM
                    bgmScratch.audio.bgmName = pickedBGMName
                }
            }
            .alert("お知らせ", isPresented: errorIsPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
        .tint(VM.Palette.accent)
        .vmScheme()
        .task {
            // クリップがあるプロジェクトでは、消さずに後ろへ足すのを既定にする
            if !project.isEmpty {
                mode = .append
            }
            await loadThumbnails()
        }
        // 閉じたら途中の作成を止める(閉じたあとにプロジェクトを置き換えないように)。
        // 全画面広告がシートの上に出たときにも呼ばれるので、そのときは止めない(広告のあと黙って何も起きないように)
        .onDisappear {
            if !AdsManager.shared.isShowing {
                analysis.cancel()
            }
        }
    }

    private var errorIsPresented: Binding<Bool> {
        Binding<Bool>(
            get: { errorText != nil },
            set: { newValue in
                if !newValue { errorText = nil }
            }
        )
    }

    // MARK: セクション

    private var photosSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: VM.Space.s) {
                    ForEach(images, id: \.self) { url in
                        ZStack {
                            VM.Palette.surfaceRaised
                            if let image = thumbnails[url] {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundStyle(VM.Palette.textSecondary)
                            }
                        }
                        .frame(width: 48, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                    }
                }
                .padding(.vertical, VM.Space.xs)
            }
        } header: {
            Text("写真 \(images.count) 枚")
        } footer: {
            if skippedCount > 0 {
                Text("選んだ写真のうち \(skippedCount) 枚は読み込めなかったので、入っていません。")
                    .foregroundStyle(VM.Palette.warning)
            }
        }
        .listRowBackground(VM.Palette.surface)
    }

    private var timingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: VM.Space.xs) {
                HStack {
                    Text("1 枚あたり")
                    Spacer()
                    Text("\(String(format: "%.1f", perImageSeconds)) 秒")
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                // 0.1 秒まで選べる(コマ撮り)。細かい値は下の早見から選ぶ
                Slider(value: $perImageSeconds, in: 0.1...8, step: 0.1)
                HStack(spacing: 6) {
                    ForEach(Self.perImageChoices, id: \.self) { choice in
                        let selected = abs(perImageSeconds - choice) < 0.05
                        Button {
                            perImageSeconds = choice
                        } label: {
                            Text(verbatim: String(format: choice < 1 ? "%.1f" : "%.0f", choice))
                                .font(VM.Font.time)
                                .foregroundStyle(selected ? VM.Palette.onAccent : VM.Palette.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(selected ? VM.Palette.accent : VM.Palette.surfaceRaised,
                                            in: RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            Toggle("トランジションを入れる", isOn: $settings.addTransitions)
                .disabled(perImageSeconds < 1)
        } header: {
            Text("時間")
        } footer: {
            if perImageSeconds < 1 {
                Text("全体 約 \(MediaTimeText.precise(estimatedTotal))。1 秒より短いときは、ゆっくりズームとトランジションは入りません(コマ撮り向け)。")
            } else {
                Text("全体 約 \(MediaTimeText.precise(estimatedTotal))")
            }
        }
        .listRowBackground(VM.Palette.surface)
    }

    private var styleSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: VM.Space.s) {
                    ForEach(AutoEditStyle.allCases) { style in
                        EditorVisualTile(title: style.displayName, isSelected: settings.style == style) {
                            settings.style = style
                        } preview: {
                            AutoEditStylePreview(style: style)
                        }
                    }
                }
                .padding(.vertical, VM.Space.xs)
                .padding(.horizontal, 2)
            }
            Toggle("スタイルに合った色味にする", isOn: $settings.applyLook)
            Toggle("最初にタイトルを入れる", isOn: $settings.addTitleCard)
            if settings.addTitleCard {
                TextField("タイトル", text: $settings.titleText)
            }
        } header: {
            Text("スタイル")
        }
        .listRowBackground(VM.Palette.surface)
    }

    private var bgmSection: some View {
        Section {
            if let storedName = project.audio.bgmName, project.audio.bgmURL != nil {
                let name = BGMTrack.displayName(forStoredName: storedName)
                Toggle(isOn: $useProjectBGM) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("プロジェクトの BGM を使う")
                        Text(name)
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            } else if let name = pickedBGMName, pickedBGM != nil {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .foregroundStyle(VM.Palette.accent)
                    Text(name)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        pickedBGM = nil
                        pickedBGMName = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("BGMを外す")
                }
                Button {
                    isBGMImporterPresented = true
                } label: {
                    Label("別の曲に変更", systemImage: "arrow.triangle.2.circlepath")
                }
            } else {
                Button {
                    isBGMImporterPresented = true
                } label: {
                    Label("BGMを選ぶ", systemImage: "music.note.list")
                }
            }
        } header: {
            Text("BGM")
        }
        .listRowBackground(VM.Palette.surface)
    }

    private var modeSection: some View {
        Section {
            Picker("いまのプロジェクト", selection: $mode) {
                ForEach(Mode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("いまのクリップ")
        } footer: {
            if mode == .replace {
                Text("いまのクリップと字幕は消えます。「元に戻す」で戻せます。")
                    .foregroundStyle(VM.Palette.warning)
            }
        }
        .listRowBackground(VM.Palette.surface)
    }

    /// 画面下に固定した「スライドショーを作成」(書き出し画面の「書き出す」と同じ形。ExportView.swift)
    private var createBar: some View {
        Button {
            create()
        } label: {
            Label("スライドショーを作成", systemImage: "photo.stack")
                .frame(maxWidth: .infinity, minHeight: VM.Space.xxl)
        }
        .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
        .disabled(images.isEmpty || analysis.isRunning)
        .padding(.horizontal, VM.Space.l)
        .padding(.top, 10)
        .padding(.bottom, VM.Space.s)
        .background(VM.Palette.background)
    }

    // MARK: 処理

    private func handleBGMImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorText = String(localized: "もう一度「BGMを選ぶ」から曲を選び直してください。\n\n詳細: ") + error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            do {
                pickedBGM = try MediaStore.importExternalFile(url)
                pickedBGMName = url.deletingPathExtension().lastPathComponent
            } catch {
                errorText = String(localized: "端末の空き容量を確かめて、もう一度曲を選んでください(Apple Music の曲は使えません)。\n\n詳細: ") + error.localizedDescription
            }
        }
    }

    /// 「BGMを選ぶ」のシートを閉じたあと: ファイルで選んだ曲を取り込む。用意された曲を「使う」にしたら、その曲にする
    private func finishBGMPicker() {
        if let picked = pickedBGMFile {
            pickedBGMFile = nil
            handleBGMImport(picked)
        } else if let url = bgmScratch.audio.bgmURL, url != pickedBGM {
            pickedBGM = url
            pickedBGMName = bgmScratch.audio.bgmName
        }
    }

    /// 末尾に追加するときに、スタイルの色味(プロジェクト全体の DocumentaryStyle.look)の代わりに、足した写真へ付けるフィルター
    private static func appendedLookFilter(_ style: DocumentaryStyle) -> (preset: FilterPreset, intensity: Double)? {
        switch style.look {
        case .documentary: return (.cinematic, min(1, max(0, style.lookIntensity)))
        case .cinematicWarm: return (.warmFilm, min(1, max(0, style.lookIntensity)))
        default: return nil
        }
    }

    @MainActor
    private func loadThumbnails() async {
        for url in images.prefix(40) {
            if Task.isCancelled { return }
            let image = await Task.detached(priority: .utility) { () -> UIImage? in
                MediaStore.makeImageClipThumbnail(url: url, maxPixel: 128)
            }.value
            if let image {
                thumbnails[url] = image
            }
        }
    }

    private func create() {
        let urls = images
        let seconds = perImageSeconds
        let chosenSettings = settings
        let bgm: URL?
        var bgmName: String? = nil
        if project.audio.bgmURL != nil {
            bgm = useProjectBGM ? project.audio.bgmURL : nil
        } else {
            bgm = pickedBGM
            bgmName = pickedBGMName
        }
        let chosenBGMName = bgmName
        let chosenMode = mode
        // 選ぶときに受け取れなかった枚数(作るときに読めなかった枚数と合わせて伝える)
        let skippedAtPick = skippedCount
        // 置き換えるときも、いまの画面比率と書き出し設定を引き継ぐ(空のプロジェクトなら縦 9:16)
        let canvas: CanvasSettings? = project.isEmpty ? nil : project.canvas
        player.pause()
        analysis.run(title: String(localized: "スライドショーを作成中"), indeterminate: true) { _ in
            var result = try await AutoEditor.slideshow(images: urls,
                                                        perImageSeconds: seconds,
                                                        settings: chosenSettings,
                                                        bgm: bgm,
                                                        canvas: canvas)
            if Task.isCancelled { return }
            if let chosenBGMName, result.audio.bgmURL != nil {
                result.audio.bgmName = chosenBGMName
            }
            guard !result.clips.isEmpty else {
                errorText = String(localized: "写真を読み込めませんでした。選び直してから、もう一度「スライドショーを作成」を押してください。")
                return
            }
            // 読み込めずに入らなかった写真の枚数(前は黙って減っていた)
            let missing: Int = skippedAtPick + max(0, urls.count - result.clips.count)
            let note: String? = missing > 0
                ? String(localized: "スライドショーを作りました。読み込めなかった写真 \(missing) 枚は入っていません")
                : nil
            history.record(project)
            if chosenMode == .replace || project.isEmpty {
                project.restore(result)
                player.seek(to: 0)
            } else {
                let durationBefore = project.layoutDuration
                let firstNewIndex = project.clips.count
                var added = result.clips
                // 色味: プロジェクト全体の色味(DocumentaryStyle)はいまの動画にもかかるので変えず、
                // いまの動画に色味が無いときだけ、足した写真に近い色のフィルターを付ける(前は黙って無視していた)
                if chosenSettings.applyLook, project.documentary.look == LookPreset.none,
                   let look = Self.appendedLookFilter(result.documentary) {
                    for i in added.indices where added[i].filter.preset == .none {
                        added[i].filter.preset = look.preset
                        added[i].filter.intensity = look.intensity
                    }
                }
                project.clips.append(contentsOf: added)
                project.extendChapterLabelsAfterAppend(previousDuration: durationBefore)
                // 「最初にタイトルを入れる」のタイトルは、足した写真の頭に入れる(前は捨てていた)
                if !result.titleCards.isEmpty {
                    let starts = project.clipStartTimes()
                    let offset = firstNewIndex < starts.count ? starts[firstNewIndex] : durationBefore
                    for card in result.titleCards {
                        var moved = card
                        moved.start += offset
                        project.titleCards.append(moved)
                    }
                    project.titleCards.sort { $0.start < $1.start }
                }
                // BGM は曲と音量・フェードアウトだけ入れる(元の動画の音量やフェードインの設定はそのまま)
                if project.audio.bgmURL == nil, result.audio.bgmURL != nil {
                    project.audio.bgmURL = result.audio.bgmURL
                    project.audio.bgmName = result.audio.bgmName
                    project.audio.bgmSourceStart = 0
                    project.audio.bgmVolume = result.audio.bgmVolume
                    project.audio.bgmFadeOut = result.audio.bgmFadeOut
                }
            }
            dismiss()
            onApplied(note)
        } onError: { error in
            errorText = String(localized: "写真の枚数を減らすか選び直して、もう一度お試しください。\n\n詳細: ") + error.localizedDescription
        }
    }
}
