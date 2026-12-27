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

private func autoEditPercent(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

private func autoEditSeconds(_ value: Double) -> String {
    if value <= 0 { return String(localized: "全部使う") }
    return AutoEditOrder.durationText(value.rounded())
}

/// BGM に選べる音声ファイルの種類
private let autoEditAudioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]

// MARK: - おまかせ編集

/// 作品全体のときは会話(AutoEditChatView)で頼んで作る。クリップ 1 つのときは設定の画面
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
    @State private var highlights: [HighlightSegment]? = nil
    /// タイトル・オプション・見どころをまとめた「詳細」を開いているか
    @State private var showsMore = false
    /// 見つけた見どころの一覧を開いているか(閉じておくと長くならない)
    @State private var showsHighlights = false
    @State private var analysis = EditorAnalysisRunner()
    @State private var errorText: String?
    @State private var showBuildConfirm = false
    /// 作っている間に「閉じる」を押したとき・AI に送ったあとで「キャンセル」を押したときに確かめる
    @State private var confirmsClosing = false
    @State private var confirmsStop = false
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
    @State private var isReadingOrder = false
    /// 最後に読み取ったオーダー(同じ文のままなら、手で変えた項目を読み取りで上書きしない)
    @State private var lastReadOrder = ""
    @FocusState private var orderFocused: Bool
    /// 入力欄に見せている入力例の番号(クリップ 1 つのときは、数秒ごとに進む)
    @State private var exampleIndex = 0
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
    /// おまかせ編集をかけた動画の、かける前のもの(無い・使えないときは nil)
    @State private var firstBase: ProjectSnapshot?
    /// 必ず残す場面(いまの動画のクリップ・元素材上の秒)
    @State private var keeps: [AutoEditShotHint] = []
    @State private var detailsBefore: AutoEditSettings?
    /// 「こだわり設定」で変えた所(古い順)
    @State private var manualChanges: [ManualChange] = []

    @State private var showsStyles = false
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
    }

    /// 頼みを読む前の設定(作らずに別のことを頼んだら、ここへ戻す)
    private struct Checkpoint {
        var settings: AutoEditSettings
        var orderSummary: [String]
        var lengthIsExplicit: Bool
        var lengthPickedByHand: Bool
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
            var same = current
            same.targetDuration = previous.targetDuration
            same.automaticLength = previous.automaticLength
            return same != previous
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

    // MARK: いまの様子

    private var activeVideoPattern: VideoPattern? {
        // 会話の中で「流行りの作り方」を選んだら、そちらで作る
        guard trend.style == nil,
              VideoPatternRules.shouldUse(pattern: videoPattern, onlyClipID: onlyClipID, isFollowUp: round.isChange) else { return nil }
        return videoPattern
    }

    /// 選んだ作り方(クリップ 1 つだけのときは使わない)
    private var activeTrend: TrendStyle? { onlyClipID == nil ? trend.style : nil }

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
    private let quickLengths: [Double] = [15, 30, 60, 180, 300, 600]

    private var automaticTarget: Double {
        let seconds = sourceTotal
        if let style = activeTrend { return style.automaticTarget(footage: seconds) }
        let target = AutoEditSettings.automaticTarget(footage: seconds, vertical: isVerticalProject)
        return window.active ? min(seconds, target) : target
    }

    private var screenTitle: String {
        if onlyClipID != nil { return String(localized: "このクリップをおまかせ編集") }
        return showsDetails ? String(localized: "こだわり設定") : String(localized: "おまかせ編集")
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
            if buildID != nil { stoppedNotice() }
        }
        // 閉じたら途中の作成を止める(閉じたあとにプロジェクトを置き換えないように)。
        // 全画面広告がシートの上に出たときにも呼ばれるので、そのときは止めない(広告のあと黙って何も起きないように)
        .onDisappear {
            if !AdsManager.shared.isShowing {
                buildID = nil
                analysis.cancel()
                cancelTalk()
                isConfirming = false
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
            .confirmationDialog("このクリップを編集しますか?", isPresented: $showBuildConfirm, titleVisibility: .visible) {
                Button("このクリップを編集") {
                    if let onlyClipID { buildClip(onlyClipID) }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text(window.active ? String(localized: "選んだ区間の中だけを詰めます。区間の外は残します。「元に戻す」で戻せます。")
                     : String(localized: "このクリップの見どころを残して、ほかの所を詰めます。ほかのクリップ・BGM・タイトルは変えません。「元に戻す」で戻せます。"))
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
                AutoEditChatStyleSheet(pick: $trend, captionWork: .init(firstBase ?? project.snapshot()), restarts: firstBase != nil) {
                    makesAfterStyles = true
                }
            }
            .onChange(of: keeps) { _, value in AutoEditDraft.keeps = value }
            .onChange(of: showsDetails) { _, showing in
                if showing {
                    detailsBefore = settings
                } else if let previous = detailsBefore {
                    detailsBefore = nil
                    preserveManualChanges(from: previous, to: settings)
                    if chat.stage == .offer { refreshOffer() }
                    if showsMade, chat.stage == .result { refreshResult() }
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
        ZStack {
            Group {
                if onlyClipID != nil {
                    clipSettings
                } else if showsDetails {
                    details
                } else {
                    conversation
                }
            }
            .vmScreenBackground()
            // 会話の画面では、作っている様子も会話の中に出す
            if let progress = analysis.progress, onlyClipID != nil || showsDetails {
                ClipFXProgressOverlay(progress: progress) {
                    if buildID != nil {
                        stopBuild(close: false)
                    } else {
                        analysis.cancel()
                    }
                }
            }
        }
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .vmBarBackground()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if showsDetails {
                    Button("戻る") { showsDetails = false }
                } else {
                    Button(result == nil ? String(localized: "閉じる") : String(localized: "完了")) {
                        if buildID != nil && analysis.isRunning {
                            confirmsClosing = true
                        } else {
                            closeEditor()
                        }
                    }
                    .alert("作成を止めて閉じますか?", isPresented: $confirmsClosing) {
                        Button("止めて閉じる", role: .destructive) { stopBuild(close: true) }
                        Button("続ける", role: .cancel) {}
                    } message: {
                        if buildingWithAI {
                            Text("送ったあとに止めても、ポイントは使われます。")
                        }
                    }
                }
            }
        }
        // 作成中はスワイプで閉じられないようにする(閉じたあとに結果がプロジェクトに入らないように)
        .interactiveDismissDisabled(analysis.isRunning || isConfirming || quickTask != nil)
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
            if canAct, !probe.waiting.isEmpty {
                probe.isBusy = true
                act(probe.waiting.removeFirst())
            } else {
                probe.chat = chat
                probe.offer = offer
                probe.result = result
                probe.isBusy = !canAct
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
    #endif

    private func open() {
        guard !hasOpened else { return }
        hasOpened = true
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
                chat.say(String(localized: "直したい所はありますか？"))
                settle()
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
            project.clips.contains {
                $0.id == keep.clipID && $0.startTime <= keep.start + 0.05 && $0.endTime >= keep.end - 0.05
            }
        }
        settings = startSettings()
        used.settings = settings
        loadDraft()
        refreshFirstBase()
        if settings.automaticLength { settings.targetDuration = automaticTarget }
    }

    /// 書きかけが、この作品のものか
    private var isDraftOfThis: Bool { !AutoEditDraft.clipIDs.isDisjoint(with: project.clips.map(\.id)) }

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
        AutoEditDraft.trend = showsMade ? TrendPick() : trend
        AutoEditDraft.clipIDs = Set(project.clips.map(\.id))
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
        buildID = nil
        buildingWithAI = false
        readingTitle = nil
        if onlyClipID != nil {
            errorText = String(localized: "作成が止まりました。プロジェクトは変更していません。もう一度作成できます。")
        } else if withAI {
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

    /// 会話(作品全体)
    private var conversation: some View {
        AutoEditChatView(chat: chat, text: $orderText, greeting: greeting, startLabel: startLabel, hint: hint,
                         picks: picks, work: work, offer: offer, result: result, retryPrice: retryPrice,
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
    }

    private var greeting: String {
        guard let pattern = activeVideoPattern else { return String(localized: "どんな動画にしますか？") }
        return String(localized: "「\(pattern.name)」の型で作ります。")
    }

    private var startLabel: String? {
        activeVideoPattern == nil ? nil : String(localized: "この型で作る")
    }

    /// 入力欄にうすく出す例(1 回書くたびに、次の例にする)
    private var hint: String {
        let examples = showsMade ? AutoEditChat.fixExamples : AutoEditOrder.examples(aiCut: canAskAI)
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

    /// 選んだものを、選ぶ前に戻す
    private func removePick(_ kind: AutoEditChatPick.Kind) {
        let before = settings
        switch kind {
        case .style:
            trend = used.trend
        case .keeps:
            keeps = used.keeps
        case .length:
            settings.automaticLength = used.settings.automaticLength
            settings.targetDuration = settings.automaticLength ? automaticTarget : used.settings.targetDuration
            lengthIsExplicit = !settings.automaticLength
            lengthPickedByHand = false
            preserveManualChanges(from: before, to: settings)
        case .settings:
            var plain = manualChanges.reversed().reduce(settings) { $0.takingChanges(from: $1.current, to: $1.previous) }
            plain.targetDuration = settings.targetDuration
            plain.automaticLength = settings.automaticLength
            settings = plain
            preserveManualChanges(from: before, to: plain)
            var length = plain
            length.targetDuration = used.settings.targetDuration
            length.automaticLength = used.settings.automaticLength
            manualChanges = lengthPickedByHand ? [ManualChange(previous: length, current: plain)] : []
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

    /// 「もう一度」で使うポイント(答えを受け取ったあとなら使わない)
    private var retryPrice: String? { usesAI && answer == nil ? offer.price : nil }

    // MARK: 会話で押したこと

    private func act(_ action: AutoEditChatAction) {
        if action == .stop {
            stop()
            return
        }
        guard canAct else { return }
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
        case .pickStyle: showsStyles = true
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
            perform([.quick(change)])
        case .undo:
            chat.say(String(localized: "元に戻す"), as: .user)
            perform([.undo])
        case .export: export()
        case .forget: forgetWish()
        }
    }

    /// 入力欄の文を送る。startsNew: 作り方のシートの「この作り方で作る」(同じ作り方でも、新しく作る)
    private func send(_ text: String, startsNew: Bool = false) {
        guard canAct else { return }
        let wish = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNew = startsNew || !showsMade || changesStyle
        chat.say(wish.isEmpty ? emptyWish(isNew: isNew) : wish, as: .user)
        orderText = ""
        if isNew {
            begin(wish)
        } else {
            change(wish)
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
        case .trend:
            showsStyles = true
        case .short:
            chat.say(suggestion.label, as: .user)
            begin(suggestion.label) { settings in
                settings.targetDuration = 30
                settings.automaticLength = false
            }
        case .snappy:
            chat.say(suggestion.label, as: .user)
            begin(suggestion.label) { $0.pace = .fast }
        }
    }

    private func makeAfterStyles() {
        guard makesAfterStyles else { return }
        makesAfterStyles = false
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
        refreshFirstBase()
        settings = startSettings()
        used.settings = settings
    }

    /// 「キャンセル」
    private func stop() {
        if quickTask != nil {
            cancelTalk()
            chat.say(String(localized: "キャンセルしました。"))
            settle()
        } else if buildID != nil, analysis.isRunning {
            // AI が答える前に止めると、使ったポイントが無駄になる
            if balanceBefore != nil, answer == nil {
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

    private var checkpoint: Checkpoint {
        Checkpoint(settings: settings, orderSummary: orderSummary,
                   lengthIsExplicit: lengthIsExplicit, lengthPickedByHand: lengthPickedByHand)
    }

    /// 作らずに終わった頼みの分を、設定から外す
    private func dropPending() {
        answer = nil
        photosOnly = false
        guard let point = beforeWish else { return }
        beforeWish = nil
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
    private func begin(_ wish: String, preset: ((inout AutoEditSettings) -> Void)? = nil) {
        let adds = isPending && !round.isChange
        cancelTalk()
        player.pause()
        usesAI = false
        if adds {
            answer = nil
            round.wish = [round.wish, wish].filter { !$0.isEmpty }.joined(separator: "\n")
        } else {
            dropPending()
            if showsMade {
                // できあがりの設定ではなく、何も頼んでいないときの設定から(「こだわり設定」で変えた所はそのまま)
                settings = manualChanges.reduce(startSettings()) { $0.takingChanges(from: $1.previous, to: $1.current) }
                lengthIsExplicit = !settings.automaticLength
            }
            beforeWish = checkpoint
            round = Round(wish: wish)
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
            if let preset {
                preset(&settings)
                lengthIsExplicit = !settings.automaticLength
            } else if !wish.isEmpty {
                found = await read(wish)
                // 「短めに」「半分に」: 数字で言っていなければ、おまかせの長さから決める
                if settings.automaticLength, let length = AutoEditTalk.firstLength(wish, automatic: automaticTarget, footage: sourceTotal) {
                    settings.targetDuration = length
                    settings.automaticLength = false
                    lengthIsExplicit = true
                }
            }
            guard !Task.isCancelled else { return }
            decide(found)
        }
    }

    /// できあがりを直す。その場で終わる直しは先に済ませて、残りだけを作り直しに回す
    private func change(_ wish: String) {
        let split = AutoEditChat.split(wish)
        if !split.actions.isEmpty {
            dropPending()
            perform(split.actions, next: split.rest.isEmpty ? nil : { change(split.rest) })
            return
        }
        let adds = isPending && round.isChange && !round.isRedo
        cancelTalk()
        usesAI = false
        let present = project.snapshot()
        let current = CompositionBuilder.totalDuration(for: present)
        let footage = max(current, firstBase.map { CompositionBuilder.totalDuration(for: $0) } ?? 0)
        let length = wish.isEmpty ? nil : AutoEditTalk.followUpLength(wish, current: current, footage: footage)
        if adds {
            answer = nil
            round.wish = [round.wish, wish].filter { !$0.isEmpty }.joined(separator: "\n")
            if let length { round.length = length }
        } else {
            dropPending()
            beforeWish = checkpoint
            round = Round(wish: wish, isChange: true, length: length ?? (lengthPickedByHand ? settings.targetDuration : nil))
            reading = AutoEditOrder.Reading()
            orderSummary = []
            // 前の「BGM なし」や曲の選び方を、いまの曲に当てはめない
            settings.wantsMusic = EditMusic.hasMusic(present)
            if present.audio.bgmURL == nil { settings.useBGMBeats = false }
        }
        talk = followUp(round.wish)
        chat.stage = .reading
        talkTask = Task { @MainActor in
            var found = AutoEditOrder.Reading()
            if !wish.isEmpty { found = await read(wish, length: length) }
            guard !Task.isCancelled else { return }
            decide(found)
        }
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

    /// 書いた文を読み取って設定に入れ、AI に頼まないと伝わらないことなどを返す。length: 直しで頼まれた長さ
    private func read(_ wish: String, length: Double? = nil) async -> AutoEditOrder.Reading {
        let before = orderSummary
        await interpret(wish, keepsLength: round.isChange || lengthPickedByHand, notesLength: length == nil)
        guard !Task.isCancelled else { return AutoEditOrder.Reading() }
        var understood = orderSummary
        // 作り方を選んであるときは、「話を中心に」だけを足す(並べ方と雰囲気は作り方で決まっている)
        if !round.isChange, let purpose = AutoEditTalk.Purpose.inferred(from: wish), talk.trend == nil || purpose == .speech {
            settings = purpose.applying(to: settings)
            talk.inferredPurpose = purpose
            understood.append(purpose.label)
        }
        var found = AutoEditOrder.reading(wish, isChange: round.isChange)
        // 1 つだけの頼みを、端末の中の AI が読み取れたとき
        if found.scenes.isEmpty, !understood.isEmpty || length != nil, AutoEditOrder.parts(wish).count == 1 { found.others = [] }
        reading.scenes += found.scenes
        reading.others += found.others
        reading.unsupported += found.unsupported
        if let captions = found.captions { reading.captions = captions }
        reading.touches += found.touches
        reading.cuts += found.cuts
        if found.wantsAI { reading.wantsAI = true }
        if found.changesSettings { reading.changesSettings = true }
        if found.wantsSong {
            reading.wantsSong = true
            settings.wantsMusic = true
        }
        orderSummary = before + understood.filter { !before.contains($0) }
        return found
    }

    /// 字幕・明るさ・切る時刻など、設定に入れない頼みがあるか
    private var changesAfter: Bool {
        reading.captions != nil || !reading.touches.isEmpty || !reading.cuts.isEmpty
    }

    /// 読み取った設定で作り直すことがあるか。
    /// 「笑っている所を多めに」の「笑って」だけを拾って、頼まれていない作り直しをしない
    private var changesSettings: Bool {
        !orderSummary.isEmpty && (reading.changesSettings || reading.unread.isEmpty)
    }

    /// アプリだけで、頼みの一部でもかなえられるか
    private var canDoSomething: Bool {
        !round.isChange || changesSettings || round.length != nil || changesAfter || !picks.isEmpty
    }

    /// 読み終わったあと: アプリだけで作れるならすぐ作る。AI に頼まないと伝わらないことがあれば、選んでもらう
    private func decide(_ found: AutoEditOrder.Reading) {
        talkTask = nil
        if settings != beforeWish?.settings { highlights = nil }
        // この画面ではできないこと・どこのことか分からないこと
        let outside = found.unsupported.count + found.unclear.count
        let nothing = found.scenes.isEmpty && found.others.count + outside == AutoEditOrder.parts(round.wish).count
        if outside == 0, let reply = AutoEditChat.reply(to: round.wish, isRead: !nothing) {
            chat.say(reply)
            forgetWish()
            return
        }
        for name in found.unsupported {
            chat.say(String(localized: "「\(name)」は、編集画面でできます。"))
        }
        for name in found.unclear { chat.say(AutoEditChat.unclear(name)) }
        let missed = reading.unread
        guard !missed.isEmpty || reading.wantsAI else {
            if round.isChange, !canDoSomething {
                if outside == 0 { chat.say(String(localized: "どこを直すか、もう少し書いてください。")) }
                forgetWish()
            } else if nothing, outside > 0, !round.isChange, !round.wish.isEmpty {
                // できないことだけを頼まれた: 黙って作り始めない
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
            if round.isChange, hasHandEdits { chat.say(String(localized: "手で直した所は、作り直しになります。")) }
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
        dropPending()
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
        settle()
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

    /// できあがったあとに、手で直した・足したものがあるか(AI に元の動画から作り直してもらうと消える)
    private var hasHandEdits: Bool {
        let present = project.snapshot()
        let locks = VM4Baseline.changes(present)
        if !locks.cues.isEmpty || !locks.text.isEmpty || !locks.starts.isEmpty || !locks.ends.isEmpty { return true }
        guard let first = project.autoEditReport?.firstOriginal else { return false }
        return present.overlays.count > first.overlays.count || present.drawings.count > first.drawings.count
            || present.videoEffects.count > first.videoEffects.count
            || present.narration.filter { !$0.isMusic }.count > first.narration.filter { !$0.isMusic }.count
    }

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
        let missing = AutoEditReport.videosToLoad(in: original)
        if !missing.isEmpty, let fresh = await report.loadingVideos(missing),
           let current = project.autoEditReport, let merged = current.replacingLoadedOriginal(from: fresh) {
            project.autoEditReport = merged
        }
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
        let missing = AutoEditReport.videosToLoad(in: original)
        guard !missing.isEmpty, let fresh = await report.loadingVideos(missing),
              let current = project.autoEditReport, let merged = current.replacingLoadedOriginal(from: fresh) else { return }
        project.autoEditReport = merged
    }

    /// AI に直してもらうときの元: 切る前の動画に、いまの曲・字幕の見た目・画面の形・案件の約束を入れたもの
    private var firstForChange: ProjectSnapshot? {
        guard let first else { return nil }
        let present = project.snapshot()
        var base = EditMusic.copyTracks(from: present, into: first)
        base.canvas = present.canvas
        base.subtitleStyle = present.subtitleStyle
        base.sponsorBrief = present.sponsorBrief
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
            let base = (round.startsOver ? firstBase : nil) ?? (activeTrend == nil ? nil : presentWithoutAdditions) ?? present
            return Job(source: base, settings: settings, keeps: VM3Keep.rebase(keeps, from: present, to: base))
        }
        var wanted = settings
        if !round.isRedo {
            // 言われたこと以外は変えない(長さも、いまの長さから始める)
            wanted.targetDuration = round.length ?? max(5, CompositionBuilder.totalDuration(for: present).rounded())
            wanted.automaticLength = false
        }
        guard ai else {
            // 無料の直しは、いまの動画をもとに、手で直した所を守る
            wanted.planHints = nil
            wanted.addTitleCard = false
            return Job(source: present, settings: wanted, keeps: keeps, protected: present)
        }
        let base = firstForChange ?? present
        return Job(source: base, settings: wanted, keeps: VM3Keep.rebase(keeps, from: present, to: base),
                   current: round.isRedo ? [] : AutoEditChat.presentCut(present.clips, in: base.clips),
                   looks: firstForChange == nil ? [] : project.autoEditReport?.recipe?.looks ?? [])
    }

    // MARK: できあがり

    /// できあがりの設定から続ける
    private func adoptRecipe() {
        guard let report = project.autoEditReport, let recipe = report.recipe else { return }
        settings = recipe.settings
        trend = recipe.trendPick
        let scenes = AutoEditScenes.merged(recipe.keeps + (recipe.restoredKeeps ?? []))
        keeps = report.original.first.map { VM3Keep.rebase(scenes, from: $0, to: project.snapshot()) } ?? []
        manualChanges = []
        orderSummary = []
        highlights = nil
        beforeWish = nil
        lengthIsExplicit = !settings.automaticLength
        lengthPickedByHand = false
        used = Used(trend: trend, keeps: keeps, settings: settings)
    }

    /// 作る前の動画に戻ったとき: また最初から頼めるようにする
    private func leaveMade() {
        showsMade = false
        startsFromFirst = false
        result = nil
        answer = nil
        beforeWish = nil
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
        trend = TrendPick()
        keeps = []
        manualChanges = []
        orderSummary = []
        highlights = nil
        lengthIsExplicit = false
        lengthPickedByHand = false
        refreshFirstBase()
        settings = startSettings()
        used = Used(settings: settings)
    }

    private func refreshResult() {
        let present = project.snapshot()
        let report = project.autoEditReport
        let after = CompositionBuilder.totalDuration(for: present)
        let original = report?.firstOriginal ?? report?.original.first
        var card = AutoEditChatResult(before: original.map { CompositionBuilder.totalDuration(for: $0) } ?? after, after: after)
        card.rows = AutoEditChat.rows(report?.requests ?? [])
        card.cuts = report?.cutScenes(current: present.clips).count ?? 0
        card.doubts = report?.openDoubts(in: present).count ?? 0
        card.canUndo = history.canUndo && history.steps > stepsAtOpening
        if canAskAI, report?.usedAI == false {
            let base = firstForChange ?? present
            if base.clips.count <= AICutEditor.maxClips {
                redoPoints = points(for: base, settings: settings)
                card.aiPrice = priceText(redoPoints, for: base)
            }
        }
        result = card
    }

    /// その場の直しや「くわしい結果」での変更のあと、残す場面などを、いまの動画に合わせる
    private func follow(from before: ProjectSnapshot) {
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
        if showsMade { refreshResult() }
    }

    // MARK: その場で終わる直し

    /// 順に行う(どれも無料で、「元に戻す」で 1 つずつ戻せる)。seconds: 長くする秒数。next: そのあとに続けて作り直すとき
    private func perform(_ actions: [AutoEditChat.Action], seconds: Double? = nil, next: (() -> Void)? = nil) {
        guard quickTask == nil, !analysis.isRunning else { return }
        player.pause()
        chat.stage = .reading
        quickTask = Task { @MainActor in
            for action in actions {
                guard !Task.isCancelled else { return }
                switch action {
                case .undo: undo()
                case .quick(let change): await adjust(change, seconds: seconds)
                case .captions: await addCaptions()
                case .noCaptions: removeCaptions()
                case .cut(let cut): cutOut(cut)
                case .touch(let touch): change(touch)
                case .title(let wish): changeTitle(wish)
                case .song(let mood): await changeSong(mood)
                case .noSong: removeSong()
                case .thanks: chat.say(String(localized: "ありがとうございます。"))
                case .cuts, .export, .restart: break
                }
            }
            guard !Task.isCancelled else { return }
            quickTask = nil
            quickWork = nil
            if let next {
                next()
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
            leaveMade()
        } else {
            adoptRecipe()
            refreshFirstBase()
        }
    }

    private func adjust(_ change: AutoEditTalk.QuickChange, seconds: Double?) async {
        if change.addsFootage { await loadCutVideos() }
        let before = project.snapshot()
        do {
            guard var made = try await AutoEditQuickEditor.make(change: change, snapshot: before, seconds: seconds) else {
                if !Task.isCancelled { chat.say(AutoEditChat.cannot(change), as: .trouble) }
                return
            }
            // 元動画の読み込みだけが先に終わった場合は、その情報を維持する。
            if let latest = project.autoEditReport, let edited = made.snapshot.autoEditReport, latest.id == edited.id,
               let merged = edited.replacingLoadedOriginal(from: latest) {
                made.snapshot.autoEditReport = merged
            }
            guard AutoEditQuickEditor.commit(made, replacing: before, project: project, history: history) else {
                if !Task.isCancelled { chat.say(String(localized: "直せませんでした。"), as: .trouble) }
                return
            }
            follow(from: before)
            player.seek(to: made.seekTime)
            EditorHaptics.success()
            chat.say(AutoEditChat.done(change))
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            chat.say(String(localized: "直せませんでした。"), as: .trouble)
        }
    }

    /// 話した言葉を iPhone の中で文字にして、字幕を付ける
    private func addCaptions() async {
        let present = project.snapshot()
        switch TrendFinisher.CaptionWork(present) {
        case .make: break
        case .align:
            chat.say(String(localized: "字幕は、もう付いています。"))
            return
        case .hidden:
            chat.say(String(localized: "字幕にできる声がありません。"), as: .trouble)
            return
        }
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
                                  options: SpokenTidy.Options(retakes: false, fillers: false)) { title in
            if quickWork != nil { quickWork?.text = title ?? making }
        }
        do {
            let scopes = CaptionScopes(project: recoveryProjectID, hasBrief: project.sponsorBrief != nil)
            let made = try await TrendFinisher.captions(for: present, reader: reader, scopes: scopes, started: {
                if quickWork != nil { quickWork?.text = making }
            }, progress: { fraction in
                if quickWork != nil { quickWork?.fraction = fraction }
            })
            guard !Task.isCancelled else { return }
            guard !made.cues.isEmpty, project.snapshot() == present else {
                chat.say((made.trouble ?? .failed).shortText, as: .trouble)
                return
            }
            history.record(project)
            project.subtitles = made.cues
            project.canvas.burnInSubtitles = true
            VM4Baseline.register(made.cues, in: project)
            follow(from: present)
            EditorHaptics.success()
            chat.say(String(localized: "字幕を付けました。"))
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
        follow(from: present)
        chat.say(String(localized: "字幕を消しました。"))
    }

    /// 言われた時刻の所を切る(「切った場面」から戻せる)
    private func cutOut(_ cut: AutoEditChat.Cut) {
        let before = project.snapshot()
        guard let range = cut.range(in: CompositionBuilder.totalDuration(for: before)) else {
            chat.say(String(localized: "そこは切れません。"), as: .trouble)
            return
        }
        history.record(project)
        guard project.removeOutputRanges([range]) > 0.05 else {
            history.discardLastIfUnchanged(project)
            chat.say(String(localized: "そこは切れません。"), as: .trouble)
            return
        }
        if var report = project.autoEditReport {
            report.recipe?.followSplits(in: project.clips, before: Set(before.clips.map(\.id)))
            report.fillReasons(current: project.clips)
            project.autoEditReport = report
        }
        // 始まりを切っても、おまかせ編集で出した「最初の文字」は最初に出す
        let now = project.snapshot()
        let opened = TrendFinisher.keepingOpening(before.autoEditReport?.additions, of: before, in: now)
        if opened.textClips != now.textClips { project.textClips = opened.textClips }
        follow(from: before)
        player.seek(to: max(0, range.start - 0.5))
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

    /// 始まりに出るタイトルを、付ける・替える・消す
    private func changeTitle(_ wish: AutoEditChat.TitleWish) {
        guard wish != .unclear else {
            chat.say(String(localized: "出す文字も書いてください。例: タイトルは「夏の思い出」"))
            return
        }
        let before = project.snapshot()
        var after = AutoEditChat.titled(before, wish, settings: settings)
        guard after != before else {
            chat.say(wish == .remove ? String(localized: "タイトルは付いていません。") : String(localized: "もう、そのタイトルです。"))
            return
        }
        // 元の動画から作り直しても、このタイトルで作る
        var title = ""
        if case .set(let text) = wish { title = text }
        let isOpening = before.autoEditReport?.additions?.opening.map { id in before.textClips.contains { $0.id == id } } ?? false
        settings.titleText = isOpening ? "" : title
        settings.addTitleCard = !isOpening && wish != .remove
        if isOpening || wish == .remove {
            trend.title = title
            used.trend.title = title
        }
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
        activeTrend?.apply(to: &hints, pace: wanted.pace)
        if let mood { hints.musicMood = mood.rawValue }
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
        let present = CompositionBuilder.totalDuration(for: project.snapshot())
        if round.isChange, let length = round.length, length <= 0 || length > present + 1 {
            // 長くするときは、切った場面を戻す(いまの動画から作り直しても、長くはならない)
            let more = changesSettings || changesAfter || manualChanges.contains { $0.changesMore } || keeps != used.keeps
            round.length = nil
            perform([.quick(.longer)], seconds: length <= 0 ? .infinity : length - present,
                    next: more ? { startBuild(makeJob(ai: false)) } : nil)
            return
        }
        startBuild(makeJob(ai: false))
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
        var next = AutoEditChatOffer(canMakeFree: canDoSomething && !round.isRedo, canPickKeeps: !reading.scenes.isEmpty)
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
            }
        }
        offer = next
    }

    /// できあがりの「AIで作り直す」: 同じ頼みのまま、元の動画から AI に作り直してもらう
    private func redoWithAI() {
        guard canAskAI else { return }
        let shown = redoPoints
        dropPending()
        beforeWish = checkpoint
        round = Round(isChange: true, startsOver: true, isRedo: true)
        reading = AutoEditOrder.Reading()
        orderSummary = []
        settings.wantsMusic = EditMusic.hasMusic(project.snapshot())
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
        let shown = offerPoints
        let before = chat.stage
        isConfirming = true
        chat.stage = .reading
        talkTask = Task { @MainActor in
            defer { isConfirming = false }
            if round.isChange || round.startsOver { await loadFirst() }
            guard !Task.isCancelled else { return }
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
            guard offerPoints <= shown else {
                chat.say(String(localized: "必要なポイントが変わりました。"))
                chat.stage = .offer
                return
            }
            guard points >= offerPoints else {
                GrowthRules.blocked(.cut)
                tell(String(localized: "あと\((offerPoints - points).formatted())ポイント必要です。"), fix: .points, offersFree: offer.canMakeFree)
                return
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
        guard onlyClipID == nil else {
            errorText = text
            return
        }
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

    /// AI に頼んで止まったとき: ポイントが使われたかも、確かめて伝える
    private func tellAI(_ text: String, fix: AutoEditChat.Fix = .retry) {
        let before = balanceBefore
        let hasAnswer = answer != nil
        balanceBefore = nil
        tell(text, fix: fix, offersFree: offer.canMakeFree)
        guard let before else {
            // 送る前に止まった
            addNote(hasAnswer ? String(localized: "続きは、ポイントなしで作れます。") : String(localized: "ポイントは使っていません。"))
            return
        }
        guard !hasAnswer else {
            addNote(String(localized: "続きは、ポイントなしで作れます。"))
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
            addNote(now >= before ? String(localized: "ポイントは使っていません。")
                    : String(localized: "\((before - now).formatted())ポイント使いました。"))
        }
    }

    /// AI に送れなかった・答えが返らなかったとき。別の作り方に黙って変えない
    private func fail(_ error: Error, sendingVideo: Bool) {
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

    /// 「こだわり設定」: 決めなくても作れるもの
    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VM.Space.xl) {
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
                if !showsMade, !startsFromFirst, !removesMusic {
                    bgmSection
                }
                abilitiesSection
                if !showsMade, !startsFromFirst {
                    highlightsSection
                }
            }
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.l)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                showsDetails = false
            } label: {
                Text("決定")
                    .frame(minHeight: VM.Space.xl)
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.s)
            .background(VM.Palette.background)
        }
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
            Text(lengthCaption)
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }
    }

    private func setLength(_ seconds: Double, automatic: Bool = false) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            settings.targetDuration = seconds
            settings.automaticLength = automatic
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
        lengthIsExplicit = true
        lengthPickedByHand = true
    }

    /// 長さの下の一言(何を選ぶのか)
    private var lengthCaption: String {
        let target = settings.targetDuration
        if settings.automaticLength {
            return String(localized: "素材の長さから決めます(約 \(autoEditSeconds(target)))")
        }
        if target <= 0 { return String(localized: "素材をすべて使い、間だけ詰めます") }
        if target >= sourceTotal { return String(localized: "素材より長いので、ほぼすべて使います") }
        return String(localized: "\(MediaTimeText.precise(sourceTotal)) の素材から、いちばん良い \(autoEditSeconds(target)) を選びます")
    }

    private var bgmSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("音楽", systemImage: "music.note")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            if let storedName = project.audio.bgmName, project.audio.bgmURL != nil {
                let name = BGMTrack.displayName(forStoredName: storedName)
                HStack(spacing: VM.Space.m) {
                    Image(systemName: "music.note")
                        .font(VM.Font.title)
                        .foregroundStyle(VM.Palette.accent)
                        .frame(width: 44, height: 44)
                        .background(VM.Palette.accentSoft, in: RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                    Text(name)
                        .font(VM.Font.body.weight(.semibold))
                        .foregroundStyle(VM.Palette.textPrimary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button {
                        isBGMImporterPresented = true
                    } label: {
                        Text("別の曲に変更")
                            .font(VM.Font.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(VM.Palette.accent)
                }
                .vmCard(padding: VM.Space.m)
            } else {
                Button {
                    isBGMImporterPresented = true
                } label: {
                    HStack(spacing: VM.Space.m) {
                        Image(systemName: "music.note.list")
                            .font(VM.Font.title)
                            .foregroundStyle(VM.Palette.accent)
                            .frame(width: 44, height: 44)
                            .background(VM.Palette.accentSoft, in: RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("BGMを選ぶ")
                                .font(VM.Font.body.weight(.semibold))
                                .foregroundStyle(VM.Palette.textPrimary)
                            Text(settings.wantsMusic == false || EditMusic.hasMusic(source)
                                 ? String(localized: "曲を入れると、ビートに合わせて切り替えます")
                                 : String(localized: "選ばなければ、動画に合う曲を選んでビートに合わせます"))
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                    .vmCard(padding: VM.Space.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// AI がやること(タップでオン・オフ)。前は「詳細」に畳んでいたスイッチを、何をするかが見える形で並べる
    private var abilitiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("自動でやること", systemImage: "sparkles")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                Spacer()
                Text("タップでオン・オフ")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                AutoEditAbilityTile(icon: "face.smiling", title: String(localized: "顔が映っている場面を優先"),
                                    isOn: $settings.preferFaces)
                AutoEditAbilityTile(icon: "waveform", title: String(localized: "話している場面を優先"),
                                    isOn: $settings.preferSpeech)
                if onlyClipID == nil {
                    AutoEditAbilityTile(icon: "scissors", title: String(localized: "話していない所を切る"),
                                    detail: String(localized: "声の無い間と「えー」「あのー」を詰めます"),
                                    isOn: $settings.cutNonSpeech)
                AutoEditAbilityTile(icon: "arrow.uturn.backward", title: String(localized: "言い直しは最後だけ残す"),
                                    detail: String(localized: "同じ出だしをすぐ話し直した所は、前の回を切ります"),
                                    isOn: $settings.cutRetakes)
                if settings.cutRetakes { VM3SpeakerPicker() }
                if settings.cutRetakes { DoubtTasteTile() }
                AutoEditAbilityTile(icon: "magnifyingglass", title: String(localized: "調べ物の場面を切る"),
                                    detail: String(localized: "黙って手元を見ている 2 秒以上の所を切ります。切った所にはマーカーが付きます"),
                                    isOn: $settings.cutLookups)
                AutoEditAbilityTile(icon: "square.on.square", title: String(localized: "トランジションを入れる"),
                                    isOn: $settings.addTransitions)
                AutoEditAbilityTile(icon: "camera.filters", title: String(localized: "スタイルに合った色味にする"),
                                    isOn: $settings.applyLook)
                AutoEditAbilityTile(icon: "textformat", title: String(localized: "最初にタイトルを入れる"),
                                    isOn: $settings.addTitleCard)
                            }
                if removesMusic {
                    Text("BGM なし")
                } else if project.audio.bgmURL != nil {
                    AutoEditAbilityTile(icon: "metronome", title: String(localized: "BGM のビートに合わせて切り替える"),
                                        isOn: $settings.useBGMBeats)
            } else if onlyClipID == nil, !EditMusic.hasMusic(source) {
                // 曲が無いときは、用意された曲から AI が選ぶ(オフなら BGM なしで作る)
                    AutoEditAbilityTile(icon: "music.note", title: String(localized: "合う曲を選んでつける"),
                                        detail: String(localized: "用意された曲から選び、ビートに合わせて切り替えます"),
                                        isOn: autoMusicBinding)
                }
            }
            if onlyClipID == nil, settings.cutNonSpeech || settings.cutRetakes {
                Text("話のある動画では、iPhone の中で声を文字にして、「えー」や言い直しを探します。この文字起こしにポイントは使いません。長い動画では少し時間がかかります。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if onlyClipID == nil, settings.addTitleCard {
                TextField("タイトル", text: $settings.titleText)
                    .textFieldStyle(.plain)
                    .vmCard(padding: VM.Space.m)
            }
        }
    }

    /// 先に見どころを見てみる(探した見どころは「動画を作る」でそのまま使う)
    private var highlightsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                analyzeHighlights()
            } label: {
                Label(highlights == nil ? String(localized: "見どころを先に見てみる") : String(localized: "もう一度探す"),
                      systemImage: "sparkle.magnifyingglass")
            }
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
            .disabled(project.isEmpty || analysis.isRunning)

            if let highlights {
                if highlights.isEmpty {
                    Text("見どころは見つかりませんでした")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                } else {
                    // 一覧は閉じておく(開くと長くなるため)。行を押すとその場面へ移る
                    DisclosureGroup(isExpanded: $showsHighlights) {
                        VStack(spacing: 10) {
                            ForEach(highlights) { segment in
                                highlightRow(segment)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text(String(localized: "\(highlights.count) 件の見どころ"))
                            .font(VM.Font.body)
                    }
                    .vmCard(padding: VM.Space.m)
                }
            }
        }
    }

    private func clipName(for clipID: UUID) -> String {
        project.clips.first(where: { $0.id == clipID })?.name ?? String(localized: "クリップ")
    }

    private func highlightRow(_ segment: HighlightSegment) -> some View {
        Button {
            seek(to: segment)
        } label: {
            VStack(alignment: .leading, spacing: VM.Space.xs) {
                HStack {
                    Text(clipName(for: segment.clipID))
                        .font(VM.Font.body)
                        .lineLimit(1)
                    Spacer()
                    Text("\(MediaTimeText.precise(segment.start)) – \(MediaTimeText.precise(segment.end))")
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                HStack(spacing: VM.Space.s) {
                    ProgressView(value: min(max(segment.score, 0), 1))
                        .tint(scoreColor(segment.score))
                    Text(autoEditPercent(segment.score))
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .frame(width: 44, alignment: .trailing)
                }
                if !segment.reason.isEmpty {
                    Text(segment.reason)
                        .font(VM.Font.toolLabel)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func scoreColor(_ score: Double) -> Color {
        if score >= 0.7 { return VM.Palette.success }
        if score >= 0.4 { return VM.Palette.warning }
        return VM.Palette.textSecondary
    }

    // MARK: クリップ 1 つのとき

    /// クリップの中で編集する区間
    @State private var window = VM3Window()

    /// クリップ 1 つのときの設定
    private var clipSettings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VM.Space.xl) {
                clipHeader
                if let clip = onlyClip, VM3Window.supports(clip) {
                    VM3WindowControls(window: $window, clip: clip) { offset in
                        guard let slot = project.outputRange(ofClip: clip.id) else { return }
                        player.pause()
                        player.seek(to: min(slot.end, slot.start + offset))
                    }
                        .onChange(of: window) { _, _ in
                            highlights = nil
                            if settings.automaticLength { settings.targetDuration = automaticTarget }
                        }
                }
                lengthSection
                    .onChange(of: settings) { highlights = nil }
                orderSection
                promisesSection
                DisclosureGroup(isExpanded: $showsMore) {
                    VStack(alignment: .leading, spacing: VM.Space.xl) {
                        styleSection
                        abilitiesSection
                        highlightsSection
                    }
                    .padding(.top, VM.Space.l)
                } label: {
                    Text("こだわり設定")
                        .font(VM.Font.heading)
                        .foregroundStyle(VM.Palette.textPrimary)
                }
            }
            .padding(.horizontal, VM.Space.l)
            .padding(.top, VM.Space.s)
            .padding(.bottom, VM.Space.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            buildBar
        }
    }

    private var clipHeader: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            Text(window.active ? String(localized: "選んだ区間だけを編集します。下の長さはこの区間の目安です。")
                 : String(localized: "選んだクリップの見どころを残し、ほかの所を詰めます。ほかのクリップ・BGM・タイトルはそのままです"))
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            AutoEditCompressionView(source: sourceTotal, target: settings.targetDuration,
                                    styleName: settings.styleIsExplicit ? settings.style.displayName
                                                                        : String(localized: "おまかせ"))
        }
        .vmCard()
    }

    /// オーダー: やりたいことを文章で書く(入力例が入れ替わりで出る)。「動画を作る」で読み取って設定に入れる
    private var orderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("どんな内容にしたい?", systemImage: "text.bubble.fill")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                Text("このクリップでは、長さと見どころの選び方だけを読み取ります")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $orderText)
                    .scrollContentBackground(.hidden)
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .frame(minHeight: 92)
                    .focused($orderFocused)
                if orderText.isEmpty {
                    // 入力例をパッと入れ替えて見せる(ここを押しても入力欄に入る)
                    Text(currentExample)
                        .font(VM.Font.body)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, VM.Space.s)
                        .id(exampleIndex)
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                removal: .move(edge: .top).combined(with: .opacity)))
                        .allowsHitTesting(false)
                }
            }
            .padding(10)
            .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                    .strokeBorder(orderFocused ? VM.Palette.accent : VM.Palette.hairline,
                                  lineWidth: orderFocused ? 2 : 1)
            )
            HStack(spacing: VM.Space.m) {
                if orderText.isEmpty {
                    Button {
                        orderText = currentExample
                    } label: {
                        Label("この例を使う", systemImage: "text.insert")
                    }
                } else {
                    Button {
                        readOrder(thenBuild: false)
                    } label: {
                        Label("読み取る", systemImage: "wand.and.rays")
                    }
                    .disabled(isReadingOrder)
                    Button(role: .destructive) {
                        orderText = ""
                        orderSummary = []
                    } label: {
                        Label("消す", systemImage: "xmark.circle")
                    }
                }
                Spacer()
                if isReadingOrder {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .font(VM.Font.caption.weight(.semibold))
            .buttonStyle(.borderless)
            if !orderSummary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("編集の希望")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(orderSummary, id: \.self) { item in
                                Label(item, systemImage: "checkmark")
                                    .font(VM.Font.caption.weight(.semibold))
                                    .foregroundStyle(VM.Palette.robot)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(VM.Palette.robotSoft, in: Capsule())
                            }
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // 入力例を数秒ごとに入れ替える(入力中・入力済みのときは止める)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                if Task.isCancelled { break }
                if orderText.isEmpty {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                        exampleIndex += 1
                    }
                }
            }
        }
    }

    private var currentExample: String {
        let examples = [String(localized: "笑顔の場面を中心に、テンポよく"), String(localized: "商品の使い心地を話している所を多めに")]
        return examples[exampleIndex % examples.count]
    }

    /// 守ってほしいこと: 必ず残す場面と、案件の約束
    private var promisesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("守ってほしいこと", systemImage: "hand.raised.fill")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            VStack(spacing: 0) {
                Button {
                    player.pause()
                    showsKeepPicker = true
                } label: {
                    HStack(spacing: VM.Space.m) {
                        Image(systemName: keeps.isEmpty ? "pin" : "pin.fill")
                            .foregroundStyle(VM.Palette.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("必ず残す場面")
                                .font(VM.Font.body.weight(.semibold))
                                .foregroundStyle(VM.Palette.textPrimary)
                            Text(keepCaption)
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                    .padding(VM.Space.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(pickerSnapshot.clips.isEmpty)
                if onlyClipID == nil {
                    Divider()
                    Button {
                        showsSponsor = true
                    } label: {
                        SponsorSummaryRow(project: project)
                            .padding(VM.Space.m)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .vmCard(padding: 0)
        }
    }

    private var keepCaption: String {
        let seconds = keeps.reduce(0) { $0 + ($1.end - $1.start) }
        if keeps.isEmpty { return String(localized: "選んだ場面は、どちらの作り方でも切りません") }
        if settings.targetDuration > 0, !settings.automaticLength, seconds > settings.targetDuration {
            return String(localized: "合計 \(SponsorCheck.seconds(seconds))。選んだ長さより長いので、できあがりも長くなります")
        }
        return String(localized: "\(keeps.count) か所・合計 \(SponsorCheck.seconds(seconds))")
    }

    /// 画面下に固定した「このクリップを編集」(オーダーがあれば、先に読み取って設定に入れてから確かめる)
    private var buildBar: some View {
        VStack(spacing: 6) {
            Button {
                let order = orderText.trimmingCharacters(in: .whitespacesAndNewlines)
                if order.isEmpty || order == lastReadOrder {
                    showBuildConfirm = true
                } else {
                    readOrder(thenBuild: true)
                }
            } label: {
                HStack(spacing: VM.Space.s) {
                    if isReadingOrder {
                        ProgressView()
                            .tint(VM.Palette.onAccent)
                    } else {
                        Image(systemName: "wand.and.stars")
                            .symbolEffect(.pulse, options: .repeating, isActive: !project.isEmpty && !analysis.isRunning)
                    }
                    Text(isReadingOrder ? String(localized: "オーダーを読み取り中") : String(localized: "このクリップを編集"))
                }
                .frame(minHeight: VM.Space.xl)
            }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            .disabled(project.isEmpty || analysis.isRunning || isReadingOrder)
            Text("できあがりは「元に戻す」でいつでも戻せます")
                .font(VM.Font.toolLabel)
                .foregroundStyle(VM.Palette.textSecondary)
        }
        .padding(.horizontal, VM.Space.l)
        .padding(.top, 10)
        .padding(.bottom, VM.Space.s)
        .background(VM.Palette.background)
    }

    /// オーダーの文章を読み取って設定に入れる。thenBuild なら続けて作る前の確認を出す
    private func readOrder(thenBuild: Bool) {
        let order = orderText
        guard !isReadingOrder else { return }
        if onlyClipID != nil, !lengthPickedByHand, AutoEditOrder.requestsAllFootage(order) {
            errorText = String(localized: "全部使う場合は、この画面を閉じると元のクリップがそのまま残ります。")
            return
        }
        orderFocused = false
        isReadingOrder = true
        Task { @MainActor in
            await interpret(order, keepsLength: lengthPickedByHand)
            isReadingOrder = false
            lastReadOrder = order.trimmingCharacters(in: .whitespacesAndNewlines)
            if thenBuild {
                showBuildConfirm = true
            }
        }
    }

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

    // MARK: 曲・見どころ・クリップ 1 つの編集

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

    /// 再生位置をそのハイライトの先頭(出力タイムライン上)へ動かす
    private func seek(to segment: HighlightSegment) {
        guard let clip = project.clips.first(where: { $0.id == segment.clipID }),
              let range = ClipFXTimeline.range(of: segment.clipID, in: project) else { return }
        let offset = ClipFXTimeline.outputOffset(sourceTime: segment.start, clip: clip)
        player.seek(to: min(range.lowerBound + offset, range.upperBound))
    }

    private func analyzeHighlights() {
        // このクリップだけのときは、そのクリップだけのプロジェクトで見どころを探す
        let snapshot: ProjectSnapshot
        if let onlyClipID {
            guard let reduced = clipOnlySnapshot(onlyClipID) else { return }
            snapshot = reduced
        } else {
            snapshot = project.snapshot()
        }
        var current = settings
        if let style = activeTrend {
            var hints = current.planHints ?? AutoEditPlanHints()
            style.apply(to: &hints, pace: current.pace)
            current.planHints = hints
        }
        let wanted = current
        analysis.run(title: String(localized: "見どころを探しています")) { report in
            // スタイルが「おまかせ」なら、作るときと同じように素材から決めてから探す(見どころの選び方がスタイルで変わるため)
            let resolved = try await Self.resolvedSettings(wanted, snapshot: snapshot) { fraction in report(0.05 * fraction) }
            let found = try await HighlightAnalyzer.analyze(snapshot: snapshot, settings: resolved) { fraction in
                report(0.05 + 0.95 * fraction)
            }
            if Task.isCancelled { return }
            highlights = found.sorted { $0.start < $1.start }
        } onError: { error in
            errorText = String(localized: "見どころを探せませんでした。このまま作ると、全体から均等に選びます。\n\n詳細: ") + error.localizedDescription
        }
    }

    /// 作る・見どころを探す直前の設定: スタイルを人が選んでいなければ、素材から決める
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
        guard let reduced = clipOnlySnapshot(id) else { return }
        let expected = project.snapshot()
        let selection = window
        let current = adding(keeps, to: settings, for: reduced).forClipCut(hasBGM: reduced.audio.bgmURL != nil)
        let musicStart = songStart(inClip: id)
        let chosen = highlights
        player.pause()
        let idForBuild = UUID()
        buildID = idForBuild
        buildingWithAI = false
        analysis.run(title: String(localized: "おまかせ編集で作成中")) { report in
            let meter = AutoBuildMeasure(ai: false, clip: true)
            defer {
                meter.end(cancelled: Task.isCancelled)
                if buildID == idForBuild && !Task.isCancelled {
                    buildID = nil
                    buildingWithAI = false
                }
            }
            let resolved = try await Self.resolvedSettings(current, snapshot: reduced) { fraction in report(0.05 * fraction) }
            var missedBeats = false
            let result = try await AutoEditor.build(snapshot: reduced, settings: resolved, highlights: chosen,
                                                    foundBeats: { missedBeats = !$0 }, songStart: musicStart,
                                                    progress: { fraction in report(0.05 + 0.95 * fraction) })
            if Task.isCancelled { return }
            guard expected == project.snapshot(), selection == window,
                  let selected = reduced.clips.first,
                  let original = project.clips.first(where: { $0.id == id }),
                  let placement = project.outputRange(ofClip: id) else { return }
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
                errorText = String(localized: "このクリップから残す所を選べませんでした。長さを変えてお試しください。")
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
                guard removed.allSatisfy({ bounds.contains($0.start) && bounds.contains($0.end) }) else { return }
            }
            guard !removed.isEmpty else {
                dismiss()
                meter.completed = true
                onApplied(String(localized: "このクリップには詰める所がありませんでした"))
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
            edit.additions = AutoEditReport.Additions.merged(nil, start.autoEditReport?.additions, in: opened)
            edit.fillReasons(current: project.clips)
            project.autoEditReport = edit
            meter.completed = true
            player.seek(to: placement.start)
            dismiss()
            let done = String(localized: "このクリップの \(String(format: "%.1f", seconds)) 秒を詰めて、見どころだけにしました")
            onApplied(missedBeats ? done + "\n" + Self.missedBeatsNote : done)
        } onError: { error in
            errorText = String(localized: "もう一度「このクリップを編集」を押してください。続くときは、長さを変えてお試しください。\n\n詳細: ") + error.localizedDescription
        }
    }

    // MARK: 組み立て

    private func preserveManualChanges(from previous: AutoEditSettings, to current: AutoEditSettings) {
        guard previous != current else { return }
        manualChanges.append(ManualChange(previous: previous, current: current))
        if var point = beforeWish {
            point.settings = point.settings.takingChanges(from: previous, to: current)
            if previous.targetDuration != current.targetDuration || previous.automaticLength != current.automaticLength {
                point.lengthIsExplicit = !current.automaticLength
                point.lengthPickedByHand = !current.automaticLength
            }
            beforeWish = point
        }
        highlights = nil
        answer = nil
    }

    /// AI カットに渡す注文
    private func cutWishes(_ settings: AutoEditSettings, snapshot: ProjectSnapshot, current: [AutoEditShotHint]) -> AICutEditor.Wishes {
        AICutEditor.Wishes(order: talk.orderText, automaticLength: settings.automaticLength, keeps: settings.planHints?.keeps ?? [],
                           must: snapshot.sponsorBrief?.mustSay ?? [], avoid: snapshot.sponsorBrief?.avoid ?? [], current: current)
    }

    /// 設定に、必ず残す場面(人が選んだ所・手で直した所・案件で入れる約束の言葉がある所)と、作り方や文で頼まれた目安を足したもの
    private func adding(_ scenes: [AutoEditShotHint], to settings: AutoEditSettings, protected: ProjectSnapshot? = nil,
                        for snapshot: ProjectSnapshot) -> AutoEditSettings {
        let handmade = protected.map(VM3Keep.hints) ?? []
        let all = AutoEditScenes.merged(handmade + scenes + SponsorCheck.mustSayKeeps(project.sponsorBrief, snapshot: snapshot))
        let mood = onlyClipID == nil ? AutoEditOrder.musicMood(talk.request) : nil
        let subject = onlyClipID == nil ? AutoEditOrder.subject(in: talk.request) : nil
        guard !all.isEmpty || settings.planHints != nil || activeTrend != nil || protected != nil || mood != nil || subject != nil else {
            return settings
        }
        var hints = settings.planHints ?? AutoEditPlanHints()
        hints.keeps = all
        activeTrend?.apply(to: &hints, pace: settings.pace)
        if let mood { hints.musicMood = mood.rawValue }
        if let subject { hints.subject = subject }
        // 手直しを守る作り直しは、前に作った作品がそのまま元になる。曲の下で小さくした音を、もう一度小さくしない
        if protected != nil { hints.ambientLevel = 1 }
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
        let requested = adding(job.keeps, to: chosenSettings, protected: job.protected, for: original)
        let keptScenes = requested.planHints?.keeps ?? []
        let wishes = cutWishes(requested, snapshot: original, current: job.current)
        let submittedTalk = talk
        let submittedReading = reading
        /// 切ってほしいと言われた時刻の所(直しのときは、いまの動画の時刻)
        let seen = job.protected == nil && submittedTalk.isFollowUp ? beforeBuilding : original
        let unasked = VM3Keep.rebase(AutoEditChat.hints(for: submittedReading.cuts, in: seen), from: seen, to: original)
        let firstOrder = submittedTalk.isFollowUp
            ? beforeBuilding.autoEditReport?.recipe?.initialOrder ?? submittedTalk.initialRequest
            : submittedTalk.request
        let previousRestored = submittedTalk.isFollowUp
            ? beforeBuilding.autoEditReport?.recipe?.restoredKeeps.map { EditKeeps.intersection($0, job.keeps) }
            : nil
        let chosen = original.clips == beforeBuilding.clips ? highlights : nil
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
        let pick = activeTrend == nil || job.protected != nil ? TrendPick() : trend
        // 前に付けた字幕は、元の動画から作り直しても付ける
        let hadCaptions = submittedTalk.isFollowUp && !beforeBuilding.subtitles.isEmpty
        let wantsCaptions = !submittedReading.removesCaptions
            && (submittedReading.wantsCaptions || hadCaptions || (pick.style != nil && pick.captions))
        let makesCaptions = wantsCaptions && TrendFinisher.CaptionWork(original) == .make
        let captionScopes = CaptionScopes(project: recoveryProjectID, hasBrief: project.sponsorBrief != nil)
        let usesTrend = activeTrend != nil
        let appliedPattern = activeVideoPattern
        let idForBuild = UUID()
        buildID = idForBuild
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
            var candidates = chosen
            var aiNotes: [String] = []
            var talkOptions = cleanup
            /// AI が「詰めずに残す」と選んだ間
            var aiPauses: [AutoEditShotHint] = []
            var requests: [AutoEditReport.Request] = []
            var reasons: [AutoEditReport.Reason] = []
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
                        // 字幕が無ければ、端末の中で聞き取った言葉を文字で渡す(ボタンの下に、送ることを書いてある)
                        let heard = sendsVideo ? [:] : try await reader.lines(in: snapshot) { fraction in report(0.04 + 0.1 * fraction) }
                        let input = try await AICutEditor.collect(snapshot: snapshot, source: sendsVideo ? .video : .quick, heard: heard) { fraction in
                            report(sendsVideo ? 0.04 + 0.16 * fraction : 0.14 + 0.06 * fraction)
                        }
                        try Task.checkCancellation()
                        report(0.22)
                        balanceBefore = balance
                        let plan = try await AICutEditor.request(input, targetSeconds: current.targetDuration, wishes: wishes,
                                                                 clipIDs: snapshot.clips.map(\.id), price: points)
                        received = CutAnswer(clips: snapshot.clips, plan: plan, usesHeard: input.usesHeard)
                        if buildID == idForBuild { answer = received }
                    }
                    try Task.checkCancellation()
                    report(0.4)
                    guard let applied = AICutEditor.hints(from: received.plan, clips: snapshot.clips, base: current.planHints) else {
                        answer = nil
                        tellAI(String(localized: "使える場面が見つかりませんでした。"))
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
            let buildSnapshot = snapshot
            let buildSettings = current
            let buildHighlights = candidates
            var missedBeats = false
            let made = try await AutoEditor.build(snapshot: buildSnapshot,
                                                  settings: buildSettings,
                                                  highlights: buildHighlights,
                                                  readSpoken: { clips in
                                                      try await reader.plan(in: clips) { fraction in
                                                          report(buildStart + (buildEnd - buildStart) * (0.72 + 0.13 * fraction))
                                                      }
                                                  },
                                                  foundBeats: { missedBeats = !$0 },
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

            let builtCopy = completed.snapshot()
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
                if trimmed.removeOutputRanges(leftovers) > 0.05, !trimmed.clips.isEmpty { completedSnapshot = trimmed.snapshot() }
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
            let finished = TrendFinisher.finish(completedSnapshot, pick: pick, colors: colorsClips,
                                                pickedMusic: pickedSong != nil, addsBed: !submittedTalk.isFollowUp)
            completedSnapshot = finished.snapshot
            var added = finished.added ?? AutoEditReport.Additions()
            added.song = pickedSong
            if pick.style == nil {
                completedSnapshot = TrendFinisher.keepingOpening(beforeBuilding.autoEditReport?.additions, of: original, in: completedSnapshot)
            }
            for look in job.looks.compactMap(AutoEditChat.Touch.init(recorded:)) {
                completedSnapshot = look.apply(to: completedSnapshot, onlyClips: true)
            }
            for touch in submittedReading.touches { completedSnapshot = touch.apply(to: completedSnapshot) }
            let finalLength = CompositionBuilder.totalDuration(for: completedSnapshot)
            guard !completedSnapshot.clips.isEmpty, finalLength.isFinite, finalLength > 0.05 else {
                tell(String(localized: "残せる場面がなかったので、変えていません。"), fix: .none)
                return
            }
            // 素材が頼んだ長さに足りないときは、そう伝える(黙って短い動画になると、長さを無視したように見える)
            var notes: [String] = aiNotes
            /// 会話に出す一言(ほかの細かいことは「くわしい結果」に)
            var remark: String? = nil
            if let style = pick.style { notes.insert(String(localized: "「\(style.name)」の作り方で仕上げました"), at: 0) }
            if job.protected != nil, VM3Keep.missed(target: requested.targetDuration, actual: finalLength, automatic: requested.automaticLength),
               finalLength > requested.targetDuration * 1.1 {
                let seconds = Int(finalLength.rounded(.up))
                notes.append(String(localized: "手で直した所を守った結果、仕上がりは約\(seconds)秒です。もっと短くするには「はじめから作り直す」を選んでください。"))
                remark = String(localized: "これ以上は短くできません。")
            } else if !aiCut, !keptScenes.isEmpty, requested.targetDuration > 0, !requested.automaticLength,
               finalLength > requested.targetDuration * 1.15 {
                notes.append(String(localized: "必ず残す場面を優先したため、選んだ長さより長くなりました"))
            }
            if !requested.automaticLength, current.targetDuration > 0, finalLength < current.targetDuration * 0.8 {
                notes.append(String(localized: "素材が足りないため、\(AutoEditOrder.durationText(current.targetDuration))ではなく\(AutoEditOrder.durationText(finalLength))になりました。クリップを足すと長くできます"))
            }
            if let summary = plan.summaryText { notes.append(summary) }
            if !removedUnasked.isEmpty {
                notes.append(String(localized: "切るか迷った所を \(removedUnasked.count) か所、聞かずに外しました"))
            }
            // 同じ理由(許可が無いなど)で言い直しも調べられなかったときは、字幕のほうの一言だけにする
            if let trouble = reader.troubleText, captionTrouble?.isAboutReading != true { notes.append(trouble) }
            if let captionTrouble {
                notes.append(captionTrouble.text)
                remark = captionTrouble.shortText
            } else if submittedReading.wantsCaptions, completedSnapshot.subtitles.isEmpty {
                remark = String(localized: "字幕にできる声がありません。")
            }
            if let musicNote { notes.append(musicNote) }
            if missedBeats { notes.append(Self.missedBeatsNote) }
            if let preferences {
                let matched = preferences.matchingResult(completedSnapshot, settings: chosenSettings, seconds: finalLength)
                if let line = PatternChoice.appliedNote(matched, music: EditMusic.hasMusic(completedSnapshot)) {
                    notes.append(line)
                }
            }

            if !aiCut {
                requests = AutoEditFreeVerification.evaluate(original: original, output: completedSnapshot, settings: requested,
                                                             keeps: keptScenes, wish: submittedTalk.request, reading: submittedReading)
            } else {
                // AI の自己申告とは別に、完成したタイムライン上でも長さと保護区間を照合する。
                if !requested.automaticLength, !submittedTalk.isFollowUp || job.settings.targetDuration != settings.targetDuration {
                    requests.insert(AutoEditFreeVerification.lengthResult(
                        original: original, output: completedSnapshot, settings: requested, actual: finalLength,
                        originalSeconds: CompositionBuilder.totalDuration(for: original), wish: submittedTalk.request
                    ), at: 0)
                }
                requests += keptScenes.map {
                    AutoEditFreeVerification.keepResult(hint: $0, original: original, output: completedSnapshot)
                }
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
            var edit = AutoEditReport(
                original: VideoPatternRules.prepared(original, pattern: appliedPattern),
                reasons: reasons, requests: requests, notes: notes, usedAI: aiCut,
                recipe: AutoEditReport.Recipe(settings: recorded, order: submittedTalk.completeOrderText,
                                              keeps: AutoEditScenes.merged(job.keeps), initialOrder: firstOrder,
                                              restoredKeeps: previousRestored)
            )
            edit.recipe?.retakeSpeaker = speaker
            let looks = (submittedTalk.isFollowUp ? beforeBuilding.autoEditReport?.recipe?.looks ?? [] : [])
                + submittedReading.touches.compactMap(\.recordName)
            edit.recipe?.looks = looks.isEmpty ? nil : looks
            if usesTrend { edit.recipe?.trendPick = trend }
            edit.additions = AutoEditReport.Additions.merged(added, beforeBuilding.autoEditReport?.additions, in: completedSnapshot)
            edit.inheritFirst(from: beforeBuilding.autoEditReport)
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
            if let id = recoveryProjectID {
                CorrectionMeter.begin(id, finalSnapshot, retry: submittedTalk.isFollowUp)
            }
            if appliedPattern != nil {
                Analytics.shared.track("style_apply", ["mode": aiCut ? "ai" : "free"])
            }
            player.seek(to: 0)
            meter.completed = true
            finishRound(before: beforeBuilding, remark: remark)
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
        if usesAI {
            tellAI(String(localized: "動画を作れませんでした。"))
        } else {
            tell(String(localized: "動画を作れませんでした。"))
        }
    }

    /// できあがりを会話に出して、直したい所を聞けるようにする
    private func finishRound(before: ProjectSnapshot, remark: String?) {
        let wasChange = round.isChange && !round.isRedo
        showsMade = true
        startsFromFirst = false
        round = Round()
        talk = AutoEditTalk()
        reading = AutoEditOrder.Reading()
        answer = nil
        balanceBefore = nil
        photosOnly = false
        AutoEditDraft.order = ""
        AutoEditDraft.trend = TrendPick()
        adoptRecipe()
        refreshFirstBase()
        refreshResult()
        let after = project.snapshot()
        let seconds = CompositionBuilder.totalDuration(for: after)
        if !wasChange {
            chat.say(AutoEditChat.headline(seconds: seconds, original: result?.before ?? seconds))
        } else if AutoEditChat.looksSame(before, after) {
            chat.say(String(localized: "変わった所はありませんでした。"))
        } else {
            chat.say(String(localized: "直しました。"))
        }
        if let remark { chat.say(remark, as: .trouble) }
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
}
#endif

/// おまかせ編集の書きかけ(アプリを閉じるまで覚えておく。別の作品では使わない)
@MainActor
enum AutoEditDraft {
    static var keeps: [AutoEditShotHint] = []
    static var order = ""
    static var trend = TrendPick()
    static var clipIDs: Set<UUID> = []
}

/// 素材 → 完成 の長さを 2 本の帯で見せる(長さ・スタイルを選ぶたびに下の帯が伸び縮みする)
private struct AutoEditCompressionView: View {
    let source: Double
    let target: Double
    let styleName: String

    private var ratio: Double {
        guard target > 0, source > 0, target < source else { return 1 }
        return max(0.06, target / source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("素材")
                Spacer()
                Text(MediaTimeText.precise(source))
                    .monospacedDigit()
            }
            .font(VM.Font.time)
            .foregroundStyle(VM.Palette.textSecondary)
            Capsule()
                .fill(VM.Palette.textDisabled)
                .frame(height: 8)
            HStack(spacing: VM.Space.xs) {
                Image(systemName: "sparkles")
                Text("完成")
                Text(verbatim: "・\(styleName)")
                Spacer()
                Text(autoEditSeconds(target))
                    .monospacedDigit()
            }
            .font(VM.Font.time.weight(.semibold))
            .foregroundStyle(VM.Palette.robot)
            .padding(.top, VM.Space.xs)
            GeometryReader { geo in
                Capsule()
                    .fill(VM.Palette.robot)
                    .frame(width: max(12, geo.size.width * CGFloat(ratio)))
            }
            .frame(height: 8)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: ratio)
    }
}

/// スタイルの見本カード(見本 + 名前 + 一言)
private struct AutoEditStyleCard: View {
    let style: AutoEditStyle
    let isSelected: Bool
    let action: () -> Void

    private static let width: CGFloat = 104

    private var tagline: String {
        switch style {
        case .documentary: return String(localized: "章立てで、じっくり見せる")
        case .vlog: return String(localized: "旅の空気をテンポよく")
        case .short: return String(localized: "見どころだけを速いテンポで")
        case .family: return String(localized: "笑顔の場面をやさしくつなぐ")
        case .howto: return String(localized: "手順がわかる解説に")
        }
    }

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
                Text(tagline)
                    .font(VM.Font.toolLabel)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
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
                Text("動画に合わせて選ぶ")
                    .font(VM.Font.toolLabel)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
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

/// AI がやることの 1 項目(タップでオン・オフ)
private struct AutoEditAbilityTile: View {
    let icon: String
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                isOn.toggle()
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(isOn ? VM.Palette.accent : VM.Palette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(isOn ? VM.Palette.accentSoft : VM.Palette.surfaceRaised, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(VM.Font.caption.weight(.semibold))
                        .foregroundStyle(isOn ? VM.Palette.textPrimary : VM.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(VM.Font.toolLabel)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? VM.Palette.accent : VM.Palette.textDisabled)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                    .strokeBorder(isOn ? VM.Palette.accent : VM.Palette.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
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
