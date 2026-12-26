import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import Observation

// =====================================================================
// 第4弾: ワンタップ編集
//   - AutoEditSheetView           : おまかせ編集(スタイル・長さ・BGM・タイトル・ハイライト解析 → AutoEditor.build)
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

/// できあがりの画面で頼まれた直し
struct AutoEditFollowUp: Equatable {
    var text: String
    /// 文で依頼した場合だけ、この型を使う。
}

/// 作品全体のときは会話(AutoEditTalkView)で決めて作る。クリップ 1 つのときは設定の画面
struct AutoEditSheetView: View {
    @Bindable var project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    /// クリップを選んで開いたときは、このクリップだけを編集する(見どころを残してほかを詰める。BGM・タイトル・色は変えない)。
    /// nil ならプロジェクト全体を作り直す
    var recoveryProjectID: UUID? = nil
    var onlyClipID: UUID? = nil
    /// できあがりの画面から、直しを頼まれて開いた
    var followUp: AutoEditFollowUp? = nil
    /// 置き換えが終わった後に呼ぶ(サムネイルの読み直しなど)。話の整理をした結果の一言があれば渡す
    var videoPattern: VideoPattern? = nil
    let onApplied: (String?) -> Void

    private var activeVideoPattern: VideoPattern? {
        guard VideoPatternRules.shouldUse(
            pattern: videoPattern,
            onlyClipID: onlyClipID,
            isFollowUp: talk.isFollowUp
        ) else {
            return nil
        }
        return videoPattern
    }

    @Environment(\.dismiss) private var dismiss

    /// 初期値は、長さもスタイルも「おまかせ」(長さの目安は開いたときに素材から入れる。スタイルは AutoEditor.inferStyle)
    @State private var settings: AutoEditSettings = {
        var s = AutoEditSettings()
        s.style = .short
        s.styleIsExplicit = false
        s.targetDuration = 30
        s.automaticLength = true
        return s
    }()
    @State private var highlights: [HighlightSegment]? = nil
    /// タイトル・オプション・見どころをまとめた「詳細」を開いているか
    @State private var showsMore = false
    /// 見つけた見どころの一覧を開いているか(閉じておくと長くならない)
    @State private var showsHighlights = false
    @State private var analysis = EditorAnalysisRunner()
    @State private var errorText: String?
    @State private var showBuildConfirm = false
    @State private var confirmStop = false
    @State private var showFailurePoints = false
    @State private var buildID: UUID?
    @State private var buildingWithAI = false
    /// 「BGMを選ぶ」のシート(用意された曲とファイル。AutoEditBGMPickerSheet)を開いているか
    @State private var isBGMImporterPresented = false
    /// シートでファイルから選んだ曲(シートを閉じてから取り込む)
    @State private var pickedBGMFile: Result<[URL], Error>?
    /// シートを開いたときの BGM(用意された曲に変えたかを閉じたときに見る)
    @State private var bgmURLBeforePicker: URL?
    /// オーダー(やりたいことを文章で)と、読み取った内容
    @State private var orderText = ""
    @State private var orderSummary: [String] = []
    @State private var isReadingOrder = false
    /// 最後に読み取ったオーダー(同じ文のままなら、手で変えた項目を読み取りで上書きしない)
    @State private var lastReadOrder = ""
    @FocusState private var orderFocused: Bool
    /// 入力欄に見せている入力例の番号(数秒ごとに進む)
    @State private var exampleIndex = 0
    /// 長さを人(長さのボタン・オーダーの言葉)が決めたか。AI のオーダー読み取りの長さで上書きしないように
    @State private var lengthIsExplicit = false
    /// 長さを画面で選んだか(オーダーの文章に別の長さがあっても、選んだ長さを使う)
    @State private var lengthPickedByHand = false
    /// 送り先の同意を出している間(「これで作る」を二重に押せないように)
    @State private var isConfirming = false
    /// 会話の中身
    @State private var talk = AutoEditTalk()
    @State private var talkTask: Task<Void, Never>?
    /// AI に頼んだ質問(同じ依頼で戻って進み直しても、もう一度ポイントを使わないように取っておく)
    @State private var asked: AskedQuestions?
    @State private var proposal: AutoEditTalk.Proposal?
    @State private var proposalText = ""
    @State private var choices: [String: ProposalChoice] = [:]
    /// 話した言葉から、提案の候補を探している間
    @State private var voiceTask: Task<Void, Never>?
    @State private var voiceGeneration = UUID()
    /// 探し終えたか(と、伝えること)
    @State private var voiceIsDone = false
    @State private var voiceNotice: String?
    /// 提案の「この設定にする」「この長さにする」を押す前の様子(元に戻すとき・作り方の選び直しに使う)
    @State private var beforeAdvice: AutoEditSettings?
    @State private var beforeProposedLength: Checkpoint?
    /// できあがりを作品に入れて閉じるところ(クリップが変わっても、提案を作り直さない)
    @State private var isFinishing = false
    /// 依頼の前と、答える前ごとの設定(戻ったときに、取り消した答えが残らないように)
    @State private var checkpoints: [Checkpoint] = []
    /// 会話に出す一言(質問を作れなかった理由・読み取れなかったことなど)
    @State private var talkNotice: String?
    /// 依頼の文から、かんたん自動の設定に入れられるものが無かったか
    @State private var isUnread = false
    /// 「こだわり設定」を開いているか
    @State private var showsDetails = false
    /// 作り直しのときの元の作品(前に作る前のもの)。nil ならいまの作品から作る
    @State private var protectedBase: ProjectSnapshot?
    @State private var redoBase: ProjectSnapshot?
    /// 「流行りの作り方」で選んだこと
    @State private var trend = TrendPick()
    /// 前に作った作品で作り方を選んだときの、元の作品(切ったあとの動画に、もう一度別の作り方を重ねない)
    @State private var trendBase: ProjectSnapshot?
    /// trendBase が、どの回もかける前の作品から作ったものか(いまの作品から作ったものなら false)
    @State private var trendBaseIsFirst = false
    /// 切る前の動画を読み込んでいる間だけ入る(読み込み終わる前に進むと、切ったあとの動画から作ることになる)
    @State private var loadingFirst: UUID?
    private struct AskedQuestions {
        var order: String
        var snapshot: ProjectSnapshot
        var owner: String
        var task: Task<AutoEditTalk.Consultation, Error>

        @MainActor func matches(_ input: ProjectSnapshot) -> Bool {
            owner == String(describing: AccountService.shared.userID) &&
            snapshot.clips == input.clips && snapshot.subtitles == input.subtitles
        }
    }

    private struct Checkpoint {
        var settings: AutoEditSettings
        var orderSummary: [String]
        var isUnread: Bool
        var lengthIsExplicit: Bool
        var lengthPickedByHand: Bool
    }

    /// 前回の有料選択を、新しい依頼に自動で適用しない。
    @State private var cutEngine = "standard"

    @State private var methodGeneration = UUID()
    @State private var detailsBefore: AutoEditSettings?
    /// 「こだわり設定」で変えた所(古い順)。最初の画面に戻って作り方を選び直しても、そのまま使う
    @State private var manualChanges: [ManualChange] = []
    private struct ManualChange {
        var previous: AutoEditSettings
        var current: AutoEditSettings
        /// 変えたときの依頼の文
        var wish: String
    }
    @State private var approvedCutMaximum = 0
    @State private var selectedAnswerKeeps: [AutoEditShotHint] = []
    @State private var choosingAnswerScenes = false
    /// 必ず残す場面(元素材上の秒)
    @State private var keeps: [AutoEditShotHint] = []
    @State private var showsKeepPicker = false
    @State private var showsSponsor = false
    @State private var showsReport = false

    /// AI カットができなかった理由(いつもの自動で作るかを聞く)
    @State private var aiCutFailure: String?
    @State private var cutRecovery: CloudAIRecovery = .none
    /// 動画を送れずに止まった(AI にはまだ頼んでいない)ので、写真に替えて作るかを聞く
    @State private var offersStills = false
    /// AI カットで見せるもの("video" = 動画、"stills" = 静止画。前回の選択を覚える)
    @AppStorage("vm.autoEdit.aiCutSource") private var aiCutSourceRaw = "video"

    private var aiCutSource: AICutSource {
        AICutSource(rawValue: aiCutSourceRaw) ?? .video
    }

    /// AI カットを使うか(選べる版・設定で、プロジェクト全体を作るときだけ)
    private var canUseCutAI: Bool {
        VM3Keep.allowsAI(protected: protectedBase != nil, available: AICutEditor.isAvailable)
    }
    private var usesAICut: Bool {
        cutEngine == "astra" && onlyClipID == nil && canUseCutAI
    }

    /// このクリップだけを編集するときのクリップ(まだプロジェクトにあれば)
    private var onlyClip: Clip? {
        onlyClipID.flatMap { id in project.clips.first { $0.id == id } }
    }

    /// 作る元の作品
    private var source: ProjectSnapshot { redoBase ?? trendBase ?? project.snapshot() }

    /// 選んだ作り方(クリップ 1 つだけのとき・保存した型で作るときは使わない)
    private var activeTrend: TrendStyle? {
        onlyClipID == nil && activeVideoPattern == nil ? trend.style : nil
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

    var body: some View {
        NavigationStack {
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
                if let progress = analysis.progress {
                    ClipFXProgressOverlay(progress: Self.displayProgress(progress, ai: buildingWithAI)) {
                        if buildID != nil {
                            stopBuild(close: false)
                        } else {
                            analysis.cancel()
                        }
                    }
                }
            }
            .navigationTitle(onlyClipID != nil ? String(localized: "このクリップをおまかせ編集")
                             : (showsDetails ? String(localized: "こだわり設定") : String(localized: "おまかせ編集")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if showsDetails {
                        Button("戻る") { showsDetails = false }
                    } else {
                        Button("閉じる") {
                            if buildID != nil && analysis.isRunning {
                                confirmStop = true
                            } else {
                                closeEditor()
                            }
                        }
                        .alert("作成を止めて閉じますか?", isPresented: $confirmStop) {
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
            .interactiveDismissDisabled(analysis.isRunning || isConfirming)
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
            // AI カットができなかったときは、黙って別の作り方にせずに聞く
            .alert("「中身を見て編集」を完了できませんでした", isPresented: aiCutFailureIsPresented) {
                if cutRecovery == .points || cutRecovery == .signIn {
                    Button(cutRecovery.accountButtonTitle) { showFailurePoints = true }
                } else if offersStills {
                    Button("写真を送って作る") {
                        guard !analysis.isRunning, !isConfirming else { return }
                        aiCutSourceRaw = AICutSource.stills.rawValue
                        build()
                    }
                } else {
                    Button("残高を確認") { showFailurePoints = true }
                }
                Button("かんたん自動(無料)で作る") {
                    guard !analysis.isRunning, !isConfirming else { return }
                    // 無料に切り替える前に選択した保護区間を手動分に移す。
                    keeps = AutoEditScenes.merged(keeps + suggestionKeeps)
                    clearProposal()
                    cutEngine = "standard"
                    startBuild()
                }
                Button("やめる", role: .cancel) {}
            } message: {
                Text(aiCutFailure ?? "")
            }
                .sheet(isPresented: $showsKeepPicker, onDismiss: finishSceneSelection) {
                if choosingAnswerScenes {
                    AutoEditKeepPickerView(
                        snapshot: pickerSnapshot,
                        keeps: $selectedAnswerKeeps,
                        sponsorKeeps: requiredKeeps
                    )
                } else {
                    AutoEditKeepPickerView(
                        snapshot: pickerSnapshot,
                        keeps: combinedKeeps,
                        sponsorKeeps: requiredKeeps
                    )
                }
            }
            .sheet(isPresented: $showsSponsor) {
                SponsorCheckView(project: project, history: history)
            }
            .sheet(isPresented: $showsReport, onDismiss: refreshTrendBase) {
                AutoEditReportView(project: project, player: player, history: history, onFollowUp: { wish in
                    showsReport = false
                    beginFollowUp(wish)
                }, onEdit: { dismiss() })
            }
                .onChange(of: keeps) { _, value in AutoEditDraft.keeps = value }
                .onChange(of: showsDetails) { _, showing in
                if showing {
                    detailsBefore = settings
                } else if let previous = detailsBefore {
                    preserveManualChanges(from: previous, to: settings)
                    detailsBefore = nil
                }
            }
            .onChange(of: orderText) { _, _ in saveDraft() }
            .onChange(of: trend) { _, _ in
                // おまかせの長さは作り方で変わる(選ぶのをやめたら、ふだんの目安に戻す)
                if !talk.isStarted, settings.automaticLength { settings.targetDuration = automaticTarget }
                // 直しのときに入る値(前に作ったときの選び方)は、書きかけとして残さない
                if !talk.isFollowUp { saveDraft() }
            }
            .task(id: trend.style == nil) { await loadFirstVideos() }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            // 閉じて開き直した・「元に戻す」で作る前に戻したときは、選んだ場面とオーダーを残しておく
            if let followUp, !talk.isStarted {
                beginFollowUp(followUp)
                return
            }
            // 全画面広告のあとにも呼ばれるので、会話の途中なら何もしない
            guard !talk.isStarted else { return }
            if let pattern = activeVideoPattern, followUp == nil {
                cutEngine = "standard"
                approvedCutMaximum = 0
                highlights = nil
                keeps = []
                orderText = ""
                orderSummary = []
                isUnread = false

                settings = VideoPatternRules.settings(
                    pattern: pattern,
                    footage: sourceTotal,
                    vertical: isVerticalProject
                )

                lengthIsExplicit = !settings.automaticLength
                lengthPickedByHand = false

                checkpoints = []
                addCheckpoint()
                addCheckpoint()

                var initial = AutoEditTalk()
                initial.isStarted = true
                initial.isSkipped = true
                initial.isReading = false
                initial.isThinking = false
                initial.isChoosingMethod = false

                talk = initial
                talkNotice = String(localized: "保存したいつもの型を使います。今回だけ設定を変えることもできます。")
                return
            }

            if keeps.isEmpty {
                keeps = AutoEditDraft.keeps.filter { keep in
                    project.clips.contains {
                        $0.id == keep.clipID && $0.startTime <= keep.start + 0.05 && $0.endTime >= keep.end - 0.05
                    }
                }
            }
            loadDraft()
            if settings.automaticLength { settings.targetDuration = automaticTarget }
            // タイトルが空ならスタイルの既定のタイトル(「ある日の記録」など)を使う。
            // クリップ名は写真アプリの元のファイル名(IMG_1234 など)なので、初期値には入れない
            if project.audio.bgmURL == nil {
                settings.useBGMBeats = false
            }
        }
        .sheet(isPresented: $showFailurePoints) { AccountPointsSheet() }
        .onChange(of: analysis.isRunning) { _, running in
            guard !running else { return }
            confirmStop = false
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

    /// この作品の書きかけ(オーダーと作り方)を戻す
    private func loadDraft() {
        guard orderText.isEmpty, trend == TrendPick(),
              !AutoEditDraft.clipIDs.isDisjoint(with: project.clips.map(\.id)) else { return }
        orderText = AutoEditDraft.order
        trend = AutoEditDraft.trend
    }

    private func saveDraft() {
        // 何も書いていないときに、ほかの作品の書きかけを消さない
        if orderText.isEmpty, trend == TrendPick(), AutoEditDraft.clipIDs.isDisjoint(with: project.clips.map(\.id)) { return }
        AutoEditDraft.order = orderText
        AutoEditDraft.trend = trend
        AutoEditDraft.clipIDs = Set(project.clips.map(\.id))
    }

    private func closeEditor() {
        buildID = nil
        analysis.cancel()
        cancelTalk()
        isConfirming = false
        dismiss()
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
        buildID = nil
        var message = String(localized: "作成が止まりました。プロジェクトは変更していません。もう一度作成できます。")
        if buildingWithAI {
            message += "\n" + String(localized: "送ったあとに止めても、ポイントは使われます。もう一度作る前に、ポイント数を確かめてください。")
            Task { await AccountService.shared.refresh() }
        }
        errorText = message
        buildingWithAI = false
    }

    // 通信中は進捗率を推測せず、不定の表示に切り替える。
    static func displayProgress(_ progress: ClipFXProgress, ai: Bool) -> ClipFXProgress {
        guard ai, let fraction = progress.fraction, fraction < 0.4 else { return progress }
        var shown = progress
        if fraction < 0.22 {
            shown.title = String(localized: "素材を準備しています")
        } else {
            shown.title = String(localized: "いい場面を選んでいます(数分かかります)")
            shown.fraction = nil
        }
        return shown
    }

    private var errorIsPresented: Binding<Bool> {
        Binding<Bool>(
            get: { errorText != nil },
            set: { newValue in
                if !newValue { errorText = nil }
            }
        )
    }

    private var aiCutFailureIsPresented: Binding<Bool> {
        Binding<Bool>(
            get: { aiCutFailure != nil },
            set: { newValue in
                if !newValue { aiCutFailure = nil }
            }
        )
    }

    /// 「必ず残す場面」に出す素材(このクリップだけのときは、そのクリップだけ)
    private var pickerSnapshot: ProjectSnapshot {
        onlyClipID.flatMap { clipOnlySnapshot($0) } ?? source
    }

    private var requiredKeeps: [AutoEditShotHint] {
        SponsorCheck.mustSayKeeps(project.sponsorBrief, snapshot: pickerSnapshot)
    }

    // MARK: 編集の提案

    private func clearProposal() {
        stopVoices()
        voiceIsDone = false
        voiceNotice = nil
        proposal = nil
        proposalText = ""
        choices = [:]
        beforeAdvice = nil
        beforeProposedLength = nil
    }

    /// 提案から入れた設定と長さを、入れる前に戻す(そのあと自分で変えた項目は、そのまま)
    private func undoAdvice() {
        guard let proposal else { return }
        if let before = beforeAdvice {
            for item in proposal.advice(allowsMusic: true) where item.isApplied(settings) {
                item.restore(from: before, in: &settings)
            }
        }
        if let before = beforeProposedLength, !settings.automaticLength,
           settings.targetDuration == proposal.seconds.map(Double.init) {
            settings.targetDuration = before.settings.targetDuration
            settings.automaticLength = before.settings.automaticLength
            lengthIsExplicit = before.lengthIsExplicit
            lengthPickedByHand = before.lengthPickedByHand
        }
        beforeAdvice = nil
        beforeProposedLength = nil
    }

    private var activeProposal: AutoEditTalk.Proposal? {
        guard usesAICut, !talk.isFollowUp, let proposal, isFinishing || asked?.matches(source) == true else { return nil }
        return proposal
    }

    private var suggestionKeeps: [AutoEditShotHint] {
        activeProposal?.keeps(choices) ?? []
    }

    /// 提案のうち、選んだ分を足した会話(AI カットに渡す文の元)
    private var proposedTalk: AutoEditTalk { proposedTalk(forDisplay: false) }

    private func proposedTalk(forDisplay: Bool) -> AutoEditTalk {
        guard let plan = activeProposal else { return talk }
        let input = source
        var copy = talk
        copy.proposalNote = plan.note(text: proposalText, choices: choices, protected: userKeeps + requiredKeeps,
                                      clips: input.clips, forDisplay: forDisplay)
        return copy
    }

    private func stopVoices() {
        voiceGeneration = UUID()
        voiceTask?.cancel()
        voiceTask = nil
    }

    /// 字幕の無い素材で、依頼に合う発言を iPhone の中で探して候補に足す。
    /// isAutomatic: 押されていないのに始めたとき(見つからなくても何も言わず、データのダウンロードもしない)
    private func findVoices(isAutomatic: Bool = false) {
        let input = source
        guard voiceTask == nil, !voiceIsDone, activeProposal != nil, input.subtitles.isEmpty,
              !analysis.isRunning, !isConfirming else { return }
        let generation = UUID()
        voiceGeneration = generation
        voiceNotice = nil
        let request = talk.request
        voiceTask = Task { @MainActor in
            let scenes = AutoEditScenes.scenes(in: input, maxCount: 60)
            let found = (try? await SpokenReader.proposalExcerpts(clips: input.clips, scenes: scenes, request: request,
                                                                  downloads: !isAutomatic)) ?? .init(trouble: .failed)
            guard !Task.isCancelled, generation == voiceGeneration else { return }
            voiceTask = nil
            // 探しきれなかったときは、もう一度押せるようにしておく
            voiceIsDone = !found.canRetry
            if !isAutomatic { voiceNotice = found.notice }
            let moments = found.quotes.sorted { $0.key < $1.key }.compactMap { index, quote -> AutoEditTalk.Proposal.Moment? in
                guard scenes.indices.contains(index), !quote.isEmpty else { return nil }
                let scene = scenes[index]
                return AutoEditTalk.Proposal.Moment(
                    id: "local\(index)", hint: AutoEditShotHint(clipID: scene.clipID, start: scene.start, end: scene.end),
                    clipIndex: scene.clipIndex, quote: quote, shorten: false, local: true)
            }
            if let plan = activeProposal, !moments.isEmpty { proposal = plan.adding(moments) }
        }
    }

    private func voiceState(_ input: ProjectSnapshot) -> EditProposalCard.Voice {
        guard input.subtitles.isEmpty, input.clips.contains(where: { $0.hasAudio && !$0.isMuted && !$0.isStill }) else { return .hidden }
        if voiceTask != nil { return .searching }
        guard voiceIsDone else { return .offered(voiceNotice) }
        guard let voiceNotice else { return .hidden }
        return .finished(voiceNotice)
    }

    private func proposalCard(_ input: ProjectSnapshot) -> EditProposalCard? {
        guard let plan = activeProposal else { return nil }
        return EditProposalCard(
            plan: plan, clips: input.clips,
            locked: AutoEditScenes.merged(keeps + talk.keeps + requiredKeeps),
            text: $proposalText, choices: $choices, settings: $settings,
            duration: sourceTotal,
            allowsMusic: !removesMusic && !EditMusic.hasMusic(input),
            voice: voiceState(input),
            orderPreview: AutoEditTalk.withoutClipMarks(proposedTalk(forDisplay: true).completeOrderText(clipIDs: input.clips.map(\.id))),
            onLength: { seconds in
                if beforeProposedLength == nil { beforeProposedLength = checkpoint }
                setLength(seconds)
            },
            onVoice: { findVoices() },
            onCancelVoice: stopVoices,
            onPreview: { player.pause() },
            before: $beforeAdvice
        )
    }

    private var userKeeps: [AutoEditShotHint] {
        AutoEditScenes.merged(keeps + talk.keeps + suggestionKeeps)
    }

    private var combinedKeeps: Binding<[AutoEditShotHint]> {
        Binding(get: { userKeeps }, set: { selected in
                // 一覧で範囲を編集した時点で手動指定に移す。解除した候補を再び足さない。
                choices = choices.filter { $0.value != .keep }
                let update = EditKeeps.update(talk, manual: keeps, selected: selected)
                keeps = update.manual
                talk = update.talk
            })
    }

    private var removesMusic: Bool {
        onlyClipID == nil && AutoEditOrder.explicitlyRemovesMusic(talk.request)
    }

    /// AI カットに渡す注文
    private func cutWishes(_ settings: AutoEditSettings, snapshot: ProjectSnapshot) -> AICutEditor.Wishes {
        AICutEditor.Wishes(order: proposedTalk.orderText(clipIDs: snapshot.clips.map(\.id)), automaticLength: settings.automaticLength, keeps: settings.planHints?.keeps ?? [],
                           must: snapshot.sponsorBrief?.mustSay ?? [], avoid: snapshot.sponsorBrief?.avoid ?? [])
    }

    /// 設定に、必ず残す場面(人が選んだ所と、案件で入れる約束の言葉がある所)を足したもの
    private func settingsWithKeeps(_ snapshot: ProjectSnapshot) -> AutoEditSettings {
        var result = onlyClipID == nil
            ? EditMusic.settings(settings, for: snapshot, request: talk.request)
            : settings
        let protected = protectedBase.map(VM3Keep.hints) ?? []
        let all = AutoEditScenes.merged(protected + userKeeps + SponsorCheck.mustSayKeeps(project.sponsorBrief, snapshot: snapshot))
        guard !all.isEmpty || result.planHints != nil || activeTrend != nil || protectedBase != nil else { return result }
        var hints = result.planHints ?? AutoEditPlanHints()
        hints.keeps = all
        activeTrend?.apply(to: &hints, pace: result.pace)
        // 手直しを守る作り直しは、前に作った作品がそのまま元になる。曲の下で小さくした音を、もう一度小さくしない
        if protectedBase != nil { hints.ambientLevel = 1 }
        result.planHints = hints
        return result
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

    // MARK: セクション

    /// 会話(作品全体)
    private var conversation: some View {
        let snapshot = source
        let wishes = usesAICut ? cutWishes(settingsWithKeeps(snapshot), snapshot: snapshot) : nil
        let cost = wishes.map { AICutEditor.estimate(snapshot: snapshot, source: aiCutSource, wishes: $0) }
        return AutoEditTalkView(
            talk: talk,
            request: $orderText,
            usesAI: usesAICut,
            aiAvailable: canUseCutAI,
            askCost: questionCost(snapshot),
            combinedPrice: combinedPrice(snapshot),
            totalLimit: cutEstimate(snapshot).maximum + questionCost(snapshot),
            canSendVideo: AICutEditor.canUseVideo(snapshot),
            sourceChoice: $aiCutSourceRaw,
            methodWarning: methodWarning(snapshot),
            example: currentExample,
            clips: snapshot.clips,
            rows: summaryRows(snapshot),
            notice: summaryNotice ?? talkNotice,
            disclosure: wishes.map { AICutEditor.disclosure(snapshot: snapshot, source: aiCutSource, wishes: $0) },
            price: cost.map { String(localized: "カット分 約\($0.typical)ポイント（最大\($0.maximum)ポイント）") }
                ?? String(localized: "無料(ポイントは使いません)"),
            canBuild: !snapshot.clips.isEmpty && !analysis.isRunning && !isConfirming && !isLoadingFirst,
            hasReport: project.autoEditReport != nil,
            protecting: protectedBase != nil,
            checkingBalance: isConfirming && talk.phase == .choosingMethod,
            onStart: startTalk,
            onChoose: { choose($0) },
            onMethod: selectMethod,
            onKeeps: {
                player.pause()
                choosingAnswerScenes = false
                showsKeepPicker = true
            },
            onSponsor: {
                player.pause()
                showsSponsor = true
            },
            onAnswer: { answerFreely($0) },
            onBack: goBack,
            onSkip: skipTalk,
            onRedo: redoTalk,
            onSettings: { showsDetails = true },
            onReport: { showsReport = true },
            onBuild: build,
            suggestion: proposalCard(snapshot),
            trends: trendPicker(snapshot)
        )
        .onChange(of: snapshot.clips) { _, _ in invalidateProposal() }
        .onChange(of: snapshot.subtitles) { _, _ in invalidateProposal() }
        .onChange(of: String(describing: AccountService.shared.userID)) { _, _ in invalidateProposal() }
            .safeAreaInset(edge: .top, spacing: 0) {
                PatternOfferCard(pattern: followUp == nil ? activeVideoPattern : nil) { accepted in
                    accepted.apply(&settings)
                    lengthIsExplicit = !settings.automaticLength
                    if talk.phase == .summary && !accepted.fields.isEmpty {
                        talkNotice = String(localized: "採用した好みは今回から反映します。今回だけ「こだわり設定」で調整できます。")
                    }
                }
            }
            .disabled(isConfirming || analysis.isRunning)
    }

    /// 最初の画面の「流行りの作り方」
    private func trendPicker(_ snapshot: ProjectSnapshot) -> TrendStylePicker? {
        guard talk.phase == .request, onlyClipID == nil, activeVideoPattern == nil else { return nil }
        // 字幕の切り替えは、作る元の作品(前に作ったときは、切る前の動画)に字幕があるかで決まる
        let first = trend.style == nil ? nil : trendOriginal
        return TrendStylePicker(pick: $trend, captionWork: .init(first ?? snapshot), restarts: first != nil, isLoading: isLoadingFirst)
    }

    /// かんたん自動で作るときに、反映できないことがあれば伝える
    private var summaryNotice: String? {
        guard talk.phase == .summary, !usesAICut else { return nil }
        var messages: [String] = []

        if isUnread {
            messages.append(unreadNote)
        }

        if hasAnswersOnlyForAI {
            messages.append(Self.aiOnlyAnswersNote)
        }

        if AutoEditFreeVerification.hasContentRequest(talk.request) {
            messages.append(String(localized: "特定の人物や出来事を見分ける希望には対応していません。必要な場面を自分で選んでください。"))
        }

        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    /// かんたん自動では使えない答え(AI の質問への、「残す」と「おまかせ」以外)があるか
    private var hasAnswersOnlyForAI: Bool {
        talk.answers.contains { answer in
            guard answer.question.id.hasPrefix("ai") else { return false }
            if case .keep = answer.effect { return false }
            return answer.text != String(localized: "おまかせ")
        }
    }

    private static var aiOnlyAnswersNote: String {
        String(localized: "無料の自動編集では「残す場面」だけ反映します。")
    }

    /// 「こう作ります」に並べる行
    private func summaryRows(_ snapshot: ProjectSnapshot) -> [AutoEditTalkRow] {
        guard talk.phase == .summary else { return [] }
        var rows: [AutoEditTalkRow] = []
        let wish = talk.request.trimmingCharacters(in: .whitespacesAndNewlines)
        rows.append(AutoEditTalkRow(title: talk.isFollowUp ? String(localized: "直す所") : String(localized: "内容"),
                                    value: wish.isEmpty ? String(localized: "おまかせ") : wish))
        let length: String
        if settings.automaticLength {
            length = usesAICut ? String(localized: "おまかせ(中身を見て決めます)")
                               : String(localized: "おまかせ(約 \(autoEditSeconds(settings.targetDuration)))")
        } else if talk.isFollowUp, settings.targetDuration > 0 {
            length = "\(autoEditSeconds(project.totalDuration)) → \(autoEditSeconds(settings.targetDuration))"
        } else {
            length = autoEditSeconds(settings.targetDuration)
        }
        let sponsor = SponsorCheck.mustSayKeeps(
            project.sponsorBrief,
            snapshot: snapshot
        )

        let kept = userKeeps

        var description: [String] = []

        if !wish.isEmpty {
            description.append(wish)
        }

        if let style = activeTrend {
            description.append(String(localized: "「\(style.name)」の作り方"))
        }

        if let purpose = talk.selectedPurpose, purpose != .automatic {
            description.append(purpose.label)
        }

        if usesAICut {
            for answer in talk.answers where answer.question.id.hasPrefix("ai") {
                if answer.text != String(localized: "おまかせ") {
                    description.append(answer.text)
                }
            }
        }

        rows[0] = AutoEditTalkRow(
            title: String(localized: "内容"),
            value: description.isEmpty
                ? String(localized: "おまかせ")
                : description.joined(separator: "\n")
        )

        rows.append(AutoEditTalkRow(
                title: String(localized: "残す場面"),
                value: kept.isEmpty
                    ? String(localized: "おまかせ")
                        : String(localized: "\(kept.count) か所")
                ))
            if !sponsor.isEmpty {
                rows.append(AutoEditTalkRow(title: String(localized: "案件の約束で自動選択"),
                        value: String(localized: "\(AutoEditScenes.merged(sponsor).count) か所")))
            }
            if removesMusic {
                rows.append(AutoEditTalkRow(title: String(localized: "音楽"), value: String(localized: "BGM なし")))
            }

        rows.append(AutoEditTalkRow(
                title: String(localized: "長さ"),
                value: length
            ))

        if let style = activeTrend {
            rows += trendRows(style, snapshot: snapshot)
        } else if activeProposal != nil {
            if settings.styleIsExplicit {
                rows.append(AutoEditTalkRow(title: String(localized: "スタイル"), value: settings.style.displayName))
            }
            rows.append(AutoEditTalkRow(title: String(localized: "テンポ"), value: AutoEditTalk.Proposal.Advice.pace(settings.pace).label))
            if !removesMusic {
                let music = EditMusic.hasMusic(snapshot) ? String(localized: "今の曲を使う")
                    : settings.wantsMusic == false ? String(localized: "BGM なし") : String(localized: "自動選曲")
                rows.append(AutoEditTalkRow(title: String(localized: "音楽"), value: music))
            }
        }

        rows.append(AutoEditTalkRow(
                title: String(localized: "作り方"),
                value: usesAICut
                    ? String(localized: "中身を見て編集")
                    : String(localized: "かんたん自動")
            ))

        return rows
    }

    /// 作り方を選んだときに「こう作ります」に足す行
    private func trendRows(_ style: TrendStyle, snapshot: ProjectSnapshot) -> [AutoEditTalkRow] {
        // 直しで手直しを守るときは、文字と字幕はいまの作品のまま
        guard protectedBase == nil else { return [] }
        var rows: [AutoEditTalkRow] = []
        let title = trend.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            rows.append(AutoEditTalkRow(title: String(localized: "最初の文字"), value: title))
        }
        if trend.captions {
            switch TrendFinisher.CaptionWork(snapshot) {
            case .make: rows.append(AutoEditTalkRow(title: String(localized: "字幕"), value: String(localized: "話した言葉から作る")))
            case .align: rows.append(AutoEditTalkRow(title: String(localized: "字幕"), value: String(localized: "見た目をそろえる")))
            case .hidden: break
            }
        }
        if !removesMusic {
            let music = EditMusic.hasMusic(snapshot) ? String(localized: "今の曲を使う")
                : settings.wantsMusic == false ? String(localized: "BGM なし") : String(localized: "自動選曲")
            rows.append(AutoEditTalkRow(title: String(localized: "音楽"), value: music))
        }
        // 「BGM なし」でも鳴る音なので、作る前に見えるようにする
        if snapshot.audio.bed != nil || (style.bed != nil && !talk.isFollowUp) {
            rows.append(AutoEditTalkRow(title: String(localized: "泡の音"), value: String(localized: "小さくずっと流す")))
        }
        return rows
    }

    /// 「こだわり設定」: 決めなくても作れるもの
    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VM.Space.xl) {
                lengthSection
                if usesAICut { aiCutSourcePicker }
                if let style = activeTrend {
                    TrendStyleNote(style: style)
                } else {
                    styleSection
                }
                // 作り直しのときの曲は、前に作ったときのものをそのまま使う(選び直すといまの作品の曲が変わるため)
                if redoBase == nil, trendBase == nil, !removesMusic {
                    bgmSection
                }
                abilitiesSection
                if redoBase == nil, trendBase == nil, !usesAICut {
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

    /// クリップ 1 つのときの設定
    @State private var window = VM3Window()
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
        let examples = onlyClipID == nil ? AutoEditOrder.examples(aiCut: usesAICut) : [
            String(localized: "笑顔の場面を中心に、テンポよく"),
            String(localized: "商品の使い心地を話している所を多めに")
        ]
        guard !examples.isEmpty else { return "" }
        return examples[exampleIndex % examples.count]
    }

    /// AI カットで 送る素材: 動画(精度重視)か静止画(安い)
    private var aiCutSourcePicker: some View {
        let snapshot = source
        let videoOK = AICutEditor.canUseVideo(snapshot)
        let video = AICutEditor.estimate(snapshot: snapshot, source: .video)
        let stills = AICutEditor.estimate(snapshot: snapshot, source: .stills)
        return VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("送る素材")
                .font(VM.Font.body.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
            Picker("送る素材", selection: $aiCutSourceRaw) {
                Text("動画(仕上がり重視)").tag(AICutSource.video.rawValue)
                Text("写真(ポイント少なめ)").tag(AICutSource.stills.rawValue)
            }
            .pickerStyle(.segmented)
            Group {
                if aiCutSource == .video {
                    if videoOK {
                        Text(String(localized: "動きと音まで見て決めます。約 \(video.typical)ポイント(多くても \(video.maximum)ポイント)・送る量 約 \(AICutEditor.videoUploadMB(snapshot))MB。Wi-Fi をおすすめします"))
                    } else {
                        Text(String(localized: "動画の代わりに写真を送ります。約\(stills.typical)ポイント（最大\(stills.maximum)ポイント）"))
                    }
                } else {
                    Text(String(localized: "動画から抜き出した写真と字幕で決めます。約 \(stills.typical)ポイント(多くても \(stills.maximum)ポイント)"))
                }
            }
            .font(VM.Font.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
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
                        Image(systemName: userKeeps.isEmpty ? "pin" : "pin.fill")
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
        let keeps = userKeeps
        let seconds = keeps.reduce(0) { $0 + ($1.end - $1.start) }
        if keeps.isEmpty { return String(localized: "選んだ場面は、どちらの作り方でも切りません") }
        if settings.targetDuration > 0, !settings.automaticLength, seconds > settings.targetDuration {
            return String(localized: "合計 \(SponsorCheck.seconds(seconds))。選んだ長さより長いので、できあがりも長くなります")
        }
        return String(localized: "\(keeps.count) か所・合計 \(SponsorCheck.seconds(seconds))")
    }

    /// 長さの下の一言(何を選ぶのか)
    private var lengthCaption: String {
        let target = settings.targetDuration
        if settings.automaticLength {
            return usesAICut ? String(localized: "素材の中身を見て、ちょうどよい長さにします")
                             : String(localized: "素材の長さから決めます(約 \(autoEditSeconds(target)))")
        }
        if target <= 0, usesAICut { return String(localized: "場面はすべて残し、間・言い直し・失敗した所だけを削ります") }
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
                if settings.cutRetakes && !usesAICut { VM3SpeakerPicker() }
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

    /// スイッチの下に一行の説明を付ける
    private func talkCleanupToggle(_ title: LocalizedStringKey, isOn: Binding<Bool>, footer: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
            Text(footer)
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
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
            await interpret(order)
            isReadingOrder = false
            lastReadOrder = order.trimmingCharacters(in: .whitespacesAndNewlines)
            if thenBuild {
                showBuildConfirm = true
            }
        }
    }

    /// 文章を読み取って設定に入れる(読み取った内容は orderSummary)
    @MainActor
    private func interpret(_ order: String, notesLength: Bool = true) async {
        let result = await AutoEditOrder.interpret(
            order, current: settings, keepsLength: lengthPickedByHand, notesLength: notesLength,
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

    // MARK: 会話

    private var checkpoint: Checkpoint {
        Checkpoint(settings: settings, orderSummary: orderSummary, isUnread: isUnread,
                   lengthIsExplicit: lengthIsExplicit, lengthPickedByHand: lengthPickedByHand)
    }

    private func addCheckpoint() {
        checkpoints.append(checkpoint)
    }

    /// index 番目の記録まで戻す(それより後の記録は捨てる)
    private func restoreCheckpoint(_ index: Int) {
        guard checkpoints.indices.contains(index) else { return }
        let point = checkpoints[index]
        settings = point.settings
        orderSummary = point.orderSummary
        isUnread = point.isUnread
        lengthIsExplicit = point.lengthIsExplicit
        lengthPickedByHand = point.lengthPickedByHand
        checkpoints.removeSubrange(index...)
    }

    private func invalidateProposal() {
        guard !isFinishing, let asked, !asked.matches(source) else { return }
        asked.task.cancel()
        self.asked = nil
        guard !analysis.isRunning, !talk.isFollowUp, cutEngine == "astra" else { return }
        isConfirming = false
        returnToMethods()
        talkNotice = String(localized: "素材・字幕またはアカウントが変わりました。作り方をもう一度選んでください。")
    }

    private func cancelTalk() {
        clearProposal()
        methodGeneration = UUID()
        talkTask?.cancel()
        talkTask = nil
        asked?.task.cancel()
        asked = nil
        approvedCutMaximum = 0
        choosingAnswerScenes = false
        selectedAnswerKeeps = []
    }

    private func questionCost(_ snapshot: ProjectSnapshot) -> Int {
        if talk.isFollowUp { return 0 }

        let same = asked?.order == talk.askOrder
            && asked?.matches(snapshot) == true

        return same ? 0 : AutoEditPlanner.cost
    }

    private func cutEstimate(
        _ snapshot: ProjectSnapshot
    ) -> (typical: Int, maximum: Int) {
        let wishes = cutWishes(
            settingsWithKeeps(snapshot),
            snapshot: snapshot
        )

        let known = AICutEditor.estimate(
            snapshot: snapshot,
            source: aiCutSource,
            wishes: wishes
        )

        let conservative = AICutEditor.estimate(
            snapshot: snapshot,
            source: aiCutSource,
            wishes: nil
        )

        return (
            typical: known.typical,
            maximum: max(known.maximum, conservative.maximum)
        )
    }

    private func combinedPrice(_ snapshot: ProjectSnapshot) -> String {
        let estimate = cutEstimate(snapshot)
        let question = questionCost(snapshot)
        let typical = estimate.typical + question
        let maximum = estimate.maximum + question

        return String(localized: "合計 約\(typical)ポイント（最大\(maximum)ポイント）")
    }

    private func methodWarning(_ snapshot: ProjectSnapshot) -> String? {
        guard talk.phase == .choosingMethod else { return nil }

        if snapshot.clips.isEmpty {
            return String(localized: "動画を追加してください。")
        }

        if snapshot.clips.count > AICutEditor.maxClips {
            return AICutError.tooManyClips.errorDescription
                ?? String(localized: "動画の数が多すぎます。")
        }

        if snapshot.clips.contains(where: { ProjectStore.isMissingMedia($0) }) {
            return String(localized: "見つからない動画があるため、「中身を見て編集」を始められません。")
        }

        if !talk.isFollowUp && talk.request.count > 500 {
            return String(localized: "「中身を見て編集」の依頼は 500 文字以内にしてください。")
        }

        return nil
    }

    private func preserveManualChanges(
        from previous: AutoEditSettings,
        to current: AutoEditSettings
    ) {
        guard previous != current else { return }

        manualChanges.append(ManualChange(previous: previous, current: current,
                                          wish: orderText.trimmingCharacters(in: .whitespacesAndNewlines)))

        for index in checkpoints.indices {
            checkpoints[index].settings = checkpoints[index].settings.takingChanges(from: previous, to: current)

            if previous.targetDuration != current.targetDuration
                || previous.automaticLength != current.automaticLength {
                checkpoints[index].lengthIsExplicit = !current.automaticLength
                checkpoints[index].lengthPickedByHand = !current.automaticLength
            }
        }

        highlights = nil
    }

    private func finishSceneSelection() {
        guard choosingAnswerScenes else { return }

        choosingAnswerScenes = false

        guard talk.phase == .asking,
        let question = talk.current,
        question.id == AutoEditTalk.keepID else {
            selectedAnswerKeeps = []
            return
        }

        let picked = AutoEditScenes.merged(selectedAnswerKeeps)
        selectedAnswerKeeps = []

        guard !picked.isEmpty else { return }

        addCheckpoint()

        talk.answers.append(
            AutoEditTalk.Answer(
                question: question,
                text: String(localized: "\(picked.count) か所"),
                effect: .keep(picked)
            )
        )
    }

    private func returnToMethods() {
        undoAdvice()
        clearProposal()
        methodGeneration = UUID()

        talkTask?.cancel()
        talkTask = nil

        if talk.skipMethodSelection(aiAvailable: canUseCutAI) {
            restoreCheckpoint(0)
            leaveTrendBase()
            talk = AutoEditTalk()
            talkNotice = nil
            approvedCutMaximum = 0
            cutEngine = "standard"
            highlights = nil
            return
        }

        if checkpoints.indices.contains(1) {
            restoreCheckpoint(1)
        }

        talk.answers = []
        talk.questions = []
        talk.isSkipped = false
        talk.isThinking = false
        talk.isReading = false
        talk.isChoosingMethod = true

        talkNotice = nil
        approvedCutMaximum = 0
        cutEngine = "standard"
        highlights = nil
    }

    /// おまかせ編集をかけた作品で作り方を選んだとき、作り直す元の作品(どの回もかける前のもの)。
    /// あとから足したクリップがあるとき・元の動画が見つからないときは nil(いまの作品から作る)
    private var trendOriginal: ProjectSnapshot? {
        guard let report = project.autoEditReport, let original = report.firstOriginal,
              TrendFinisher.canRestart(from: original, present: project.clips),
              !original.clips.contains(where: { ProjectStore.isMissingMedia($0) }) else { return nil }
        return TrendFinisher.restart(from: original, present: project.snapshot(), added: report.additions, next: trend.style)
    }

    /// いまの作品から作るときの元: 前の回に足したもの(文字・色・泡の音など)を外したもの。外すものが無ければ nil
    private var presentWithoutAdditions: ProjectSnapshot? {
        guard let report = project.autoEditReport, let added = report.additions else { return nil }
        let present = project.snapshot()
        // 新しい文字を出さないなら、自分で直した文字は残す
        let plain = TrendFinisher.removing(added, from: present, next: trend.style, keepsEditedOpening: hasNoOpeningTitle)
        return plain == present ? nil : plain
    }

    private var hasNoOpeningTitle: Bool { trend.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// 切った場面だけで使う写真ライブラリの動画は、作品を開いたときには読み込んでいない。
    /// 作り方を選んだら読み込んで、切る前の動画から作り直せるようにする
    private func loadFirstVideos() async {
        guard trend.style != nil, !talk.isStarted, let report = project.autoEditReport, let first = report.firstOriginal,
              // 動画を足したあとは、いまの作品から作る。読み込んでも使わないので、待たせない
              TrendFinisher.canRestart(from: first, present: project.clips) else {
            loadingFirst = nil
            return
        }
        let missing = AutoEditReport.videosToLoad(in: first)
        guard !missing.isEmpty else { return }
        let token = UUID()
        loadingFirst = token
        defer { if loadingFirst == token { loadingFirst = nil } }
        guard let fresh = await report.loadingVideos(missing),
              let current = project.autoEditReport, let merged = current.replacingLoadedOriginal(from: fresh) else { return }
        project.autoEditReport = merged
    }

    /// 切る前の動画を待っているか(「おまかせ」を選べば、待たずに進める)
    private var isLoadingFirst: Bool { loadingFirst != nil && trend.style != nil && !talk.isStarted }

    private func enterTrendBase() {
        let first = trendOriginal
        guard let base = first ?? presentWithoutAdditions else { return }
        trendBaseIsFirst = first != nil
        keeps = VM3Keep.rebase(keeps, from: project.snapshot(), to: base)
        trendBase = base
    }

    /// 会話の途中で結果の画面を開いて、場面を戻すなどしたとき。作り直す元の作品を、いまの作品に合わせる
    private func refreshTrendBase() {
        guard let old = trendBase else { return }
        // いまの作品から作ると決めたあとで元の動画が読めても、切る前の作品には替えない(手で直した所が、知らせずに消えるため)
        let fresh = (trendBaseIsFirst ? trendOriginal : nil) ?? presentWithoutAdditions ?? project.snapshot()
        guard fresh != old else { return }
        keeps = VM3Keep.rebase(keeps, from: old, to: fresh)
        for i in talk.answers.indices {
            guard case .keep(let shots) = talk.answers[i].effect else { continue }
            let left = VM3Keep.rebase(shots, from: old, to: fresh)
            talk.answers[i].effect = left.isEmpty ? .none : .keep(left)
        }
        trendBase = fresh
    }

    private func leaveTrendBase() {
        guard let base = trendBase else { return }
        keeps = VM3Keep.rebase(keeps, from: base, to: project.snapshot())
        trendBase = nil
    }

    /// 同じ依頼のまま進み直したときは、その依頼を読んだあとに「こだわり設定」で変えた所を先にする
    /// (依頼の文をもう一度読むので、そのままだと、変えた所が文の内容に戻ってしまう)
    private func keepLaterChanges(for wish: String) {
        let later = manualChanges.filter { $0.wish == wish }
        guard !later.isEmpty else { return }
        let before = settings
        settings = later.reduce(settings) { $0.takingChanges(from: $1.previous, to: $1.current) }
        // スタイルは、選んだ作り方で決まる
        if talk.trend != nil {
            settings.style = before.style
            settings.styleIsExplicit = before.styleIsExplicit
        }
        if settings.automaticLength != before.automaticLength { lengthIsExplicit = !settings.automaticLength }
        // 「おまかせ」の長さは、変えたときの作り方の目安ではなく、いまの作り方の目安にする
        if settings.automaticLength { settings.targetDuration = automaticTarget }
    }

    /// 依頼を受け取って質問を始める
    private func startTalk() {
        guard talk.phase == .request else { return }

        clearProposal()
        let wish = orderText.trimmingCharacters(in: .whitespacesAndNewlines)

        methodGeneration = UUID()
        let generation = methodGeneration

        cutEngine = "standard"
        approvedCutMaximum = 0
        highlights = nil
        talkTask?.cancel()
        talkNotice = nil
        orderSummary = []
        isUnread = false
        checkpoints = []
        addCheckpoint()
        if let style = activeTrend {
            enterTrendBase()
            // 先に作り方の設定を入れて、書いてくれた文(このあとの interpret)で上書きする
            settings = style.applying(to: settings, keeping: manualChanges.map { (previous: $0.previous, current: $0.current) })
            if settings.automaticLength { settings.targetDuration = automaticTarget }
        }
        var next = AutoEditTalk(request: wish)
        next.trend = activeTrend
        next.isStarted = true
        next.isReading = true
        next.isThinking = false
        next.initialRequest = wish
        talk = next

        talkTask = Task { @MainActor in
            if !wish.isEmpty {
                await interpret(wish)
            }

            guard !Task.isCancelled,
            generation == methodGeneration else {
                return
            }

            // 作り方を選んであるときは、「話を中心に」だけを足す(並べ方と雰囲気は作り方で決まっている)
            let inferred = AutoEditTalk.Purpose.inferred(from: wish)
            let purpose = talk.trend == nil || inferred == .speech ? inferred : nil

            if let purpose {
                settings = purpose.applying(to: settings)

                if !orderSummary.contains(purpose.label) {
                    orderSummary.append(purpose.label)
                }
            }
            keepLaterChanges(for: wish)

            isUnread = !wish.isEmpty && orderSummary.isEmpty

            talk.inferredPurpose = purpose
            talk.understood = orderSummary
            talk.isReading = false
            talk.isChoosingMethod = true
            if talk.skipMethodSelection(aiAvailable: canUseCutAI) {
                beginMethod(false)
                talkNotice = talk.understandingText
            }
        }
    }

    private func selectMethod(_ ai: Bool) {
        guard ai else { beginMethod(false); return }
        guard talk.phase == .choosingMethod, !isConfirming, !analysis.isRunning,
        canUseCutAI, methodWarning(source) == nil else { return }
        let account = AccountService.shared
        let owner = account.userID
        let snapshot = source
        let limit = cutEstimate(snapshot).maximum
        let fee = questionCost(snapshot)
        let choice = aiCutSource
        let generation = UUID()
        methodGeneration = generation
        talkNotice = String(localized: "ポイント数を確認しています")
        isConfirming = true
        talkTask = Task { @MainActor in
            await account.refresh()
            guard !Task.isCancelled, methodGeneration == generation else { return }
            isConfirming = false
            guard talk.phase == .choosingMethod else { return }
            guard owner == account.userID, canUseCutAI,
            account.lastError == nil, let balance = account.points else {
                talkNotice = String(localized: "ポイント数を確認できませんでした。ポイントは使っていません。")
                return
            }
            let cost = cutEstimate(source).maximum
            let ask = questionCost(source)
            guard snapshot == source, choice == aiCutSource, cost <= limit, ask <= fee else {
                talkNotice = String(localized: "必要なポイントまたは素材が変わりました。もう一度確認してください。")
                return
            }
            guard EditBudget.allows(balance, question: ask, cut: cost) else {
                talkNotice = String(localized: "今回はポイントを使っていません。「無料で進む」も選べます。")
                return
            }
            beginMethod(true)
        }
    }

    private func beginMethod(_ ai: Bool) {
        guard talk.phase == .choosingMethod,
        !analysis.isRunning,
        !isConfirming else {
            return
        }

        let snapshot = source

        if ai {
            guard canUseCutAI else { return }

            if let warning = methodWarning(snapshot) {
                talkNotice = warning
                return
            }
        }

        clearProposal()
        let owner = String(describing: AccountService.shared.userID)
        methodGeneration = UUID()
        let generation = methodGeneration

        talkTask?.cancel()
        talkNotice = nil

        approvedCutMaximum = ai ? cutEstimate(snapshot).maximum : 0
        cutEngine = ai ? "astra" : "standard"

        talk.isChoosingMethod = false
        talk.isSkipped = false
        talk.isThinking = false
        talk.answers = []

        if talk.isFollowUp {
            talk.questions = []
            return
        }

        let fallback = AutoEditTalk.fixedQuestions(
            footage: sourceTotal,
            vertical: isVerticalProject,
            usesAI: ai,
            automaticTarget: automaticTarget,
            // 作り方を選んであれば、雰囲気と長さはそれで決まる
            knowsPurpose: talk.inferredPurpose != nil || activeTrend != nil,
            knowsLength: lengthIsExplicit || activeTrend != nil,
            knowsKeeps: !keeps.isEmpty
        )

        talk.questions = ai ? [] : fallback
        guard ai else { return }

        talk.isThinking = true

        talkTask = Task { @MainActor in
            let consent = await CloudAIGateway.ensureConsent()

            guard !Task.isCancelled,
            generation == methodGeneration else {
                return
            }

            guard consent else {
                returnToMethods()
                talkNotice = String(localized: "送信をキャンセルしました。ポイントは使っていません。")
                return
            }

            guard usesAICut else {
                returnToMethods()
                return
            }

            guard owner == String(describing: AccountService.shared.userID), snapshot == source else {
                returnToMethods()
                talkNotice = String(localized: "素材またはアカウントが変わりました。送信前にもう一度確認してください。")
                return
            }
            let order = talk.askOrder
            let isAsked = asked?.order == order && asked?.matches(snapshot) == true
            guard !Task.isCancelled,
            generation == methodGeneration,
            usesAICut else {
                return
            }
            if !isAsked {
                let cut = cutEstimate(source).maximum
                guard cut <= approvedCutMaximum,
                EditBudget.allows(AccountService.shared.points,
                    question: questionCost(snapshot), cut: cut) else {
                    returnToMethods()
                    talkNotice = String(localized: "必要なポイントと、今のポイント数を確かめてください。")
                    return
                }
                asked?.task.cancel()
                asked = AskedQuestions(order: order, snapshot: snapshot, owner: owner, task: Task {
                    try await AutoEditTalk.consult(order: order, snapshot: snapshot)
                })
            }
            do {
                guard let result = try await asked?.task.value,
                      !Task.isCancelled, generation == methodGeneration else { return }
                guard usesAICut, asked?.matches(source) == true else {
                    returnToMethods()
                    talkNotice = String(localized: "素材またはアカウントが変わったため、編集の提案を閉じました。")
                    return
                }
                if let plan = result.proposal {
                    proposal = activeTrend == nil ? plan : plan.keepingTrend()
                    proposalText = plan.summary
                    // 探す手がかりになる言葉が無い依頼(「いい感じにまとめて」など)では、声から探すボタンを出さない
                    voiceIsDone = SpokenReader.searchTerms(talk.request).isEmpty
                    talk.appendAIQuestions(Array(result.questions.prefix(1)))
                    // もう許可されていれば、押されるのを待たずに探し始める(読んだ言葉は、作るときにも使い回す)
                    if SpokenReader.isAllowed { findVoices(isAutomatic: true) }
                } else {
                    talk.questions = fallback
                    talk.appendAIQuestions(result.questions)
                    talkNotice = String(localized: "今回は編集の提案を作れなかったため、質問で決めます。")
                }
            } catch {
                guard !Task.isCancelled, generation == methodGeneration else { return }
                asked = nil
                talk.questions = fallback
                talkNotice = String(localized: "編集の提案を受け取れなかったため、質問で決めます。") + " " + Self.aiCutFailureNote(error)
            }
            talk.isThinking = false
        }
    }

    /// 「あとはおまかせ」
    private func skipTalk() {
        if talk.isThinking {
            // 提案を待つのをやめる。あとから届いた提案で、確かめている画面を変えない
            // (頼んだ答えは asked に取ってあるので、作り方を選び直すと、もう一度ポイントを使わずに出せる)
            methodGeneration = UUID()
            talkTask?.cancel()
            talkTask = nil
            talk.isThinking = false
        }
        talk.isSkipped = true
    }

    /// かんたん自動では読み取れない依頼だったとき
    private var unreadNote: String {
        canUseCutAI
            ? String(localized: "この希望を反映するには「中身を見て編集」を選んでください。")
            : String(localized: "この依頼は、かんたん自動では反映できません。長さや雰囲気は選べます。")
    }

    private func choose(_ choice: AutoEditTalk.Choice) {
        guard talk.phase == .asking,
        let question = talk.current,
        question.choices.contains(choice) else {
            return
        }

        talkNotice = nil

        if case .chooseScenes = choice.effect {
            selectedAnswerKeeps = []
            choosingAnswerScenes = true
            player.pause()
            showsKeepPicker = true
            return
        }

        addCheckpoint()
        switch choice.effect {
        case .length(let seconds): setLength(seconds)
        case .automaticLength: setLength(automaticTarget, automatic: true)
        case .purpose(let purpose):
        settings = purpose.applying(to: settings)
        highlights = nil
        case .chooseScenes:
        break
        case .none, .keep, .drop: break
        }
        talk.answers.append(AutoEditTalk.Answer(question: question, text: choice.label, effect: choice.effect))
    }

    /// 選ばずに文で答えた
    private func answerFreely(_ text: String) {
        guard talk.phase == .asking,
        let question = talk.current,
        question.id != AutoEditTalk.purposeID,
        question.id != AutoEditTalk.keepID else {
            return
        }

        if question.id == AutoEditTalk.lengthID {
            if AutoEditOrder.requestsAllFootage(text) {
                talkNotice = nil
                addCheckpoint()
                setLength(0)
                talk.answers.append(
                    AutoEditTalk.Answer(
                        question: question,
                        text: text,
                        effect: .length(0)
                    )
                )
                return
            }
            guard let seconds = AutoEditOrder.parseDuration(text.precomposedStringWithCompatibilityMapping) else {
                talkNotice = String(localized: "長さは「1分30秒」のように書いてください")
                return
            }
            talkNotice = nil
            addCheckpoint()
            setLength(min(max(seconds, 5), 3600))
            talk.answers.append(AutoEditTalk.Answer(question: question, text: text))
            return
        }
        guard usesAICut,
        question.id.hasPrefix("ai") else {
            return
        }

        talkNotice = nil
        addCheckpoint()

        talk.answers.append(
            AutoEditTalk.Answer(
                question: question,
                text: text
            )
        )
    }

    private func goBack() {
        talkNotice = nil
        if talk.phase == .choosingMethod {
            if talk.isFollowUp {
                dismissFollowUp()
                return
            }

            methodGeneration = UUID()
            talkTask?.cancel()
            restoreCheckpoint(0)
            leaveTrendBase()
            cutEngine = "standard"
            talk = AutoEditTalk()
            return
        }

        if talk.phase == .summary || talk.answers.isEmpty {
            returnToMethods()
        } else {
            talk.answers.removeLast()
            restoreCheckpoint(talk.answers.count + 1)
        }
    }

    /// 答え直す(質問が無かったときは、依頼から書き直す)
    private func redoTalk() {
        talkNotice = nil
        if talk.isFollowUp {
            dismissFollowUp()
    } else if talk.questions.isEmpty {
        returnToMethods()
        } else {
            // 答える前まで戻すので、答えたあとに入れた提案の設定も戻す
            undoAdvice()
            talk.isSkipped = false
            talk.answers = []
            // 1 つも答えずに飛ばしていたら、戻すものは無い
            restoreCheckpoint(1)
        }
    }

    /// 直しをやめて、できあがりの画面に戻る
    private func dismissFollowUp() {
        talkTask?.cancel()
        restoreCheckpoint(0)
        protectedBase = nil
        redoBase = nil
        manualChanges = []
        trend = TrendPick()
        orderText = ""
        loadDraft()
        keeps = []
        if project.audio.bgmURL == nil { settings.useBGMBeats = false }
        setLength(automaticTarget, automatic: true)
        talk = AutoEditTalk()
        clearProposal()
        showsReport = true
    }

    /// 文で頼まれた新しい希望を、保存されている依頼と合わせて作り直す。
    private func beginFollowUp(_ wish: AutoEditFollowUp) {
        guard let report = project.autoEditReport, let recipe = report.recipe, var base = report.original.first else { return }
        talkTask?.cancel()
        talkNotice = nil
        orderSummary = []
        highlights = nil
        isUnread = false
        checkpoints = []
        addCheckpoint()
        settings = recipe.settings
        manualChanges = []
        trend = recipe.trendPick
        trendBase = nil
        // もう一度仕上げるので、作り始めの作品に前の回の文字や色が入っていれば外しておく(文字が 2 つ出ないように)
        if trend.style != nil {
            base = TrendFinisher.removing(report.additions, from: base, keepsEditedOpening: hasNoOpeningTitle)
        }
        keeps = AutoEditScenes.merged(recipe.keeps + (recipe.restoredKeeps ?? []))
        cutEngine = report.usedAI ? "astra" : "standard"
        // 案件の約束と曲は、いまのものを使う(変えた曲・外した曲を元に戻さない)
        base.sponsorBrief = project.sponsorBrief
        // 現在の曲、音量、開始位置、フェード、ミュートに関わる音量設定を使用する。
        base = EditMusic.copyTracks(from: project.snapshot(), into: base)

        // 前の「BGMなし」を、現在存在する曲に適用しない。
        settings.wantsMusic = EditMusic.hasMusic(base)
        if base.audio.bgmURL == nil { settings.useBGMBeats = false }
        protectedBase = VM3Keep.enabled ? project.snapshot() : nil
        if let present = protectedBase {
            cutEngine = "standard"
            keeps = VM3Keep.rebase(keeps, from: base, to: present)
            base = present
            settings.planHints = nil
            settings.addTitleCard = false
        }
        redoBase = base
        // 言われたこと以外は変えない(長さも、いまの長さから始める)
        let current = CompositionBuilder.totalDuration(for: project.snapshot())
        let footage = CompositionBuilder.totalDuration(for: base)
        let newLength = AutoEditTalk.followUpLength(
            wish.text,
            current: current,
            footage: footage
        )
        if let newLength {
            settings.targetDuration = newLength
        } else if settings.automaticLength {
            settings.targetDuration = max(5, current.rounded())
        }
        settings.automaticLength = false
        lengthIsExplicit = true
        lengthPickedByHand = true
        var next = AutoEditTalk(request: wish.text)
        next.isFollowUp = true
        next.isStarted = true
        next.previousOrder = recipe.order
        next.initialRequest = recipe.initialOrder ?? recipe.order
        next.isChoosingMethod = true
        approvedCutMaximum = 0
        next.isReading = true
        talk = next
        talkTask = Task { @MainActor in
            await interpret(wish.text, notesLength: newLength == nil)
            guard !Task.isCancelled else { return }
            isUnread = newLength == nil && orderSummary.isEmpty

            talk.understood = orderSummary

            if let newLength {
                let item = newLength == 0
                    ? String(localized: "全部使う")
                    : AutoEditOrder.durationText(newLength)

                if !talk.understood.contains(item) {
                    talk.understood.insert(item, at: 0)
                }
            }
            if let currentBase = redoBase {
                settings = EditMusic.settings(settings, for: currentBase, request: wish.text)
            }
            talk.isReading = false
        }
    }

    // MARK: 処理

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
        let current = settingsWithKeeps(reduced).forClipCut(hasBGM: reduced.audio.bgmURL != nil)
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

    /// 「これで作る」。ポイントはボタンに出してあるので、確かめるのは初めてのときの送り先の同意だけ
    private func build() {
        guard talk.phase == .summary,
        !talk.isReading,
        !analysis.isRunning,
        !isConfirming else {
            return
        }

        guard proposal == nil || activeProposal != nil else {
            returnToMethods()
            talkNotice = String(localized: "編集の提案をもう一度確認してください。")
            return
        }
        if activeProposal != nil, proposedTalk.completeOrderText(clipIDs: source.clips.map(\.id)).count > AutoEditTalk.maxOrderCharacters {
            errorText = String(localized: "希望が長すぎます。編集の提案の文を短くしてください。")
            return
        }
        guard usesAICut else {
            startBuild()
            return
        }
        let snapshot = source
        // 送れない数のときは、先に知らせる
        guard snapshot.clips.count <= AICutEditor.maxClips else {
            errorText = AICutError.tooManyClips.errorDescription
            return
        }
        // 先に上限のポイントを確保するので、足りなければ送る前に知らせる(前は送ってから断られていた)
        let wishes = cutWishes(settingsWithKeeps(snapshot), snapshot: snapshot)
        let maximum = AICutEditor.estimate(
            snapshot: snapshot,
            source: aiCutSource,
            wishes: wishes
        ).maximum

        if approvedCutMaximum > 0 && maximum > approvedCutMaximum {
            approvedCutMaximum = maximum
            let action = talk.isFollowUp ? String(localized: "これで作り直す") : String(localized: "これで作る")
            errorText = String(localized: "設定の変更で使うポイントの上限が変わりました。表示されたポイントを確認して、もう一度「\(action)」を押してください。")
            return
        }

        if let have = AccountService.shared.points, have < maximum {
            GrowthRules.blocked(.cut)
            cutRecovery = .points
            offersStills = false
            aiCutFailure = String(localized: "カットには最大\(maximum)ポイントが必要です。残高は\(have)ポイントで、あと\(maximum - have)ポイント必要です。今回のカット分は引いていません。")
            return
        }
        isConfirming = true
        Task { @MainActor in
            let accepted = await CloudAIGateway.ensureConsent()
            // 確認の間にシートを閉じたときは作らない
            guard isConfirming else { return }
            isConfirming = false
            if accepted { startBuild(aiCut: true) }
        }
    }

    /// aiCut: AI カット(GPT-6.3 Astra)で残す所を決める
    private func startBuild(aiCut: Bool = false) {
        let beforeBuilding = project.snapshot()
        guard !aiCut || canUseCutAI else { return }
        guard !aiCut || proposal == nil || activeProposal != nil else {
            returnToMethods()
            talkNotice = String(localized: "素材またはアカウントが変わりました。編集の提案をもう一度確認してください。")
            return
        }
        if let saved = protectedBase, saved != beforeBuilding {
            errorText = String(localized: "プロジェクトが変更されました。作り直しを開き直してください。")
            return
        }
        stopVoices()
        if redoBase != nil || (onlyClipID == nil && beforeBuilding.autoEditReport != nil) {
            guard let id = recoveryProjectID,
                  ProjectLibrary.shared.saveBeforeRebuild(id: id, snapshot: beforeBuilding) else {
                errorText = String(localized: "控えを保存できなかったため、作り直しを中止しました。空き容量を確認してください。")
                return
            }
        }
        let original = EditMusic.input(source, request: talk.request)
        let chosenSettings = EditMusic.settings(settings, for: original, request: talk.request)
        let recipeKeeps = userKeeps
        // AI の質問に答えたあと、かんたん自動で作るとき
        let ignoresAnswers = !aiCut && hasAnswersOnlyForAI
        let cutSource = aiCutSource
        let requested = settingsWithKeeps(original)
        let keptScenes = requested.planHints?.keeps ?? []
        let wishes = cutWishes(requested, snapshot: original)
        let submittedTalk = aiCut ? proposedTalk : talk.forFreeEditing()
        let archivedOrder = submittedTalk.completeOrderText(
            clipIDs: original.clips.map(\.id)
        )

        let firstOrder: String

        if submittedTalk.isFollowUp {
            firstOrder = beforeBuilding.autoEditReport?.recipe?.initialOrder
                ?? submittedTalk.initialRequest
        } else {
            firstOrder = submittedTalk.request
        }

        let freeWish = submittedTalk.request
        let restored = beforeBuilding.autoEditReport?.recipe?.restoredKeeps
        let previousRestored = submittedTalk.isFollowUp
            ? restored.map { EditKeeps.intersection($0, recipeKeeps) }
            : nil
        let chosen = highlights
        player.pause()
        let speaker = aiCut ? 0 : VM3Retake.speaker
        var cleanup = TalkCleanupOptions(settings: requested)
        cleanup.retakeLevel = VM3Retake.level(VM3Retake.votes(speaker))
        // 話が中心のクリップ(声が 35% 以上)だけ整理する。一言二言しか話していない旅行・家族の動画は触らない
        cleanup.minimumSpeechShare = 0.35
        let buildEnd = cleanup.isEnabled ? 0.8 : 1.0
        let buildStart = aiCut ? 0.42 : 0.08
        // 「流行りの作り方」の仕上げ(字幕・色・音・最初の文字)。手直しを守る作り直しでは、いまの作品に付いているのでしない
        let pick = activeTrend == nil || protectedBase != nil ? TrendPick() : trend
        let makesCaptions = pick.style != nil && pick.captions && TrendFinisher.CaptionWork(original) == .make
        let captionScopes = CaptionScopes(project: recoveryProjectID, hasBrief: project.sponsorBrief != nil)
        let usesTrend = activeTrend != nil
        let idForBuild = UUID()
        buildID = idForBuild
        buildingWithAI = aiCut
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
                }
            }
            var snapshot = original
            // 1) スタイルが「おまかせ」なら素材から決める
            let appliedPattern = activeVideoPattern

            snapshot = VideoPatternRules.prepared(
                snapshot,
                pattern: appliedPattern
            )

            var current = try await Self.resolvedSettings(requested, snapshot: snapshot) { fraction in report(0.04 * fraction) }
            // 色は、スタイルの色味の代わりに、作り方の色を仕上げで付ける
            let colorsClips = current.applyLook
            if usesTrend { current.applyLook = false }
            var pickedSong: String? = nil
            var candidates = chosen
            var aiNotes: [String] = ignoresAnswers ? [Self.aiOnlyAnswersNote] : []
            // 1.5) AI カット: 静止画と字幕の言葉を送り、起承転結で残す所を受け取って planHints(shots だけを使う)に入れる。
            //      失敗したらいつもの自動で作り、一言だけ伝える
            var talkOptions = cleanup
            /// AI が「詰めずに残す」と選んだ間
            var aiPauses: [AutoEditShotHint] = []
            var requests: [AutoEditReport.Request] = []
            var reasons: [AutoEditReport.Reason] = []
            if aiCut {
                // AI に頼んだか(頼む前に止まったなら、カットのポイントは引かれていない)
                var hasAsked = false
                do {
                    let input = try await AICutEditor.collect(snapshot: snapshot, source: cutSource) { fraction in
                        report(0.04 + 0.16 * fraction)
                    }
                    report(0.22)
                    hasAsked = true
                    let cutPlan = try await AICutEditor.request(input, targetSeconds: current.targetDuration,
                                                                wishes: wishes, clipIDs: snapshot.clips.map(\.id))
                    try Task.checkCancellation()
                    report(0.4)
                    if let applied = AICutEditor.hints(from: cutPlan, clips: snapshot.clips, base: current.planHints) {
                        current.planHints = applied.hints
                        current.targetDuration = max(1, applied.seconds)
                        candidates = []
                        // 話の中身が分かる AI が残す所を選んだときは、字幕の言葉だけでの推測では言い直しを切らない。
                        // 端末で読んだ言葉と音の間の両方で確かめた所だけを切る(AI の選ぶ秒は粗く、前の回が残ることがある)
                        if input.mode == "video" || !snapshot.subtitles.isEmpty { talkOptions.retakesByWordsOnly = true }
                        aiPauses = AICutEditor.pauses(from: cutPlan, clips: snapshot.clips)
                        requests = (cutPlan.requests ?? []).map { item in
                            var shown = item
                            shown.request = AutoEditTalk.withoutClipMarks(item.request)
                            return shown
                        }
                        if requests.isEmpty, !wishes.order.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            aiNotes.append(String(localized: "希望どおりに編集できたか、プレビューで確認してください。"))
                        }
                        reasons = (cutPlan.removed ?? []).map {
                            AutoEditReport.Reason(
                                clip: $0.clip,
                                start: $0.start,
                                end: $0.end,
                                text: $0.reason,
                                kind: "ai"
                            )
                        }
                        let summary = AICutEditor.summary(cutPlan)
                        if !summary.isEmpty { aiNotes.append(summary) }
                    } else {
                        cutRecovery = .none
                        offersStills = false
                        aiCutFailure = String(localized: "使える場面が見つかりませんでした。ポイントが引かれた可能性があります。作り直す前に残高を確認してください。")
                        return
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    cutRecovery = CloudAIGateway.recovery(for: error)
                    // 動画を送れなかったら、ここで止めて聞く(前は、動画を選んでいても黙って写真で作り、ポイントも引いていた)
                    offersStills = !hasAsked && cutSource == .video && AICutEditor.mayWorkWithStills(error)
                    if hasAsked {
                        aiCutFailure = Self.aiCutFailureNote(error)
                    } else {
                        var lines = [error.localizedDescription, String(localized: "AI に頼む前に止めたので、カットのポイントは使っていません。")]
                        if offersStills {
                            let cost = AICutEditor.estimate(snapshot: snapshot, source: .stills, wishes: wishes)
                            lines.append(String(localized: "動画の代わりに写真を送って作ることもできます(約\(cost.typical)ポイント、最大\(cost.maximum)ポイント)。動きと音は AI に伝わりません。"))
                        }
                        aiCutFailure = lines.joined(separator: "\n")
                    }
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
                    if let picked = try await AutoEditMusicPicker.pick(settings: current, length: length) {
                        snapshot.audio.bgmURL = picked.url
                        snapshot.audio.bgmName = picked.name
                        snapshot.audio.bgmSourceStart = 0
                        pickedSong = picked.url.lastPathComponent
                        // 前の曲の拍のマーカーは、新しい曲には合わないので消す
                        snapshot.markers.removeAll { $0.fromBGM }
                        current.useBGMBeats = appliedPattern == nil
                            ? true
                            : chosenSettings.useBGMBeats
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
            // 話した言葉を端末の中で文字にして、言い直し・言いよどみを探す係(どこにも送らず、ポイントも使わない)
            let reader = SpokenReader(originals: original.clips, captions: original.subtitles,
                                      options: SpokenTidy.Options(retakes: talkOptions.cutRetakes,
                                                                  fillers: talkOptions.cutNonSpeech && talkOptions.cutFillers,
                                                                  level: talkOptions.retakeLevel)) { title in
                guard buildID == idForBuild else { return }
                analysis.progress?.title = title ?? String(localized: "おまかせ編集で作成中")
            }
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
            let result = try await AutoEditor.build(snapshot: buildSnapshot,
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
                    let spoken = try await reader.dropsForCleanup(in: result.clips, share: talkOptions.minimumSpeechShare) { fraction in
                        report(0.8 + 0.1 * fraction)
                    }
                    plan = try await TalkCleanup.plan(snapshot: result, subtitles: result.subtitles, options: talkOptions,
                                                      spoken: spoken) { fraction in
                        report(0.9 + 0.1 * fraction)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    plan = TalkCleanupPlan()
                }
                if Task.isCancelled { return }
                let safe = AutoEditScenes.outputRanges(of: untouched, originals: original.clips, in: result)
                plan.protect(safe)
                func isFree(_ item: (start: Double, end: Double)) -> Bool {
                    !safe.contains { $0.start < item.end && $0.end > item.start }
                }
                if talkOptions.cutRetakes {
                    // 詰めたあとの並びで聞き直して、続けて聞こえてしまう言い直しの前の回を外す
                    let again = try await reader.retakes(in: result, cuts: plan.cuts.map { (start: $0.start, end: $0.end) })
                    plan.add(again.filter(isFree), reason: .retake)
                }
                // 前の回に「外す」を選んだ所
                plan.add(AutoEditScenes.outputRanges(of: unwanted, originals: original.clips, in: result).filter(isFree), reason: .chosen)
                // 整理で、頼んだ長さから大きく縮まないようにする
                if current.targetDuration > 0 {
                    plan.limit(to: CompositionBuilder.timelineLayout(for: result).last?.end ?? 0)
                }
            }
            // 残す話を決めるときに外した、言い直し・言いよどみ(お知らせの数と、カットした場面の理由に入れる)
            let dropped = AutoEditReport.droppedTalk(reader.planned, originals: original.clips, built: result.clips)
            plan.count(dropped)
            // 作品のコピーにすべての変更を適用する。
            // 失敗、中止、解析中の別編集では現在の作品を置き換えない。
            guard !Task.isCancelled,
            project.snapshot() == beforeBuilding,
            !result.clips.isEmpty else {
                if !Task.isCancelled {
                    errorText = String(localized: "作成中にプロジェクトが変更されたため、元のプロジェクトを残しました。")
                }
                return
            }

            let completed = EditorProject()
            completed.restore(result)
            TalkCleanup.mark(dropped, built: result, on: completed)

            if !plan.isEmpty {
                TalkCleanup.apply(plan, to: completed)
            }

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
            let mergedCopy = EditMusic.hasMusic(original)
                ? EditMusic.copyTracks(from: original, into: builtCopy)
                : builtCopy
            var completedSnapshot = VideoPatternRules.finished(
                mergedCopy,
                pattern: appliedPattern,
                settings: chosenSettings
            )
            let preferences = appliedPattern.map { PatternChoice.read($0.id).accepted }
            preferences?.applyPreferredVolume(to: &completedSnapshot, settings: chosenSettings)
            if let saved = protectedBase {
                completedSnapshot.subtitleStyle = saved.subtitleStyle
                guard VM3Keep.valid(saved, completedSnapshot) else {
                    errorText = String(localized: "手直しを保護できないため、元のプロジェクトを残しました。")
                    return
                }
            }
            // 「流行りの作り方」の仕上げ。字幕は、切り終わった動画の言葉から作る(作れなくても動画は出す)
            var captionTrouble: TrendFinisher.CaptionTrouble? = nil
            if makesCaptions {
                let captions = try await TrendFinisher.captions(for: completedSnapshot, reader: reader, scopes: captionScopes, started: {
                    if buildID == idForBuild { analysis.progress?.title = String(localized: "字幕を作っています") }
                }, progress: { fraction in
                    reportAll(0.88 + 0.12 * fraction)
                })
                completedSnapshot.subtitles = captions.cues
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
            let completedDuration = CompositionBuilder.totalDuration(
                for: completedSnapshot
            )

            guard !completedSnapshot.clips.isEmpty,
            completedDuration.isFinite,
            completedDuration > 0.05 else {
                errorText = String(localized: "残せる場面がなかったため、元のプロジェクトを残しました。")
                return
            }
            // 素材が頼んだ長さに足りないときは、そう伝える(黙って短い動画になると、長さを無視したように見える)
            var notes: [String] = aiNotes
            if let style = pick.style { notes.insert(String(localized: "「\(style.name)」の作り方で仕上げました"), at: 0) }
            let finalLength = completedDuration
            if protectedBase != nil, VM3Keep.missed(target: requested.targetDuration, actual: finalLength, automatic: requested.automaticLength) {
                let seconds = Int(finalLength.rounded(.up))
                notes.append(String(localized: "手直しを守った結果、仕上がりは約\(seconds)秒です。もっと短くするには「手直しを守る」をオフにしてください。"))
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
            if let captionTrouble { notes.append(captionTrouble.text) }
            if let musicNote { notes.append(musicNote) }
            if missedBeats { notes.append(Self.missedBeatsNote) }
            if let preferences {
                let matched = preferences.matchingResult(completedSnapshot, settings: chosenSettings, seconds: finalLength)
                if let line = PatternChoice.appliedNote(matched, music: EditMusic.hasMusic(completedSnapshot)) {
                    notes.append(line)
                }
            }

            if !aiCut {
                requests = AutoEditFreeVerification.evaluate(
                    original: original,
                    output: completedSnapshot,
                    settings: requested,
                    keeps: keptScenes,
                    wish: freeWish,
                    wasUnread: isUnread,
                    ignoredAIAnswers: ignoresAnswers
                )
            } else {
                // AI の自己申告とは別に、完成したタイムライン上でも保護区間を照合する。
                requests += keptScenes.map {
                    AutoEditFreeVerification.keepResult(hint: $0, original: original, output: completedSnapshot)
                }
            }
            // 何をカットしたかの記録(結果の画面と、あとから「戻す」ため)
            reasons += AutoEditReport.reasons(for: dropped)
            reasons += AutoEditReport.reasons(for: plan, built: result, originals: original.clips)
            reasons += removedUnasked.map(\.reason)
            var made = chosenSettings
            made.useBGMBeats = current.useBGMBeats
            let patternOriginal = VideoPatternRules.prepared(
                original,
                pattern: appliedPattern
            )

            var edit = AutoEditReport(original: patternOriginal,
                                      reasons: reasons,
                                      requests: requests, notes: notes, usedAI: aiCut,
                                      recipe: AutoEditReport.Recipe(
                                          settings: made,
                                          order: archivedOrder,
                                          keeps: AutoEditScenes.merged(recipeKeeps),
                                          initialOrder: firstOrder,
                                          restoredKeeps: previousRestored
                                      ))
                                  edit.recipe?.retakeSpeaker = speaker
                                  if usesTrend { edit.recipe?.trendPick = trend }
                                  edit.additions = AutoEditReport.Additions.merged(added, beforeBuilding.autoEditReport?.additions,
                                                                                   in: completedSnapshot)
                                  edit.inheritFirst(from: beforeBuilding.autoEditReport)
                                  edit.doubts = doubts.isEmpty ? nil : doubts
                                  edit.fillReasons(current: completedSnapshot.clips)
                                  VideoPatternRules.stamp(&edit, pattern: appliedPattern,
                                                          previousID: original.autoEditReport?.recipe?.patternID ?? project.autoEditReport?.recipe?.patternID,
                                                          result: completedSnapshot)

                                  edit.recipe?.manualBaseline = VM4Baseline.capture(completedSnapshot, carrying: protectedBase)
                                  var finalSnapshot = completedSnapshot
                                  finalSnapshot.autoEditReport = edit

                                  guard !Task.isCancelled,
                                  project.snapshot() == beforeBuilding else {
                                      if !Task.isCancelled {
                                          errorText = String(localized: "作成中にプロジェクトが変更されたため、元のプロジェクトを残しました。")
                                      }
                                      return
                                  }

                                  // 一度だけ記録する。作り直し前の手動編集と編集記録をまとめて戻せる。
                                  history.record(project)
                                  isFinishing = true
                                  project.restore(finalSnapshot)
                                  if let id = recoveryProjectID {
                                      CorrectionMeter.begin(id, finalSnapshot, retry: redoBase != nil)
                                  }

                                  if appliedPattern != nil {
                                      Analytics.shared.track(
                                          "style_apply",
                                          ["mode": aiCut ? "ai" : "free"]
                                      )
                                  }
                                  player.seek(to: 0)
                                  dismiss()
            meter.completed = true
            onApplied(notes.isEmpty ? nil : notes.joined(separator: "\n"))
        } onError: { error in
            let action = talk.isFollowUp ? String(localized: "これで作り直す") : String(localized: "これで作る")
            let guidance = String(localized: "もう一度「\(action)」を押してください。続くときは、長さを変えるかクリップを減らしてお試しください。")
            errorText = guidance + "\n\n" + error.localizedDescription
        }
    }

    /// ビートに合わせると選んであるのに、曲のビートを読み取れなかったときの一言
    static var missedBeatsNote: String {
        String(localized: "曲のビートを読み取れなかったので、カットはビートに合わせていません")
    }

    /// AI に送れなかったときの一言
    private static func aiCutFailureNote(_ error: Error) -> String {
        if let script = error as? ScriptWriterError {
            switch script {
            case .insufficientPoints:
                return String(localized: "ポイントが足りません。残高を確認してください。")
            case .sessionExpired:
                return String(localized: "ログインの期限が切れました。もう一度サインインしてください。")
            default:
                break
            }
        }
        return error.localizedDescription + "\n" + String(localized: "ポイントが使われたか確認できませんでした。もう一度作る前に、ポイント数を確かめてください。")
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
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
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
        .preferredColorScheme(.dark)
    }
}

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
            .opacity(isSelected ? 1 : 0.8)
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
            .opacity(isSelected ? 1 : 0.8)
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
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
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
        .preferredColorScheme(.dark)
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
