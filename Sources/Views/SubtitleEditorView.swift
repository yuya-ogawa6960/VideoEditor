import SwiftUI
import Observation
import UniformTypeIdentifiers
import NaturalLanguage
import UIKit

// MARK: - ヘルパー

/// 秒 → "m:ss.s"
func subtitleTimeString(_ seconds: Double) -> String {
    let s = max(0, seconds.isFinite ? seconds : 0)
    let tenths = Int((s * 10).rounded())
    let minutes = tenths / 600
    let secs = (tenths % 600) / 10
    let frac = tenths % 10
    return String(format: "%d:%02d.%d", minutes, secs, frac)
}

/// SwiftUI の Color → "#RRGGBB"(0...1 に丸めてから変換)
fileprivate func subtitleHexString(from color: Color) -> String {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
    func component(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", component(r), component(g), component(b))
}

// MARK: - デザインの見本

/// 「デザイン」の見本タイル。1 枚で描き方(テンプレート)と色・大きさ・背景・フォントをまとめて決める。
/// 位置と表示(原文 / 訳文)は触らない
fileprivate enum CaptionLook: String, CaseIterable, Identifiable {
    case bold, puffy, karaoke, pop, marker, typewriter, box, yellow, simple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bold: return String(localized: "太縁")
        case .puffy: return String(localized: "ぷっくり")
        case .karaoke: return String(localized: "カラオケ")
        case .pop: return String(localized: "ポップ")
        case .marker: return String(localized: "マーカー")
        case .typewriter: return String(localized: "タイプ")
        case .box: return String(localized: "ボックス")
        case .yellow: return String(localized: "イエロー")
        case .simple: return String(localized: "シンプル")
        }
    }

    var template: CaptionTemplate {
        switch self {
        case .bold: return .outlineBig
        case .puffy: return .glow
        case .karaoke: return .karaoke
        case .pop: return .boxPop
        case .marker: return .pillHighlight
        case .typewriter: return .typewriter
        case .box, .yellow, .simple: return .plain
        }
    }

    var color: SubtitleColor {
        self == .yellow ? .yellow : .white
    }

    var sizeRatio: CGFloat {
        switch self {
        case .bold, .puffy: return SubtitleStyle.starter.sizeRatio
        case .karaoke, .pop, .marker, .yellow: return 0.06
        case .typewriter: return 0.055
        case .box: return 0.05
        case .simple: return 0.045
        }
    }

    var hasBackground: Bool { self == .box }

    /// シンプルだけ標準の細い書体、ぷっくりは丸い書体。ほかは太字
    var fontName: String? {
        switch self {
        case .simple: return nil
        case .puffy: return PuffyCaption.fontName
        default: return SubtitleStyle.starter.fontName
        }
    }

    func apply(to style: inout SubtitleStyle) {
        // ぷっくりの色は、強調色が最初の黄色のままのときだけ入れる。ほかの見本へ移ったら黄色に戻す
        let firstTone = PuffyCaption.tones[0].hex
        if self == .puffy {
            style.highlightColorHex = PuffyCaption.toneHex(for: style)
        } else if style.template == .glow, style.highlightColorHex.uppercased() == firstTone {
            style.highlightColorHex = SubtitleStyle().highlightColorHex
        }
        style.template = template
        style.color = color
        style.sizeRatio = sizeRatio
        style.hasBackground = hasBackground
        style.fontName = fontName
    }

    /// 今のスタイルがこの見本と同じか(フォントを自分で変えていても同じとみなす)
    func matches(_ style: SubtitleStyle) -> Bool {
        style.template == template
            && style.color == color
            && style.hasBackground == hasBackground
            && abs(style.sizeRatio - sizeRatio) < 0.0005
    }
}

// MARK: - 字幕エディタ

/// 開いたときに開いて見せる場所(編集画面の「キャプションを翻訳」などから渡す)
enum SubtitleEditorSection {
    case automatic
    case translate
    /// 「字幕一覧」から開いたとき。編集方法は前回選んだものを使う。
    case list
}

struct SubtitleEditorView: View {
    @Environment(\.captionScopes) private var captionScopes
    @Bindable var project: EditorProject
    let player: PlayerController
    /// 選択中のクリップ(クリップのメニューの「キャプションを作成」から開いたとき)。そのクリップだけ字幕を作れる
    var focusClipID: UUID? = nil
    /// 開いたときに開いて見せる場所(nil なら一覧)
    var initialSection: SubtitleEditorSection? = nil

    @Environment(\.dismiss) private var dismiss

    /// 一覧の上の操作列で開くツール
    private enum CaptionTool: Hashable {
        case autoCaption, translate, file
    }

    /// 今あるキャプションを置き換えるか追加するかを聞いてから始める操作
    private enum ReplaceTarget {
        case transcription
        case cloudJob(CloudJobManifest)
    }

    /// Whisper のモデルのダウンロードの確認で待っている文字起こし(置き換えるか)
    private struct WhisperDownloadRequest {
        let replace: Bool
    }

    /// 「元に戻す」で、続けて行う同じ操作を 1 手にまとめる単位
    private enum CueUndoGroup: Equatable {
        /// 一覧でそのまま直す行への入力(その字幕)。1 文字ごとではなく、打ち始めに 1 回だけ取っておく
        case typing(UUID)
        /// タイミングの一括ずらし(0.1 秒ずつ押した分をまとめる)
        case shift
    }

    /// 一覧でそのまま直す行の入力欄(どの字幕の、本文か訳文か)
    private struct InlineCueField: Hashable {
        let cueID: UUID
        let isTranslation: Bool
    }

    /// 端末の翻訳を始めたときのキャプションと、訳す対象(nil なら全部)
    private struct DeviceTranslationUndoBase {
        let cues: [SubtitleCue]
        let targets: Set<UUID>?
    }

    /// アラートに付ける追加のボタン
    private enum AlertAction {
        /// システム設定(音声認識の許可)
        case systemSettings
        /// 「文字起こしとAI仕上げ」(API キー・方式)
        case aiSettings
        /// 「アカウントとポイント」(ログイン・ポイント不足)
        case account, earnPoints
        /// 原文と訳文を 2 段で出す
        case showBoth

        var title: String {
            switch self {
            case .systemSettings: return String(localized: "設定を開く")
            case .aiSettings: return String(localized: "文字起こしとAI仕上げ")
            case .account: return String(localized: "サインインする")
            case .earnPoints: return String(localized: "ポイントを増やす")
            case .showBoth: return String(localized: "両方で表示")
            }
        }
    }

    /// 操作列の行の id(「翻訳」から開いたときにここへスクロールする)
    private static let toolRowID = "captionTools"
    /// 一覧の見出しの id(「一覧で直す」から開いたときにここへスクロールする)
    private static let listHeaderID = "captionList"

    @State private var transcriber = TranscriptionService()
    /// 話している言語(訳を付けるかも含む)
    @State private var captionChoice: CaptionLanguage = .japanese
    /// 字幕を作る範囲(全体 / 選んだクリップだけ)
    @State private var captionScope: CaptionScope = .all
    /// 「全体」のときに選んでいた言語(「選んだクリップだけ」から戻ったときに戻す)
    @State private var wholeCaptionChoice: CaptionLanguage = .japanese
    /// 前回選んだ 置き換える / 後ろに追加(作り直す・取り込む前の確認で選んだほうを覚える)
    @State private var replaceExisting: Bool = true
    /// 作り直す・取り込む前の「置き換えますか?」で待っている操作
    @State private var pendingReplaceTarget: ReplaceTarget?
    /// 「破棄」の確認で破棄しようとしている前回の結果
    @State private var pendingDiscardJob: CloudJobManifest?
    /// Whisper のモデルのダウンロードの確認で待っている文字起こし(nil なら確認を出していない)
    @State private var pendingWhisperDownload: WhisperDownloadRequest?
    @State private var transcriptionTask: Task<Void, Never>?
    /// 前回(アプリが終了するなどして)取り込めなかったクラウド文字起こし(CloudBackgroundUploader.pendingJobs)
    @State private var pendingCloudJobs: [CloudJobManifest] = []

    @State private var translationRequest: TranslationRequest?
    /// AI 翻訳(SubtitlePolisher.translate)の実行中タスク
    @State private var aiTranslationTask: Task<Void, Never>?
    /// AI 翻訳の前に見せるポイントの目安(ポイントで使うときだけ。nil なら確認を出していない)
    @State private var aiTranslationEstimate: Int?
    /// AI 翻訳で訳すキャプション(「訳文の無い分だけ」を選んだとき。nil なら全部)
    @State private var aiTranslationTargetIDs: Set<UUID>?
    /// 訳文があるときの「訳文の無い分だけ訳す / すべて訳し直す」の確認を出している
    @State private var isRetranslateChoicePresented: Bool = false
    /// 「＋訳」で訳が付かなかった分を端末の翻訳で付けている(終わったら原文と訳文の 2 行で出す)
    @State private var translatingUntranslatedCaptions: Bool = false
    /// 字幕を作ったあとに端末の翻訳で付ける訳の、残り(日本語と英語の字幕が混ざっているときは、訳す向きごとに 1 つずつ)
    @State private var captionTranslationQueue: [TranslationRequest] = []
    /// そのうち訳を付けられた数と、できなかった理由(最初の 1 つ)
    @State private var captionTranslationCount = 0
    @State private var captionTranslationError: String?
    /// 訳を付けるはずの字幕
    @State private var captionTranslationTargets: Set<UUID> = []
    /// 「選んだクリップだけ」で作り直す前の確認(その範囲にあるキャプションの数。nil なら確認を出していない)
    @State private var pendingClipReplaceCount: Int?
    /// 前回「全体」で作ったときの話している言語(CaptionLanguage の rawValue。開いたときの初期値に使う)
    @AppStorage("captionEditor.lastCaptionLanguage") private var lastCaptionLanguage: String = ""

    @State private var editingCueID: UUID?
    /// 「字幕の抜けを探す」の進み具合と結果
    @State private var missedSpeech = MissedSpeechSearch()
    /// 一覧の「分ける」で分けるキャプション(CaptionSplitSheet)
    @State private var splitRequest: CaptionSplitRequest?
    /// この画面の「元に戻す」用。この画面でキャプションを変える操作(文の直し・翻訳・作り直し・読み込み・一括ずらし・
    /// 分ける / つなげる / 削除 / 問題なし など)をする前のキャプション(新しいものが最後)。
    /// 編集画面の「元に戻す」は字幕の画面を開く前まで全部戻してしまうので、1 手ずつ戻せるようにここで持つ
    @State private var cueUndoStack: [[SubtitleCue]] = []
    /// 続けて行う同じ操作を 1 手にまとめるための印(いま続いている操作。ほかの操作をするか「元に戻す」で nil に戻る)
    @State private var cueUndoGroup: CueUndoGroup?
    /// 一覧でそのまま直す行の、いま入力している欄(欄を移った・離れたら、次に打つ分は別の 1 手にする)
    @FocusState private var focusedInlineField: InlineCueField?
    @State private var inlineLineEdit: VM2LineMemory.InlineEdit?
    @AppStorage(VM2LineMemory.enabled) private var remembersLineBreaks = false
    /// 端末の翻訳を始めたときのキャプション。訳文を書き込むのは TranslationSupport.swift なので、
    /// 終わったときにここから「訳文を入れる直前のキャプション」を作って「元に戻す」に積む
    @State private var deviceTranslationUndoBase: DeviceTranslationUndoBase?
    /// 字幕 1 件の編集を開いたときの文(閉じたときに、ほかの字幕の同じ言葉も直すか聞くため)
    @State private var editStartText: String?
    @State private var termReplacement: CaptionTermReplacement?

    @State private var alertTitle: String = ""
    @State private var alertMessage: String?
    /// アラートの追加ボタン(設定・アカウント・両方で表示)
    @State private var alertAction: AlertAction?
    /// アラートから「文字起こしとAI仕上げ」を開く
    @State private var showsAISettings: Bool = false
    /// アラートから「アカウントとポイント」を開く
    @State private var showsAccountSheet: Bool = false

    /// 文字起こし・翻訳の途中に「閉じる」を押したときの確認
    @State private var isCloseConfirmationPresented: Bool = false
    /// 操作列で開いているツール(自動作成 / 翻訳 / ファイル)
    @State private var expandedTool: CaptionTool?
    /// 「デザイン」の「細かく調整」を開いているか
    @State private var showsStyle: Bool = false
    /// 翻訳を AI で行う(オンなら SubtitlePolisher.translate、オフなら端末の翻訳)
    @State private var useAITranslation: Bool = false
    /// Google Fonts を探す画面
    @State private var showsFontBrowser: Bool = false
    /// 開いたときの準備(選んだクリップの既定・翻訳へのスクロール)を 1 回だけ行う
    @State private var didPrepareOnAppear: Bool = false

    // 字幕ファイル(SRT)の書き出し・読み込み
    @State private var exportUseTranslation: Bool = false
    @State private var exportBilingual: Bool = false
    @State private var isImporterPresented: Bool = false
    @State private var pendingImportedCues: [SubtitleCue] = []
    @State private var isImportChoicePresented: Bool = false

    // 字幕一覧の一括操作
    @State private var isDeleteAllPresented: Bool = false
    @State private var showsShiftTool: Bool = false
    /// 初回は本文をタップして編集。一覧メニューで切り替えた人の選択は次回も残す。
    @AppStorage("captionEditor.inlineEditing") private var inlineEditing = true
    /// 一覧を要確認の行だけにする
    @State private var showsIssuesOnly: Bool = false
    /// 「要確認だけ表示」にしたときの要確認の行(直して印が消えても、閉じるまでは行を残す)
    @State private var issuesOnlyIDs: Set<UUID> = []
    @State private var appliedShift: Double = 0

    private var isTranscribing: Bool {
        transcriptionTask != nil || transcriber.isRunning
    }

    /// キャンセルを押してから、実際に止まるまでの間
    @State private var isCancellingTranscription = false
    /// 字幕の自動作成が終わったときに少しのあいだ出す完了の表示(作った字幕の件数)
    @State private var captionDoneCount: Int?
    @State private var captionDoneIsPartial = false
    @State private var captionDoneID = UUID()
    /// そのとき取り除いた、続く同じ文・音声のない所の定型文の数(0 なら出さない)
    @State private var captionDoneRemoved = 0
    /// そのとき AI 仕上げが最後までできなかった理由(ポイント不足・通信エラーなど。nil なら出さない)
    @State private var captionDonePolishFailure: String?
    @State private var captionDoneRecovery: CloudAIRecovery = .none
    /// いちばん軽い Whisper(base)で日本語のキャプションを作ったあと、精度の高いモデルで作り直す案内を出す
    @State private var suggestsBetterModel = false
    /// 再生位置にある字幕(一覧で色を付ける行)。この画面の body で再生時刻を読むと、再生中は 1 コマごとに
    /// 画面全体を作り直すので、時刻は小さな View(SubtitleCurrentCueTracker)で読んで、行が変わったときだけここへ入れる
    @State private var highlightedCueID: UUID?

    private var isTranslating: Bool {
        translationRequest != nil || aiTranslationTask != nil
    }

    private var isAITranslating: Bool {
        aiTranslationTask != nil
    }

    private var currentCueID: UUID? {
        let t = player.currentTime
        return project.subtitles.first(where: { t >= $0.start && t < $0.end })?.id
    }

    var body: some View {
        NavigationStack {
            editorContent
            // 再生位置の字幕を見張る(見えない小さな View。再生時刻で描き直すのはこの View だけ)
            .background(SubtitleCurrentCueTracker(project: project, player: player, cueID: $highlightedCueID))
            .navigationTitle("字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { requestClose() }
                }
                // この画面でキャプションを変えた操作(文の直し・翻訳・作り直し・読み込み・削除など)を 1 手ずつ戻す
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        undoCueChange()
                    } label: {
                        Label("元に戻す", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(cueUndoStack.isEmpty || isTranscribing || isTranslating)
                }
            }
            // 文字起こし・翻訳の途中はスワイプで閉じられないようにする(閉じると止まるため)
            .interactiveDismissDisabled(isTranscribing || isTranslating)
            .confirmationDialog(isTranscribing ? String(localized: "文字起こしを止めて閉じますか?") : String(localized: "翻訳を止めて閉じますか?"),
                                isPresented: $isCloseConfirmationPresented,
                                titleVisibility: .visible) {
                Button("止めて閉じる", role: .destructive) {
                    cancelTranscription()
                    cancelAITranslation()
                    translationRequest = nil
                    dismiss()
                }
                Button("続ける", role: .cancel) { }
            } message: {
                Text(isTranscribing
                     ? String(localized: "閉じると、いま作っている字幕は破棄されます。")
                     : String(localized: "閉じると、翻訳は途中で止まります。"))
            }
            // 作り直す・取り込む前に、今あるキャプションをどうするか聞く(選んだほうを次回の既定にする)
            .confirmationDialog("\(project.subtitles.count) 件の字幕を置き換えますか?",
                                isPresented: Binding(get: { pendingReplaceTarget != nil },
                                                     set: { if !$0 { pendingReplaceTarget = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingReplaceTarget) { target in
                Button("置き換える", role: .destructive) {
                    runReplaceTarget(target, replace: true)
                }
                Button("追加する") {
                    runReplaceTarget(target, replace: false)
                }
                Button("キャンセル", role: .cancel) { }
            }
            // 前回の結果(有料のこともある)は、確認してから破棄する
            .confirmationDialog("前回の結果を破棄しますか?",
                                isPresented: Binding(get: { pendingDiscardJob != nil },
                                                     set: { if !$0 { pendingDiscardJob = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingDiscardJob) { job in
                Button("破棄", role: .destructive) {
                    discardPendingCloudJob(job)
                }
                Button("キャンセル", role: .cancel) { }
            } message: { _ in
                Text("破棄した結果は戻せません。")
            }
            // ポイントで使うときは、使うポイントの目安を見せてから AI 翻訳を始める
            .confirmationDialog("AI翻訳を始めますか?",
                                isPresented: Binding(get: { aiTranslationEstimate != nil },
                                                     set: { if !$0 { aiTranslationEstimate = nil } }),
                                titleVisibility: .visible,
                                presenting: aiTranslationEstimate) { points in
                if PointEstimate(points).shortfall > 0 {
                    Button("ポイントを増やす") { showsAccountSheet = true }
                }
                Button("翻訳する") {
                    startAITranslation()
                }
                Button("キャンセル", role: .cancel) { }
            } message: { points in
                // この確認はクラウド(OpenAI)のときだけ出る
                Text(PointEstimate(points).message + "\n" + String(localized: "字幕の文章をOpenAIに送ります。"))
            }
            // Whisper のモデルがまだ無いときは、サイズを見せてからダウンロードする(Apple の音声認識に切り替えてもよい)
            .confirmationDialog(whisperDownloadTitle,
                                isPresented: Binding(get: { pendingWhisperDownload != nil },
                                                     set: { if !$0 { pendingWhisperDownload = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingWhisperDownload) { request in
                Button("ダウンロード") {
                    startTranscription(replace: request.replace, confirmedDownload: true)
                }
                Button("Apple 音声認識に切り替えて作る") {
                    AppSettings.shared.transcriptionEngine = .apple
                    startTranscription(replace: request.replace)
                }
                Button("キャンセル", role: .cancel) { }
            } message: { _ in
                Text("Whisperで音声を認識するためのデータです。モデルごとに初回のダウンロードが必要です。ダウンロードにポイントは使いません。Wi-Fiをおすすめします。Apple 音声認識に切り替えると、次回もその設定を使います。")
            }
            .navigationDestination(item: $editingCueID) { cueID in
                SubtitleCueEditView(project: project, player: player, cueID: cueID)
            }
            // 一覧の「分ける」: 分けたい所をタップして選ぶ
            .sheet(item: $splitRequest) { request in
                if let cue = project.subtitles.first(where: { $0.id == request.id }) {
                    CaptionSplitSheet(cue: cue, playheadTime: player.currentTime) { offset, time in
                        applySplit(cueID: request.id, offset: offset, time: time)
                    }
                }
            }
            // アラートの「文字起こしとAI仕上げ」(AccountService.swift の CloudAIGateway.recovery が .apiKey のとき)
            .navigationDestination(isPresented: $showsAISettings) {
                TranscriptionSettingsView()
            }
            // アラートの「アカウントとポイント」(ログイン・ポイント不足のとき。AccountPointsView.swift)
            .sheet(isPresented: $showsAccountSheet) {
                AccountPointsSheet()
            }
            // 「フォントを追加」(詳細設定)。入れたフォントをそのまま選ぶ
            .sheet(isPresented: $showsFontBrowser) {
                GoogleFontsBrowser { name in
                    project.subtitleStyle.fontName = name
                }
            }
            .onChange(of: editingCueID) { oldID, newID in
                if let newID {
                    editStartText = project.subtitles.first(where: { $0.id == newID })?.text
                    return
                }
                // 編集から戻った: 「再生位置に追加」で入れて何も書かなかったものは消す
                if let oldID, let cue = project.subtitles.first(where: { $0.id == oldID }),
                   cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   (cue.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    project.removeSubtitle(id: oldID)
                    editStartText = nil
                    dropUnchangedCueUndo()
                    return
                }
                // 何も変えずに戻ったときは、開く前に取っておいた分を捨てる
                dropUnchangedCueUndo()
                // 変えた言葉がほかの字幕にもあれば、まとめて直すか聞く
                if let oldID, let before = editStartText,
                   let after = project.subtitles.first(where: { $0.id == oldID })?.text {
                    VM2LineMemory.observe(oldID, before, after)
                    termReplacement = CaptionTermReplace.suggestion(oldText: before, newText: after,
                                                                    editedCueID: oldID, in: project.subtitles)
                }
                editStartText = nil
            }
            .alert(termReplacement?.question ?? "",
                   isPresented: Binding(get: { termReplacement != nil },
                                        set: { if !$0 { termReplacement = nil } }),
                   presenting: termReplacement) { replacement in
                Button(replacement.confirmTitle) {
                    recordCueUndo()
                    CaptionTermReplace.apply(replacement, to: project)
                    termReplacement = nil
                }
                Button(replacement.rememberTitle) {
                    recordCueUndo()
                    CaptionTermReplace.apply(replacement, to: project)
                    CaptionTermDictionary.add(from: replacement.from, to: replacement.to)
                    termReplacement = nil
                }
                Button("このままにする", role: .cancel) {}
            } message: { _ in
                Text("用語に登録すると、今後の自動字幕に使います。「すべてのプロジェクト」に同じ用語があれば上書きします。")
            }
            .fileImporter(isPresented: $isImporterPresented,
                          allowedContentTypes: SubtitleEditorView.subtitleFileTypes,
                          allowsMultipleSelection: false) { result in
                handleSubtitleFileImport(result)
            }
            .confirmationDialog("読み込んだ \(pendingImportedCues.count) 件で、今ある字幕を置き換えますか?",
                                isPresented: $isImportChoicePresented,
                                titleVisibility: .visible) {
                Button("置き換える", role: .destructive) {
                    applyImportedCues(replace: true)
                }
                Button("追加する") {
                    applyImportedCues(replace: false)
                }
                Button("キャンセル", role: .cancel) {
                    pendingImportedCues = []
                }
            }
            .confirmationDialog("\(project.subtitles.count) 件の字幕をすべて削除しますか?",
                                isPresented: $isDeleteAllPresented,
                                titleVisibility: .visible) {
                Button("すべて削除", role: .destructive) {
                    recordCueUndo()
                    project.subtitles.removeAll()
                    appliedShift = 0
                }
                Button("キャンセル", role: .cancel) { }
            } message: {
                Text("消したあとも、右上の「元に戻す」で戻せます。")
            }
        }
        // 字幕の自動作成中は、見どころ探しなどと同じ作業カードを画面全体に重ねる
        .overlay {
            if isTranscribing {
                TranscriptionWorkingOverlay(project: project,
                                            fraction: UX1CaptionFlow.fraction(transcriber.progress,
                                                preparing: transcriber.isPreparingModel,
                                                finishing: transcriber.isFinishing),
                                            status: isCancellingTranscription
                                                ? String(localized: "キャンセルしています…")
                                                : (transcriber.statusText.isEmpty ? String(localized: "準備中…") : transcriber.statusText),
                                            onCancel: isCancellingTranscription ? nil : { cancelTranscription() },
                                            onSwitchToApple: transcriber.canSwitchToApple && !isCancellingTranscription
                                                ? { transcriber.switchToAppleSpeech() } : nil,
                                            robot: transcriber.isPreparingModel
                                                ? (transcriber.isDownloadingModel ? .modelDownload : .modelLoading)
                                                : .subtitles)
            }
        }
        // 字幕ができたときの完了の表示(ロボットがサムズアップ。タップか 3 秒で消える。AI 仕上げができなかった知らせがあるときは 8 秒)
        .overlay {
            if let count = captionDoneCount {
                ZStack {
                    VM.Palette.preview.opacity(0.55)
                        .ignoresSafeArea()
                    VStack(spacing: VM.Space.m) {
                        if !captionDoneIsPartial { RobotWorkshop(clip: .subtitlesComplete) }
                        Text(UX1CaptionFlow.resultTitle(count: count, partial: captionDoneIsPartial))
                            .font(VM.Font.heading)
                            .foregroundStyle(captionDoneIsPartial ? VM.Palette.warning : VM.Palette.robot)
                            .multilineTextAlignment(.center)
                        if count > 0 {
                            Text(String(localized: "\(count) 件の字幕を作りました"))
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                        }
                        if captionDoneIsPartial {
                            Text(String(localized: "「\(autoCaptionTitle)」を押すと、途中だったクリップからやり直せます。"))
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.warning)
                                .multilineTextAlignment(.center)
                        }
                        if captionDoneRemoved > 0 {
                            Text(String(localized: "重複・誤認識 \(captionDoneRemoved) 件を取り除きました"))
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        // AI 仕上げがポイント不足・通信エラーなどで最後までできなかったとき(字幕は仕上げ前のまま。前は何も出なかった)
                        if let reason = captionDonePolishFailure {
                            Text(String(localized: "AI仕上げは最後までできませんでした。\(reason)"))
                                .font(VM.Font.caption)
                                .foregroundStyle(VM.Palette.warning)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            if captionDoneRecovery == .points || captionDoneRecovery == .signIn {
                                Button(captionDoneRecovery.accountButtonTitle) {
                                    captionDoneCount = nil
                                    showsAccountSheet = true
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .frame(width: 232)
                    .vmCard(padding: VM.Space.xl)
                }
                .contentShape(Rectangle())
                .onTapGesture { captionDoneCount = nil }
                .transition(.opacity)
            }
        }
        .onChange(of: isTranscribing) { _, running in
            if !running { isCancellingTranscription = false }
        }
        .subtitleTranslation(project: project, request: $translationRequest, onFinish: { result in
            handleTranslationFinish(result)
        })
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            if let action = alertAction {
                Button(action.title) {
                    perform(action)
                }
            }
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage ?? "")
        }
        .onDisappear {
            cancelTranscription()
            cancelAITranslation()
            missedSpeech.cancel()
        }
    }

    /// 話し声が入っているのに字幕が無い所(作った字幕の抜け)。聞いて、書き足せるようにする
    private var missedSpeechRows: some View {
        MissedSpeechRows(search: missedSpeech, captions: project.subtitles, isDisabled: isTranscribing || isTranslating,
                         start: { missedSpeech.start(project.snapshot()) },
                         listen: { spot in
                             player.seek(to: max(0, spot.start - 0.3))
                             player.play()
                         },
                         write: { spot in
                             recordCueUndo()
                             let cue = project.addSubtitle(at: spot.start, duration: min(spot.end - spot.start, 6), text: "")
                             editingCueID = cue.id
                         })
    }

    /// 本体(式が長すぎて型チェックが終わらないので body から分ける)
    private var editorContent: some View {
        VStack(spacing: 0) {
            previewHeader
            ScrollViewReader { proxy in
                Form {
                    let first = project.subtitles.isEmpty ||
                    (initialSection == .automatic && (!didPrepareOnAppear || expandedTool == .autoCaption))
                    if first { transcriptionSection }
                    pendingCloudJobSection
                    designSection
                    if !project.subtitles.isEmpty {
                        captionToolSection
                        if let tool = expandedTool {
                            switch tool {
                            case .autoCaption:
                            if !first { transcriptionSection }
                            case .translate: translationSection
                            case .file: subtitleFileSection
                            }
                    }
                }
                cueListSection
            }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        if focusedInlineField != nil {
                            Spacer()
                            Button("完了") { focusedInlineField = nil }
                        }
                    }
                }
                // カラオケなど単語を使う描き方にしたら、単語の時刻が無いキャプションにその場で付ける
                .onChange(of: project.subtitleStyle.template) { _, template in
                    fillMissingWordTimings(for: template)
                }
                .onAppear {
                    guard !didPrepareOnAppear else { return }
                    didPrepareOnAppear = true
                    // 話している言語: 今あるキャプションの言語 → 前回「全体」で作ったときの言語 → 端末の言語
                    // (以前は開くたびに日本語に戻り、英語の声を日本語として文字起こし・英語の字幕を「英語に翻訳」していた)
                    let initialChoice = initialCaptionChoice()
                    captionChoice = initialChoice
                    wholeCaptionChoice = initialChoice
                    // クリップを選んで開いたときは「選んだクリップだけ」にし、自動作成を開いておく
                    applyFocusClipDefaults()
                    if !project.subtitles.isEmpty,
                    EditorEntryPoints.opensCreation(initialSection, focused: focusClip != nil) {
                        expandedTool = .autoCaption
                    }
                    // 「キャプションを翻訳」から開いたときは翻訳を開いて、そこへスクロールする
                    if initialSection == .translate, !project.subtitles.isEmpty {
                        expandedTool = .translate
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            withAnimation {
                                proxy.scrollTo(SubtitleEditorView.toolRowID, anchor: .top)
                            }
                        }
                    }
                    // 一覧を指定して開いたときは、編集方法は変えず再生位置の行へ。
                    if initialSection == .list, !project.subtitles.isEmpty {
                        expandedTool = nil
                        let cueID = currentCueID
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            withAnimation {
                                if let cueID {
                                    proxy.scrollTo(cueID, anchor: .top)
                                } else {
                                    proxy.scrollTo(SubtitleEditorView.listHeaderID, anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
        }
        .vmScreenBackground()
        // 文字起こし中は画面の自動ロックを止める(ロックで通信が切れて止まるため)
        .onChange(of: transcriber.isRunning) { _, running in
            IdleTimerGuard.set(running, for: "transcription")
            // 前回の文字起こし結果のバナーを、文字起こし・取り込みが終わったら読み直す
            if !running {
                refreshPendingCloudJobs()
            }
        }
        .onDisappear {
            finishInlineLineEdit()
            IdleTimerGuard.set(false, for: "transcription")
        }
        // 一覧の入力欄を移った・離れたら、次に打つ分は「元に戻す」の別の 1 手にする
        .onChange(of: focusedInlineField) { _, field in
            if field?.cueID != inlineLineEdit?.id || field?.isTranslation == true {
                finishInlineLineEdit()
            }
            cueUndoGroup = nil
        }
        // 前回の文字起こし結果のバナー: 開いたとき・前面に戻ったときに読み直す
        .onAppear {
            refreshPendingCloudJobs()
            // Whisper を使う設定なら、押してから待たないようにモデルを先に読み込んでおく(字幕がまだ無いとき)
            let settings = AppSettings.shared
            // Whisper が入っていないビルドでは選べないので、前に選んでいたら Apple に戻す
            if settings.transcriptionEngine == .whisper, !WhisperTranscriber.isAvailable {
                settings.transcriptionEngine = .apple
            }
            if settings.transcriptionEngine == .whisper, project.subtitles.isEmpty {
                WhisperTranscriber.shared.preload(model: settings.whisperModel)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshPendingCloudJobs()
        }
    }

    // MARK: プレビュー

    /// 縦の動画か(縦はプレビューを大きくして、キャプションの大きさ・縁取りを見比べられるようにする)
    private var isPortraitCanvas: Bool {
        let size = player.renderSize
        return size.height > size.width * 1.1
    }

    private var previewHeader: some View {
        // 値で渡す(高さを決めるクロージャの中で self を読まない)
        let portrait = isPortraitCanvas
        let editing = focusedInlineField != nil
        return VStack(spacing: 6) {
            PreviewView(player: player)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { length, _ in
                    UX1CaptionFlow.previewHeight(length: length, portrait: portrait, editing: editing)
                }
                // スタンダード以外では黒を上のバーまで延ばさない(明るい見た目で題名が読めなくなる)
                .background(VM.Palette.preview, ignoresSafeAreaEdges: VM.skin == .standard ? .all : [])
            HStack(spacing: VM.Space.l) {
                Button {
                    player.togglePlay()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(VM.Font.heading)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(VM.Palette.surfaceRaised))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(player.isPlaying ? String(localized: "一時停止") : String(localized: "再生"))
                // 時刻は小さな View の中で読む(ここで読むと、再生中は 1 コマごとに画面全体を作り直す)
                SubtitlePlayheadTimeText(player: player)
                Spacer()
            }
            .padding(.horizontal, VM.Space.l)
        }
        .padding(.bottom, VM.Space.xs)
        .background(VM.Palette.surface)
        .overlay(alignment: .bottom) { VM.Palette.hairline.frame(height: 1) }
    }

    // MARK: 自動文字起こし

    /// キャプションが無いときは大きなカード、あるときは操作列の「自動作成」で開く
    private var transcriptionSection: some View {
        let isFirstTime = project.subtitles.isEmpty
        return Section {
            if focusClip != nil {
                Picker("作る範囲", selection: $captionScope) {
                    Text("プロジェクト全体").tag(CaptionScope.all)
                    Text("選んだクリップだけ").tag(CaptionScope.clip)
                }
                    .pickerStyle(.segmented)
                    .disabled(isTranscribing)
            } else {
                LabeledContent("作る範囲") {
                    Text("プロジェクト全体")
                }
            }
            VM2LineControls().disabled(isTranscribing || isTranslating)
            if isFirstTime { autoCaptionIntro }

            Picker("話している言語", selection: $captionChoice) {
                ForEach(CaptionLanguage.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            .disabled(isTranscribing)

            if captionScope == .clip, focusClip != nil {
                Text("このクリップだけ作り直します。選んだ言語は次回も使います。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if clipsWithOwnLanguage > 0 {
                Text(String(localized: "\(clipsWithOwnLanguage) 本のクリップは、そのクリップで選んだ言語で作ります。"))
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 「＋訳」でも訳を付ける AI が使えない端末では、作ったあとに端末の翻訳で付ける(黙って原文だけにしない)
            if captionChoice.translatesToEnglish != nil,
               SubtitlePolisher.resolveEngine(settings: AppSettings.shared) == .none {
                Text("字幕を作ったあと、この端末で翻訳します。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 日本語・英語以外の端末: 文字起こしできるのは日本語と英語の声だけ
            if !SubtitleEditorView.deviceUsesJapaneseOrEnglish {
                Text("文字起こしできるのは、日本語と英語の声です。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // base(いちばん軽いモデル)は日本語の聞き間違いが多い(「テンション上がる」→「店舎がある」など)。
            // 作る前は注意と切り替えのボタン、作ったあとは作り直しの案内を出す
            if suggestsBetterModel {
                betterModelRedoRow
            } else if usesLightestModelForJapanese {
                lightestModelNote
            }

            // 文字起こし中は、画面全体に作業カードを重ねる(body の overlay)。
            // 今あるキャプションを置き換えるか追加するかは、押したあとの確認で選ぶ
            if let cost = captionCostNotice {
                Text(cost)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            autoCaptionButton(isFirstTime: isFirstTime)

            NavigationLink {
                TranscriptionSettingsView()
            } label: {
                HStack {
                    Label("文字起こしとAI仕上げ", systemImage: "gearshape")
                    Spacer()
                    Text(AppSettings.shared.transcriptionEngine.shortName)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
            }
            .disabled(isTranscribing)
        } footer: {
            if project.isEmpty {
                Text("先に動画を追加")
            }
        }
        .vmSubtitleRows()
        .onChange(of: captionScope) { oldScope, scope in
            if scope == .clip {
                // 「選んだクリップだけ」にしたら、そのクリップで前に選んだ言語にする
                if oldScope == .all { wholeCaptionChoice = captionChoice }
                if let saved = focusClip?.captionLanguage {
                    captionChoice = saved
                }
            } else {
                // 「全体」に戻したら、全体で選んでいた言語に戻す(クリップの言語がほかのクリップに広がらないように)
                captionChoice = wholeCaptionChoice
            }
        }
    }

    /// 話している言語(訳を付けるかは除く)
    private var selectedLanguage: TranscriptionLanguage { captionChoice.spoken }

    /// 端末内の Whisper のいちばん軽いモデル(base)で、日本語のキャプションを作ろうとしているか
    private var usesLightestModelForJapanese: Bool {
        let settings = AppSettings.shared
        // メモリの少ない端末では large をすすめない(重すぎて落ちることがある)
        return settings.transcriptionEngine == .whisper && WhisperTranscriber.isAvailable
            && settings.whisperModel == WhisperModelOption.lightestID && selectedLanguage == .japanese
            && !AppSettings.isLowMemoryDevice
    }

    /// 作る前の注意(base で日本語)
    private var lightestModelNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("base は日本語の聞き間違いが多くなります", systemImage: "exclamationmark.triangle")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.warning)
            Text("large-v3 turbo にすると精度が上がります。どのモデルも端末の中で動くので、ポイントは使いません(iPhone 15 Pro 以降がおすすめ)。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                AppSettings.shared.whisperModel = AppSettings.largeWhisperModel
            } label: {
                Label("large-v3 turbo にする", systemImage: "arrow.up.circle")
            }
            .disabled(isTranscribing)
        }
        .padding(.vertical, 4)
    }

    /// 作ったあとの案内(base で日本語のキャプションを作った)
    private var betterModelRedoRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("base で作ったので、聞き間違いが多いかもしれません", systemImage: "exclamationmark.triangle")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            Text("large-v3 turbo で作り直すと精度が上がります。端末の中で動くので、ポイントは使いません。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    suggestsBetterModel = false
                    AppSettings.shared.whisperModel = AppSettings.largeWhisperModel
                    // 置き換えるかの確認と、モデルのダウンロードの確認は、いつもの「自動で作る」と同じ
                    requestTranscription()
                } label: {
                    Label("large-v3 turbo で作り直す", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isTranscribing)
                Spacer()
                Button("閉じる") { suggestsBetterModel = false }
                    .buttonStyle(.borderless)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
        .padding(.vertical, 4)
    }

    /// 選択中のクリップ(まだプロジェクトにあれば)
    private var focusClip: Clip? {
        guard let focusClipID else { return nil }
        return project.clips.first { $0.id == focusClipID }
    }

    /// 自分の言語を選んであるクリップの数
    private var clipsWithOwnLanguage: Int {
        project.clips.filter { $0.captionLanguage != nil }.count
    }

    /// クリップを選んで開いたときは「選んだクリップだけ」にし、そのクリップの言語にする
    private func applyFocusClipDefaults() {
        guard let clip = focusClip else { return }
        wholeCaptionChoice = captionChoice
        captionScope = .clip
        if let saved = clip.captionLanguage {
            captionChoice = saved
        }
    }

    /// 開いたときの「話している言語」。今あるキャプションがあればその言語(英語のキャプションなら翻訳も英語→日本語になる)、
    /// 無ければ前回「全体」で作ったときの言語、それも無ければ端末の言語(日本語以外は英語)
    private func initialCaptionChoice() -> CaptionLanguage {
        let last = CaptionLanguage(rawValue: lastCaptionLanguage)
        let texts = project.subtitles.map { $0.text }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !texts.isEmpty {
            let japaneseCount = texts.filter { SubtitleRenderer.containsJapanese($0) }.count
            let spoken: TranscriptionLanguage = japaneseCount * 2 >= texts.count ? .japanese : .english
            // 前回の選び方(訳を付けるかも)が同じ言語なら、それを使う
            if let last, last.spoken == spoken { return last }
            return CaptionLanguage(spoken)
        }
        if let last { return last }
        let code = Locale.preferredLanguages.first ?? "ja"
        return code.hasPrefix("ja") ? .japanese : .english
    }

    /// 端末の言語が日本語か英語か(ほかの言語の声はまだ文字起こしできない)
    private static var deviceUsesJapaneseOrEnglish: Bool {
        let code = Locale.preferredLanguages.first ?? "ja"
        return code.hasPrefix("ja") || code.hasPrefix("en")
    }

    /// 「選んだクリップだけ」で入れ替える区間: クリップの範囲から、前後のクリップとトランジションで重なる所を除いたもの
    /// (重なりの中の字幕は隣のクリップのもの。以前はそれも消して、作り直されないまま無くなっていた)
    private func ownCaptionRange(ofClip id: UUID) -> (start: Double, end: Double)? {
        let layout = CompositionBuilder.timelineLayout(for: project.snapshot())
        guard let k = layout.firstIndex(where: { $0.clipID == id }) else { return project.outputRange(ofClip: id) }
        var start = layout[k].start
        var end = layout[k].end
        if k > 0 { start = max(start, layout[k - 1].end) }
        if k + 1 < layout.count { end = min(end, layout[k + 1].start) }
        guard end - start > 0.05 else { return (layout[k].start, layout[k].end) }
        return (start, end)
    }

    /// 字幕の真ん中がその区間にあるか(区間の境にかかる字幕は、真ん中のある側のものとみなす)
    private static func isInside(_ cue: SubtitleCue, _ range: (start: Double, end: Double)) -> Bool {
        let middle = (cue.start + cue.end) / 2
        return middle >= range.start && middle < range.end
    }

    private var autoCaptionIntro: some View {
        HStack(alignment: .top, spacing: 12) {
            // ヘッドホンで声を聞くロボット(粘土の 1 枚絵)
            Image("robot_hero_listening")
                .resizable()
                .scaledToFit()
                .frame(width: 48, height: 64)
                .background(Circle().fill(VM.Palette.robotSoft))
                .accessibilityHidden(true)
            Text("声から字幕を作ります")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        }
        .padding(.vertical, 6)
    }

    // 字幕の行数は文字起こし後に決まるため、開始前は処理ごとの単価を示す。
    private var captionCostNotice: String? {
        guard CloudAIGateway.usesPoints, !project.isEmpty else { return nil }
        let settings = AppSettings.shared
        var lines: [String] = []
        if settings.transcriptionEngine == .cloud {
            let rate = AccountService.shared.price("transcribePerMinute", default: 10)
            lines.append(String(localized: "クラウド文字起こしは音声1分あたり\(rate)ポイントです。"))
        }
        if SubtitlePolisher.resolveEngine(settings: settings) == .cloud {
            let translates = captionChoice.translatesToEnglish != nil ||
                (captionScope == .all && project.clips.contains { $0.captionLanguage?.translatesToEnglish != nil })
            let rate = SubtitlePolisher.estimatedPoints(lineCount: 1)
            let size = SubtitlePolisher.cloudBatchSize
            if settings.polishSubtitles && translates {
                lines.append(String(localized: "字幕の仕上げと翻訳は、それぞれ\(size)行ごとに約\(rate)ポイントです。"))
            } else if settings.polishSubtitles {
                lines.append(String(localized: "字幕の仕上げは\(size)行ごとに約\(rate)ポイントです。"))
            } else if translates {
                lines.append(String(localized: "字幕の翻訳は\(size)行ごとに約\(rate)ポイントです。"))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var autoCaptionTitle: String {
        project.subtitles.isEmpty ? String(localized: "自動で字幕を作る") : String(localized: "自動で作り直す")
    }

    private func autoCaptionButton(isFirstTime: Bool) -> some View {
        Button {
            requestTranscription()
        } label: {
            Label(autoCaptionTitle, systemImage: "waveform")
                .font(isFirstTime ? VM.Font.heading : VM.Font.body.weight(.semibold))
        }
        .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
        .disabled(project.isEmpty || isTranslating || isTranscribing)
        // 「選んだクリップだけ」で作り直す前の確認(その範囲のキャプションは、手で直したものも置き換わる)
        .confirmationDialog("このクリップの \(pendingClipReplaceCount ?? 0) 件の字幕を作り直しますか?",
                            isPresented: Binding(get: { pendingClipReplaceCount != nil },
                                                 set: { if !$0 { pendingClipReplaceCount = nil } }),
                            titleVisibility: .visible) {
            Button("作り直す", role: .destructive) {
                startTranscription(replace: true)
            }
            Button("キャンセル", role: .cancel) { }
        } message: {
            Text("手で直した字幕も置き換わります。声が見つからなかったときは、今の字幕を残します。")
        }
    }

    /// 文字起こし・翻訳の途中は確認してから閉じる(閉じると止まるため)
    private func requestClose() {
        if isTranscribing || isTranslating {
            isCloseConfirmationPresented = true
        } else {
            dismiss()
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// アラートの追加ボタンを押したとき
    private func perform(_ action: AlertAction) {
        switch action {
        case .systemSettings:
            openSystemSettings()
        case .aiSettings:
            showsAISettings = true
        case .account, .earnPoints:
            showsAccountSheet = true
        case .showBoth:
            project.subtitleStyle.displayMode = .both
        }
    }

    /// クラウド AI のエラーを、原因に合ったボタン付きで出す
    /// (ログインの期限切れ・ポイント不足 → アカウントとポイント、API キー → 文字起こしとAI仕上げ。AccountService.swift の CloudAIGateway.recovery)
    private func presentCloudError(_ error: Error, title: String, retryHint: String, fallbackAction: AlertAction? = nil) {
        switch CloudAIGateway.recovery(for: error) {
        case .points:
            showAlert(title: title, message: error.localizedDescription, action: .earnPoints)
        case .signIn:
            // 原因(サーバーの文)をそのまま。通信の案内は出さない
            showAlert(title: title, message: error.localizedDescription, action: .account)
        case .apiKey:
            showAlert(title: title,
                      message: String(localized: "「文字起こしとAI仕上げ」で Apple Intelligence か OpenAI の API キーを設定してください。\n\n詳細: ") + error.localizedDescription,
                      action: .aiSettings)
        case .none:
            showAlert(title: title,
                      message: retryHint + String(localized: "\n\n詳細: ") + error.localizedDescription,
                      action: fallbackAction)
        }
    }

    /// 字幕の自動作成が終わったことを少しのあいだ見せる(3 秒で自動で消える)。
    /// AI 仕上げが最後までできなかったときは、その知らせも 1 行出し、読めるように 8 秒出しておく
    private func showCaptionDone(count: Int) {
        captionDoneRemoved = transcriber.lastCleanupReport.total
        let polishFailure = transcriber.lastPolishFailure
        captionDonePolishFailure = polishFailure
        captionDoneRecovery = transcriber.lastPolishRecovery
        captionDoneIsPartial = !transcriber.lastUnfinishedRanges.isEmpty
        let id = UUID()
        captionDoneID = id
        let visibleNanoseconds: UInt64 = captionDoneIsPartial || polishFailure != nil ? 8_000_000_000 : 3_000_000_000
        withAnimation(.easeOut(duration: 0.25)) { captionDoneCount = count }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: visibleNanoseconds)
            if captionDoneID == id {
                withAnimation(.easeIn(duration: 0.25)) { captionDoneCount = nil }
            }
        }
    }

    /// 今あるキャプションを消す前に、置き換えるか追加するかを聞く。
    /// 選んだクリップだけのときは、その範囲にキャプションがあれば作り直すか確かめる(手で直したものも置き換わるため)
    private func requestTranscription() {
        if captionScope == .clip, let clip = focusClip {
            let count = ownCaptionRange(ofClip: clip.id)
                .map { range in project.subtitles.filter { SubtitleEditorView.isInside($0, range) }.count } ?? 0
            if count > 0 {
                pendingClipReplaceCount = count
            } else {
                startTranscription(replace: replaceExisting)
            }
        } else if !project.subtitles.isEmpty {
            pendingReplaceTarget = .transcription
        } else {
            startTranscription(replace: replaceExisting)
        }
    }

    /// 「置き換える / 追加する」を選んだあとに、待っていた操作を始める(選んだほうを覚えておく)
    private func runReplaceTarget(_ target: ReplaceTarget, replace: Bool) {
        replaceExisting = replace
        switch target {
        case .transcription:
            startTranscription(replace: replace)
        case .cloudJob(let job):
            importPendingCloudJob(job, replace: replace)
        }
    }

    /// Whisper のモデルのダウンロードの確認の題(「base(約150MB)をダウンロードします」)
    private var whisperDownloadTitle: String {
        guard let option = WhisperModelOption.option(for: AppSettings.shared.whisperModel) else {
            return String(localized: "Whisper のモデルをダウンロードします")
        }
        return String(localized: "\(option.displayName)(\(option.sizeHint))をダウンロードします")
    }

    /// Whisper でモデルがまだ無いとき、確認(pendingWhisperDownload)を出して true。confirmedDownload は確認のあと
    private func needsWhisperDownloadConfirmation(replace: Bool, confirmedDownload: Bool) -> Bool {
        guard !confirmedDownload else { return false }
        let settings = AppSettings.shared
        guard settings.transcriptionEngine == .whisper, WhisperTranscriber.isAvailable,
              !WhisperTranscriber.shared.isModelDownloaded(settings.whisperModel) else { return false }
        pendingWhisperDownload = WhisperDownloadRequest(replace: replace)
        return true
    }

    private func startTranscription(replace: Bool, confirmedDownload: Bool = false) {
        guard transcriptionTask == nil else { return }
        if needsWhisperDownloadConfirmation(replace: replace, confirmedDownload: confirmedDownload) { return }
        // base で日本語を作るときは、できたあとに精度の高いモデルで作り直す案内を出す
        let usedLightestModel = usesLightestModelForJapanese
        suggestsBetterModel = false
        // 「選んだクリップだけ」のときは、そのクリップに言語を覚えておく(全体で作り直すときもその言語になる)
        let onlyClipID: UUID? = (captionScope == .clip) ? focusClip?.id : nil
        if captionScope == .clip, onlyClipID == nil {
            showAlert(title: String(localized: "クリップが見つかりません"),
                message: String(localized: "文字起こしするクリップを選び直してください。"))
            return
        }
        if let onlyClipID, let index = project.index(of: onlyClipID) {
            project.clips[index].captionLanguage = captionChoice
        }
        // 「全体」で選んだ言語は覚えておき、次に開いたときの初期値にする
        if onlyClipID == nil {
            lastCaptionLanguage = captionChoice.rawValue
        }
        let snapshot = project.snapshot()
        let language = selectedLanguage
        let defaultCaption = captionChoice
        transcriptionTask = Task { @MainActor in
            let authorized = await transcriber.requestAuthorization()
            guard authorized else {
                transcriptionTask = nil
                showAlert(title: String(localized: "音声認識を許可してください"),
                          message: String(localized: "「設定を開く」→「音声認識」をオンにしてから、もう一度「\(autoCaptionTitle)」を押してください。"),
                          action: .systemSettings)
                return
            }
            if Task.isCancelled {
                transcriptionTask = nil
                return
            }
            // 使い勝手の計測: 字幕を作り始めた・終わった・失敗した(方式と所要時間の区分だけ)
            let engine = AppSettings.shared.transcriptionEngine.rawValue
            let startedAt = Date()
            Analytics.shared.track("transcribe_start", ["engine": engine])
            do {
                let transcribed = try await transcriber.transcribe(snapshot: snapshot, language: language, scopes: captionScopes,
                                                                   defaultCaption: defaultCaption,
                                                                   clipIDs: onlyClipID.map { [$0] })
                // カラオケ風テンプレート用に、単語タイミングが無い字幕へ文字数比例のタイミングを付ける
                let cues = SubtitleWordTiming.fillingMissing(VM2LineMemory.apply(transcribed))
                if Task.isCancelled {
                    transcriptionTask = nil
                    Analytics.shared.track("transcribe_cancelled", ["engine": engine])
                    return
                }
                // 「選んだクリップだけ」は、そのクリップの範囲(前後のクリップとトランジションで重なる所は除く)の字幕だけを入れ替える。
                // 新しい字幕もその範囲のものだけを入れる(範囲の外にある隣のクリップの字幕には触らない)
                let clipRange = onlyClipID.flatMap { ownCaptionRange(ofClip: $0) }
                if onlyClipID != nil, clipRange == nil {
                    transcriptionTask = nil
                    Analytics.shared.track("transcribe_cancelled", ["engine": engine])
                    showAlert(title: String(localized: "クリップが見つかりません"),
                        message: String(localized: "今ある字幕はそのまま残しました。"))
                    return
                }

                let candidates: [SubtitleCue]
                if let clipRange {
                    candidates = cues.filter {
                        SubtitleEditorView.isInside($0, clipRange)
                    }
                } else {
                    candidates = cues
                }

                let unfinished = transcriber.lastUnfinishedRanges
                let retained = project.subtitles.filter { cue in
                    guard !candidates.isEmpty else { return true }
                    if let clipRange {
                        if !SubtitleEditorView.isInside(cue, clipRange) {
                            return true
                        }
                    } else if !replace {
                        return true
                    }
                    let middle = (cue.start + cue.end) / 2
                    return unfinished.contains {
                        middle >= $0.start && middle <= $0.end
                    }
                }

                let insertion = CaptionInsertion.merge(
                    keeping: retained, incoming: candidates
                )
                let placed = insertion.applied

                if !placed.isEmpty {
                    recordCueUndo()
                    project.subtitles = insertion.subtitles
                    VM4Baseline.register(insertion.applied, in: project)
                    project.sortSubtitles()
                    // 「＋訳」で訳が付いたら、原文と訳文の 2 行で出す(2 行にするかは「表示」の選択で決まる)
                    if placed.contains(where: { !($0.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                        project.subtitleStyle.displayMode = .both
                    }
                }
                transcriptionTask = nil
                Analytics.shared.track("transcribe_done", ["engine": engine,
                                                           "took": Analytics.durationBucket(Date().timeIntervalSince(startedAt)),
                                                           "cues": placed.isEmpty ? "0" : Analytics.countBucket(placed.count)])
                if !placed.isEmpty { Analytics.shared.captionsDone() }
                if placed.isEmpty && !unfinished.isEmpty {
                    // 途中で止まった理由と対処は CloudTranscriber が知らせる。無音とは区別する。
                    expandedTool = .autoCaption
                    showCaptionDone(count: 0)
                    return
                } else if placed.isEmpty && !candidates.isEmpty {
                    showAlert(title: String(localized: "追加する字幕はありません"),
                        message: String(localized: "同じ時刻に同じ字幕があるため、今ある字幕を残しました。"))
                } else if placed.isEmpty {
                    let kept = project.subtitles.isEmpty ? "" : String(localized: "今ある字幕はそのまま残しました。") + "\n"
                    showAlert(title: String(localized: "声が見つかりませんでした"),
                              message: kept + String(localized: "話している言語が合っているか確かめて、もう一度お試しください。BGMだけの動画では字幕は作られません。"))
                } else {
                    translateUntranslatedCaptions(among: placed)
                    if !unfinished.isEmpty { expandedTool = .autoCaption }
                    showCaptionDone(count: placed.count)
                    if usedLightestModel { suggestsBetterModel = true }
                }
            } catch is CancellationError {
                transcriptionTask = nil
                Analytics.shared.track("transcribe_cancelled", ["engine": engine])
            } catch TranscriptionError.notAuthorized {
                // Whisper の準備中に Apple 音声認識へ切り替えたあと、音声認識の許可が無かったとき
                transcriptionTask = nil
                Analytics.shared.track("transcribe_failed", ["engine": engine, "kind": "not_authorized"])
                showAlert(title: String(localized: "音声認識を許可してください"),
                          message: String(localized: "「設定を開く」→「音声認識」をオンにしてから、もう一度「\(autoCaptionTitle)」を押してください。"),
                          action: .systemSettings)
            } catch TranscriptionError.noAudioClips {
                // ミュート・リンク解除などで声が無い。方式を変えても直らないので「文字起こしとAI仕上げ」へは案内しない
                transcriptionTask = nil
                Analytics.shared.track("transcribe_failed", ["engine": engine, "kind": "no_audio"])
                showAlert(title: String(localized: "字幕を作れませんでした"),
                          message: TranscriptionError.noAudioClips.localizedDescription)
            } catch TranscriptionError.onDeviceUnavailable(let name) {
                // もう一度押しても直らないので、直し方と、方式を替える所への案内を出す
                transcriptionTask = nil
                Analytics.shared.track("transcribe_failed", ["engine": engine, "kind": "no_local_data"])
                showAlert(title: String(localized: "字幕を作れませんでした"),
                          message: TranscriptionError.onDeviceUnavailable(name).localizedDescription,
                          action: .aiSettings)
            } catch {
                let cancelled = Task.isCancelled
                transcriptionTask = nil
                Analytics.shared.track(cancelled ? "transcribe_cancelled" : "transcribe_failed", ["engine": engine])
                if !cancelled {
                    presentCloudError(error,
                                      title: String(localized: "字幕を作れませんでした"),
                                      retryHint: String(localized: "もう一度「\(autoCaptionTitle)」を押してください。続くときは「文字起こしとAI仕上げ」で方式を変えてください。"),
                                      fallbackAction: .aiSettings)
                }
            }
        }
    }

    /// 「＋訳」を選んだのに訳を付けられなかったキャプション(AI が使えない端末など)に、端末の翻訳(Apple の翻訳)で訳を付ける。
    /// 以前は黙って原文だけになっていた
    private func translateUntranslatedCaptions(among cues: [SubtitleCue]) {
        guard translationRequest == nil, aiTranslationTask == nil else { return }
        let added = Set(cues.map { $0.id })
        captionTranslationQueue = transcriber.lastUntranslated.compactMap { pending in
            let targets = pending.cueIDs.intersection(added)
            guard !targets.isEmpty else { return nil }
            return TranslationRequest(source: pending.source, targetIsEnglish: pending.toEnglish, cueIDs: targets)
        }
        captionTranslationCount = 0
        captionTranslationError = nil
        captionTranslationTargets = captionTranslationQueue.reduce(into: []) { $0.formUnion($1.cueIDs ?? []) }
        startNextCaptionTranslation()
    }

    /// 待っている訳があれば始める(無ければ false)。前は最初の言語だけを訳し、もう一方の言語の字幕は訳の無いままだった
    @discardableResult
    private func startNextCaptionTranslation() -> Bool {
        guard !captionTranslationQueue.isEmpty else { return false }
        let next = captionTranslationQueue.removeFirst()
        translatingUntranslatedCaptions = true
        deviceTranslationUndoBase = DeviceTranslationUndoBase(cues: project.subtitles, targets: next.cueIDs)
        translationRequest = next
        return true
    }

    /// 訳すはずだったのに、訳の無いままの字幕の数(targets が nil なら全部)
    private func untranslatedCount(among targets: Set<UUID>?) -> Int {
        project.subtitles.filter { cue in
            if let targets, !targets.contains(cue.id) { return false }
            return !SubtitleTranslationGrouping.isBlank(cue.text) && SubtitleTranslationGrouping.isBlank(cue.translatedText)
        }.count
    }

    /// 端末の翻訳が終わったとき
    private func handleTranslationFinish(_ result: Result<Int, Error>) {
        let afterCaptions = translatingUntranslatedCaptions
        translatingUntranslatedCaptions = false
        let undoBase = deviceTranslationUndoBase
        deviceTranslationUndoBase = nil
        if case .success = result { recordDeviceTranslationUndo(from: undoBase) }
        if afterCaptions {
            switch result {
            case .success(let count):
                captionTranslationCount += count
            case .failure(let error):
                if captionTranslationError == nil { captionTranslationError = error.localizedDescription }
            }
            // もう一方の言語の字幕が残っていれば、続けて訳す
            if startNextCaptionTranslation() { return }
            finishCaptionTranslation()
            return
        }
        switch result {
        case .success(let count) where count > 0:
            let missed = untranslatedCount(among: undoBase?.targets)
            var message = String(localized: "\(count) 件の字幕を翻訳しました。")
            if missed > 0 { message += "\n" + String(localized: "\(missed) 件は訳せませんでした。もう一度「翻訳」を押すと、訳の無い分だけ訳せます。") }
            // 表示モードは書き出しにも効くので勝手に切り替えず、ボタンで選べるようにする
            showAlert(title: String(localized: "翻訳しました"),
                      message: message + "\n" + String(localized: "「両方で表示」を押すと、動画に原文と訳文を一緒に表示できます。"),
                      action: .showBoth)
        case .success:
            showAlert(title: String(localized: "翻訳できませんでした"),
                      message: String(localized: "もう一度お試しください。続くときは「AI翻訳」をオンにしてください。"))
        case .failure(let error):
            showAlert(title: String(localized: "翻訳できませんでした"),
                      message: String(localized: "もう一度お試しください。続くときは「AI翻訳」をオンにしてください。\n\n詳細: ") + error.localizedDescription)
        }
    }

    /// 「＋訳」の続きが全部終わったとき
    private func finishCaptionTranslation() {
        let count = captionTranslationCount
        let missed = untranslatedCount(among: captionTranslationTargets)
        captionTranslationTargets = []
        guard count > 0 else {
            var message = String(localized: "もう一度お試しください。続くときは「AI翻訳」をオンにしてください。")
            if let detail = captionTranslationError { message += String(localized: "\n\n詳細: ") + detail }
            showAlert(title: String(localized: "翻訳できませんでした"), message: message)
            return
        }
        // 原文と訳文の 2 行で出す
        project.subtitleStyle.displayMode = .both
        var message = String(localized: "\(count) 件の字幕に端末の翻訳で訳を付けました。")
        if missed > 0 { message += "\n" + String(localized: "\(missed) 件は訳せませんでした。もう一度「翻訳」を押すと、訳の無い分だけ訳せます。") }
        showAlert(title: String(localized: "訳を付けました"), message: message)
    }

    /// 端末の翻訳で訳文が入った直後に呼ぶ。訳文を入れる直前のキャプションを「元に戻す」に積む。
    /// 訳文を書き込むのは TranslationSupport.swift で、書き込む直前にはここを呼べないので、今のキャプションのうち
    /// 訳した字幕の訳文だけを、翻訳を始めたときのものに戻して作る(待つ間に直した文や時刻はそのまま残る)
    private func recordDeviceTranslationUndo(from base: DeviceTranslationUndoBase?) {
        guard let base else { return }
        var oldCues: [UUID: SubtitleCue] = [:]
        for cue in base.cues {
            oldCues[cue.id] = cue
        }
        var before = project.subtitles
        for i in before.indices {
            let id = before[i].id
            if let targets = base.targets, !targets.contains(id) { continue }
            guard let old = oldCues[id] else { continue }
            before[i].translatedText = old.translatedText
        }
        // 訳文が変わらなかったときは積まない
        guard before != project.subtitles else { return }
        recordCueUndo(captions: before)
    }

    private func cancelTranscription() {
        if transcriber.isRunning {
            transcriber.cancel()
            // 止まるまでの間も、押したことがすぐ分かるように(ボタンを消して「キャンセルしています…」)
            isCancellingTranscription = true
        }
        transcriptionTask?.cancel()
        transcriptionTask = nil
    }

    // MARK: 前回の文字起こし結果(クラウド・背景送信)

    /// このプロジェクトのクリップを使った、未取り込みのクラウド文字起こし(新しいもの)
    private var pendingCloudJob: CloudJobManifest? {
        let clipIDs = Set(project.clips.map { $0.id } + project.narration.map { $0.id })
        guard !clipIDs.isEmpty else { return nil }
        return pendingCloudJobs.first { $0.matches(clipIDs: clipIDs) }
    }

    @ViewBuilder
    private var pendingCloudJobSection: some View {
        if let job = pendingCloudJob, !isTranscribing {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label(job.isComplete ? String(localized: "前回の文字起こし結果があります") : String(localized: "前回の文字起こしが途中です"),
                          systemImage: "tray.and.arrow.down")
                        .font(VM.Font.heading)
                    Text(pendingCloudJobDetail(job))
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                HStack {
                    Button {
                        requestImportPendingCloudJob(job)
                    } label: {
                        Label("取り込む", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isTranslating)
                    Spacer()
                    Button("破棄", role: .destructive) {
                        pendingDiscardJob = job
                    }
                    .buttonStyle(.borderless)
                }
            } footer: {
                Text(project.subtitles.isEmpty
                     ? String(localized: "「取り込む」で前回の結果から字幕を作ります。")
                     : String(localized: "「取り込む」のとき、今ある字幕を置き換えるか追加するかを選べます。"))
            }
            .vmSubtitleRows()
        }
    }

    private func pendingCloudJobDetail(_ job: CloudJobManifest) -> String {
        let date = job.createdAt.formatted(date: .abbreviated, time: .shortened)
        let quality = CloudTranscriptionQuality(rawValue: job.quality)?.shortName ?? job.model
        var text = date + String(localized: "・クリップ \(job.clips.count) 本・") + quality
        if !job.isComplete {
            text += String(localized: "\n\(job.totalPieceCount) 件中 \(job.completedPieceCount) 件が完了。「取り込む」で残りを待ってから取り込みます。")
        }
        return text
    }

    private func refreshPendingCloudJobs() {
        pendingCloudJobs = CloudBackgroundUploader.shared.pendingJobs()
    }

    /// 今あるキャプションがあれば、置き換えるか追加するかを聞いてから取り込む
    private func requestImportPendingCloudJob(_ job: CloudJobManifest) {
        if project.subtitles.isEmpty {
            importPendingCloudJob(job, replace: true)
        } else {
            pendingReplaceTarget = .cloudJob(job)
        }
    }

    /// 前回の結果から字幕を作り直し(区切り・AI 仕上げ)、置き換え / 追加する
    private func importPendingCloudJob(_ job: CloudJobManifest, replace: Bool) {
        guard transcriptionTask == nil else { return }
        let snapshot = project.snapshot()
        let language = selectedLanguage
        transcriptionTask = Task { @MainActor in
            do {
                let rebuilt = try await transcriber.cues(fromPendingJob: job, snapshot: snapshot, scopes: captionScopes, language: language)
                let incoming = SubtitleWordTiming.fillingMissing(VM2LineMemory.apply(rebuilt))
                if Task.isCancelled {
                    transcriptionTask = nil
                    refreshPendingCloudJobs()
                    return
                }
                let retained = replace && !incoming.isEmpty
                    ? [] : project.subtitles
                let insertion = CaptionInsertion.merge(
                    keeping: retained, incoming: incoming
                )
                let cues = insertion.applied

                if !cues.isEmpty {
                    recordCueUndo()
                    project.subtitles = insertion.subtitles
                    VM4Baseline.register(insertion.applied, in: project)
                    project.sortSubtitles()
                }

                let alreadyPresent = !incoming.isEmpty && cues.isEmpty
                if !alreadyPresent {
                    CloudBackgroundUploader.shared.discard(jobID: job.id)
                }
                transcriptionTask = nil
                refreshPendingCloudJobs()

                if alreadyPresent {
                    showAlert(title: String(localized: "追加する字幕はありません"),
                        message: String(localized: "同じ時刻に同じ字幕があるため、今ある字幕を残しました。前回の結果は破棄していません。"))
                } else if cues.isEmpty {
                    expandedTool = .autoCaption
                    showAlert(title: String(localized: "声が見つかりませんでした"),
                              message: String(localized: "前回の結果に声がありませんでした。「\(autoCaptionTitle)」でもう一度お試しください。"))
                } else {
                    showCaptionDone(count: cues.count)
                }
            } catch is CancellationError {
                transcriptionTask = nil
                refreshPendingCloudJobs()
            } catch {
                let cancelled = Task.isCancelled
                transcriptionTask = nil
                refreshPendingCloudJobs()
                if !cancelled {
                    presentCloudError(error,
                                      title: String(localized: "前回の結果を取り込めませんでした"),
                                      retryHint: String(localized: "もう一度「取り込む」を押してください。続くときは「破棄」して、自動で作り直してください。"))
                }
            }
        }
    }

    private func discardPendingCloudJob(_ job: CloudJobManifest) {
        CloudBackgroundUploader.shared.discard(jobID: job.id)
        refreshPendingCloudJobs()
    }

    // MARK: 翻訳

    private var translationSection: some View {
        Section {
            if isAITranslating {
                HStack(spacing: 12) {
                    ProgressView().tint(VM.Palette.robot)
                    Text("AI翻訳中…")
                        .foregroundStyle(VM.Palette.textSecondary)
                    Spacer()
                    Button("キャンセル", role: .destructive) {
                        cancelAITranslation()
                    }
                    .buttonStyle(.borderless)
                }
            } else if isTranslating {
                HStack(spacing: 12) {
                    ProgressView().tint(VM.Palette.robot)
                    Text("翻訳中…")
                        .foregroundStyle(VM.Palette.textSecondary)
                }
            } else {
                Button {
                    startTranslation()
                } label: {
                    Label(selectedLanguage == .english ? String(localized: "日本語に翻訳") : String(localized: "英語に翻訳"),
                          systemImage: useAITranslation && canUseAITranslation ? "sparkles" : "globe")
                }
                .disabled(translationCues.isEmpty || isTranscribing)
                // 訳文があるときは、訳文の無い分だけ訳すか、すべて訳し直すかを選ぶ(手で直した訳文を黙って上書きしない)
                .confirmationDialog(String(localized: "訳文のある字幕が \(translatedCueCount) 件あります"),
                                    isPresented: $isRetranslateChoicePresented,
                                    titleVisibility: .visible) {
                    let missing = missingTranslationIDs.count
                    if missing > 0 {
                        Button(String(localized: "訳文の無い \(missing) 件だけ訳す")) {
                            runTranslation(onlyMissing: true)
                        }
                    }
                    Button("すべて訳し直す", role: .destructive) {
                        runTranslation(onlyMissing: false)
                    }
                    Button("キャンセル", role: .cancel) { }
                } message: {
                    Text("すべて訳し直すと、手で直した訳文も上書きされます。")
                }

                if translationClipID != nil {
                    Text("選んだクリップの字幕だけ訳します")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }

                // AI が使えるときだけ。ポイントを使うときは目安を添える
                if canUseAITranslation {
                    Toggle(isOn: $useAITranslation) {
                        if let points = aiTranslationPoints {
                            Text("AI翻訳（全件で約\(points)ポイント）")
                        } else {
                            Text("AI翻訳")
                        }
                    }
                    .disabled(isTranscribing)
                }
                if hasAnyTranslation {
                    CaptionDisplayModePicker(selection: $project.subtitleStyle.displayMode)
                }
            }
        }
        .vmSubtitleRows()
    }

    /// AI 翻訳が使えるか(Apple Intelligence か、ポイント / API キーのクラウド)
    private var canUseAITranslation: Bool {
        aiTranslationEngine != .none
    }

    /// 訳すときに「選んだクリップだけ」にするクリップ(字幕の範囲を「選んだクリップだけ」にしているとき)
    private var translationClipID: UUID? {
        guard captionScope == .clip, let focusClip else { return nil }
        return focusClip.id
    }

    /// 訳す対象のキャプション(「選んだクリップだけ」のときはそのクリップの持ち分の字幕)
    private var translationCues: [SubtitleCue] {
        translationClipID.map { project.subtitles(inClip: $0) } ?? project.subtitles
    }

    /// AI 翻訳でポイントを使うときの目安(ポイントを使わないときは nil)
    private var aiTranslationPoints: Int? {
        let cues = translationCues
        guard CloudAIGateway.usesPoints, aiTranslationEngine == .cloud, !cues.isEmpty else { return nil }
        return SubtitlePolisher.estimatedPoints(lineCount: cues.count)
    }

    /// 訳文のあるキャプションの数
    private var translatedCueCount: Int {
        translationCues.filter { !($0.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    /// 訳文の無い(本文のある)キャプション
    private var missingTranslationIDs: Set<UUID> {
        Set(translationCues.filter { cue in
            !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (cue.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map { $0.id })
    }

    /// 「英語に翻訳」/「日本語に翻訳」。訳文があるときは、訳文の無い分だけ訳すか、すべて訳し直すかを先に選ぶ
    /// (以前は手で直した訳文も黙ってすべて上書きし、AI 翻訳では全件ぶんのポイントを使っていた)
    private func startTranslation() {
        if translatedCueCount > 0 {
            isRetranslateChoicePresented = true
        } else {
            runTranslation(onlyMissing: false)
        }
    }

    /// 「AI翻訳」がオンなら AI、オフなら端末の翻訳。onlyMissing なら訳文の無いキャプションだけ訳す
    private func runTranslation(onlyMissing: Bool) {
        // 「選んだクリップだけ」のときは、そのクリップの字幕だけを送る(ほかの訳文には触らない)
        let targets: Set<UUID>? = onlyMissing
            ? missingTranslationIDs
            : translationClipID.map { _ in Set(translationCues.map { $0.id }) }
        if useAITranslation, canUseAITranslation {
            requestAITranslation(only: targets)
        } else {
            deviceTranslationUndoBase = DeviceTranslationUndoBase(cues: project.subtitles, targets: targets)
            translationRequest = TranslationRequest(source: selectedLanguage,
                                                    targetIsEnglish: selectedLanguage != .english,
                                                    cueIDs: targets)
        }
    }

    // MARK: AI 翻訳(SubtitlePolisher)

    /// 「AI翻訳」が使うエンジン。利用者が押して始めるので、「仕上げに使うAI」が「使わない」でも
    /// Apple Intelligence か、ポイント / API キーのクラウドを使う(SubtitlePolisher.resolveExplicitEngine)
    private var aiTranslationEngine: SubtitlePolisher.ResolvedEngine {
        SubtitlePolisher.resolveExplicitEngine(settings: AppSettings.shared)
    }

    /// ポイントで使うときは、使うポイントの目安(SubtitlePolisher.estimatedPoints)を確かめてから始める
    /// (Apple Intelligence で翻訳するときはポイントを使わないので聞かない)
    /// targets: 訳すキャプション(訳文の無い分だけのとき。nil なら全部)。ポイントの目安も実際に送る件数で出す
    private func requestAITranslation(only targets: Set<UUID>?) {
        guard aiTranslationTask == nil, !project.subtitles.isEmpty else { return }
        aiTranslationTargetIDs = targets
        let lineCount = targets?.count ?? project.subtitles.count
        guard lineCount > 0 else { return }
        let engine = aiTranslationEngine
        Task { @MainActor in
            // OpenAI に送るときは、初回だけ送り先の確認(CloudAIGateway.ensureConsent)
            if engine == .cloud {
                guard await CloudAIGateway.ensureConsent() else { return }
            }
            if CloudAIGateway.usesPoints, engine == .cloud {
                aiTranslationEstimate = SubtitlePolisher.estimatedPoints(lineCount: lineCount)
            } else {
                startAITranslation()
            }
        }
    }

    private func startAITranslation() {
        guard aiTranslationTask == nil, !project.subtitles.isEmpty else { return }
        // 「訳文の無い分だけ」を選んだときは、そのキャプションだけ送る(ほかの訳文には触らない)
        let cues = aiTranslationTargetIDs.map { ids in project.subtitles.filter { ids.contains($0.id) } } ?? project.subtitles
        guard !cues.isEmpty else { return }
        // 送る字幕からは前の訳文を外す(返ってきた字幕のうち訳文のあるもの = 今回訳せたもの、と数えられるように。
        // 前の訳文が残っていると、ポイント不足や通信エラーで途中までしか訳せなかったことが分からない)。訳すのは本文だけなので結果は変わらない
        let sent: [SubtitleCue] = cues.map { cue -> SubtitleCue in
            var c = cue
            c.translatedText = nil
            return c
        }
        // 訳すはずの字幕(本文のあるもの)
        let wanted: Set<UUID> = Set(sent.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { $0.id })
        let language = selectedLanguage
        let toEnglish = (language != .english)
        aiTranslationTask = Task { @MainActor in
            // userInitiated: 利用者が押して始めた翻訳(aiTranslationEngine と同じ resolveExplicitEngine で決める)
            let result = await SubtitlePolisher.translate(sent, from: language, toEnglish: toEnglish,
                                                          settings: AppSettings.shared, userInitiated: true)
            if Task.isCancelled {
                aiTranslationTask = nil
                return
            }
            aiTranslationTask = nil
            guard let result else {
                // 理由(SubtitlePolisher.lastError。文は lastErrorMessage)から、原因に合ったボタンを付ける:
                // ログインの期限切れ・ポイント不足 → アカウントとポイント、API キー → 文字起こしとAI仕上げ、
                // 通信エラーなど → ボタン無し(CloudAIGateway.recovery)。理由が無いときはやり直しの案内だけ
                let title = String(localized: "AI翻訳できませんでした")
                let retryHint = String(localized: "もう一度お試しください。")
                if let error = SubtitlePolisher.lastError {
                    presentCloudError(error, title: title, retryHint: retryHint)
                } else {
                    showAlert(title: title, message: retryHint)
                }
                return
            }
            // 翻訳中に字幕が変わっていても ID で突き合わせる
            var updated = project.subtitles
            var count = 0
            // 訳すはずの字幕のうち、今回訳せた数
            var done = 0
            for translated in result {
                guard let text = translated.translatedText, !text.isEmpty else { continue }
                if wanted.contains(translated.id) { done += 1 }
                guard let i = updated.firstIndex(where: { $0.id == translated.id }) else { continue }
                if updated[i].translatedText != text {
                    updated[i].translatedText = text
                    count += 1
                }
            }
            // 訳文を入れる直前のキャプションを取っておく(翻訳を待つ間に直した分は残したまま、訳文だけ戻せる)
            if count > 0 { recordCueUndo() }
            project.subtitles = updated
            let requested = wanted.count
            if done < requested {
                // 一部しか訳せなかった(ポイント不足・通信エラーなど): 何件中何件かと、その理由を出す
                // (前は訳せた件数だけを「AI翻訳しました」と出していて、残りが訳されていないことが分からなかった)。
                // 理由に合ったボタンは presentCloudError が付ける(ポイント不足 → アカウントとポイント)
                let title = String(localized: "\(requested) 件中 \(done) 件だけ翻訳しました")
                let retryHint = String(localized: "残りは翻訳できませんでした。もう一度お試しください。")
                if let error = SubtitlePolisher.lastError {
                    presentCloudError(error, title: title, retryHint: retryHint, fallbackAction: .showBoth)
                } else {
                    showAlert(title: title, message: retryHint, action: .showBoth)
                }
                return
            }
            // 表示モードは書き出しにも効くので勝手に切り替えず、ボタンで選べるようにする
            showAlert(title: String(localized: "AI翻訳しました"),
                      message: String(localized: "\(count) 件の字幕を翻訳しました。") + "\n" + String(localized: "「両方で表示」を押すと、動画に原文と訳文を一緒に表示できます。"),
                      action: .showBoth)
        }
    }

    private func cancelAITranslation() {
        aiTranslationTask?.cancel()
        aiTranslationTask = nil
    }

    // MARK: 字幕ファイル(SRT)

    private static let subtitleFileTypes: [UTType] = {
        var types: [UTType] = []
        if let srt = UTType(filenameExtension: "srt") { types.append(srt) }
        if let vtt = UTType(filenameExtension: "vtt") { types.append(vtt) }
        types.append(.plainText)
        types.append(.text)
        return types
    }()

    private var hasAnyTranslation: Bool {
        project.subtitles.contains { cue in
            guard let t = cue.translatedText else { return false }
            return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var subtitleFileSection: some View {
        Section {
            // 訳文があるときだけ
            if hasAnyTranslation {
                Toggle("訳文を使う", isOn: $exportUseTranslation)
                    .disabled(exportBilingual)
                Toggle("2言語", isOn: $exportBilingual)
            }

            // 押したらファイルを作って、そのまま共有シートを開く
            Button {
                exportSRT()
            } label: {
                Label("字幕ファイルを書き出す", systemImage: "square.and.arrow.up")
            }
            .disabled(project.subtitles.isEmpty)

            Button {
                isImporterPresented = true
            } label: {
                Label("ファイルを読み込む", systemImage: "square.and.arrow.down")
            }
            .disabled(isTranscribing || isTranslating)
        }
        .vmSubtitleRows()
    }

    /// SRT を作って共有シートを開く
    private func exportSRT() {
        guard !project.subtitles.isEmpty else { return }
        let useTranslation = hasAnyTranslation && exportUseTranslation
        let bilingual = hasAnyTranslation && exportBilingual
        let text = SRTCodec.encode(project.subtitles,
                                   useTranslation: useTranslation,
                                   bilingual: bilingual)
        let baseName = project.clips.first.map { $0.name } ?? "subtitles"
        let suffix: String
        if bilingual {
            suffix = "_ja_en"
        } else if useTranslation {
            suffix = "_en"
        } else {
            suffix = ""
        }
        let fileName = sanitizedFileName(baseName) + suffix + ".srt"
        do {
            let url = try SRTCodec.writeTemporaryFile(text, fileName: fileName)
            if !presentShareSheet(for: url) {
                showAlert(title: String(localized: "共有シートを開けませんでした"),
                          message: String(localized: "もう一度お試しください。"))
            }
        } catch {
            showAlert(title: String(localized: "ファイルを作れませんでした"),
                      message: String(localized: "空き容量を確かめて、もう一度お試しください。\n\n詳細: ") + error.localizedDescription)
        }
    }

    /// いちばん上に出ている画面(このシート)から共有シートを出す。出せなければ false
    private func presentShareSheet(for url: URL) -> Bool {
        guard var top = ScreenPresentation.rootViewController else { return false }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad ではポップオーバーになるので、出す位置が要る
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
        return true
    }

    private func sanitizedFileName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var cleaned = ""
        for scalar in name.unicodeScalars {
            if forbidden.contains(scalar) {
                cleaned.append("_")
            } else {
                cleaned.append(Character(scalar))
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "subtitles" : cleaned
    }

    private func handleSubtitleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            showAlert(title: String(localized: "ファイルを開けませんでした"),
                      message: String(localized: "もう一度ファイルを選び直してください。\n\n詳細: ") + error.localizedDescription)
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let decoded = try SRTCodec.decode(data: data)
                let cues = SubtitleWordTiming.fillingMissing(decoded)
                if project.subtitles.isEmpty {
                    pendingImportedCues = cues
                    applyImportedCues(replace: true)
                } else {
                    pendingImportedCues = cues
                    isImportChoicePresented = true
                }
            } catch {
                showAlert(title: String(localized: "ファイルを読み込めませんでした"),
                          message: String(localized: "SRT か WebVTT のファイルを選んでください。\n\n詳細: ") + error.localizedDescription)
            }
        }
    }

    private func applyImportedCues(replace: Bool) {
        let cues = pendingImportedCues
        pendingImportedCues = []
        guard !cues.isEmpty else { return }
        recordCueUndo()
        if replace {
            project.subtitles = cues
        } else {
            project.subtitles.append(contentsOf: cues)
        }
        project.sortSubtitles()
        appliedShift = 0
        // 文ごと翻訳する(つなげると、英語などでも最後に日本語の「。」が付いていた)
        let message = replace
            ? String(localized: "\(cues.count) 件の字幕を読み込みました。")
            : String(localized: "\(cues.count) 件の字幕を追加しました。")
        showAlert(title: String(localized: "読み込み完了"), message: message)
    }

    // MARK: デザイン

    /// 見本タイル(流行りの見た目を 1 列で。押したらすぐプレビューに出る)
    private var lookTiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(CaptionLook.allCases) { look in
                    EditorVisualTile(title: look.title, isSelected: look.matches(project.subtitleStyle)) {
                        var style = project.subtitleStyle
                        look.apply(to: &style)
                        project.subtitleStyle = style
                    } preview: {
                        lookPreview(look)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func lookPreview(_ look: CaptionLook) -> some View {
        if look.template == .plain {
            CaptionLookPreview(color: Color(uiColor: look.color.uiColor),
                               sizeRatio: look.sizeRatio,
                               background: look.hasBackground,
                               position: .bottom)
        } else {
            CaptionTemplatePreview(template: look.template,
                                   highlight: look == .puffy
                                       ? EditorColorHex.color(PuffyCaption.toneHex(for: project.subtitleStyle))
                                       : highlightColorBinding.wrappedValue)
        }
    }

    private var highlightColorBinding: Binding<Color> {
        Binding<Color>(
            get: { Color(hex: project.subtitleStyle.highlightColorHex) ?? Color.yellow },
            set: { project.subtitleStyle.highlightColorHex = subtitleHexString(from: $0) }
        )
    }

    private var subtitleFontBinding: Binding<String> {
        Binding<String>(
            get: { project.subtitleStyle.fontName ?? "" },
            set: { project.subtitleStyle.fontName = $0.isEmpty ? nil : $0 }
        )
    }

    /// 単語ごとに描くテンプレートにしたとき、単語の時刻が無いキャプションへ文字数に応じた時刻を付ける
    private func fillMissingWordTimings(for template: CaptionTemplate) {
        guard template.needsWordTimes,
              project.subtitles.contains(where: { $0.words.isEmpty }) else { return }
        project.subtitles = SubtitleWordTiming.fillingMissing(project.subtitles)
    }

    /// 見た目の設定はここだけ: 見本タイル → 細かく調整(位置・文字色・サイズ・背景・フォント・強調色・表示)
    private var designSection: some View {
        Section {
            lookTiles

            CaptionSoundRow(sound: $project.subtitleStyle.sound,
                            wordByWord: project.subtitleStyle.template.drawsWordByWord)

            DisclosureGroup(isExpanded: $showsStyle) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("位置")
                    // 上・中央・下を選び直したら、1 件ずつ決めた置き場所も外す(全部の字幕が選んだ場所に出るように)。
                    // 外す分は、この画面の「元に戻す」で戻せるように取っておく
                    CaptionPositionPicker(selection: Binding(
                        get: { project.subtitleStyle.position },
                        set: { newValue in
                            if project.subtitles.contains(where: { $0.placement != nil }) { recordCueUndo() }
                            project.subtitleStyle.presetPosition = newValue
                            project.clearSubtitlePlacements()
                        }))
                    CaptionShiftSlider(style: $project.subtitleStyle)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("文字色")
                    CaptionColorPicker(selection: $project.subtitleStyle.color)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("サイズ")
                        Spacer()
                        Text("\(Int((project.subtitleStyle.sizeRatio * 1000).rounded()))")
                            .font(VM.Font.time)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                    // 編集画面のパネル(EditorPanels.swift)と同じ範囲
                    Slider(value: $project.subtitleStyle.sizeRatio, in: SubtitleStyle.sizeRange)
                }

                Toggle("背景", isOn: $project.subtitleStyle.hasBackground)

                if project.subtitleStyle.template == .glow {
                    PuffyToneRow(colorHex: $project.subtitleStyle.highlightColorHex)
                } else if project.subtitleStyle.template.usesHighlightColor {
                    ColorPicker(String(localized: "強調色"), selection: highlightColorBinding, supportsOpacity: false)
                }

                Picker("フォント", selection: subtitleFontBinding) {
                    ForEach(SubtitleFontCatalog.options(including: project.subtitleStyle.fontName)) { option in
                        SubtitleFontCatalog.label(for: option)
                            .tag(option.id)
                    }
                }
                // 一覧画面で、各フォントの名前をそのフォントで表示する(メニュー形式だとフォントが反映されない)
                .pickerStyle(.navigationLink)

                // Google Fonts から入れる(入れたフォントはそのまま選ばれる)
                Button {
                    showsFontBrowser = true
                } label: {
                    Label("フォントを追加", systemImage: "plus")
                }

                // 原文 / 訳文 / 両方は、訳文があるときだけ
                if hasAnyTranslation {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("表示")
                        CaptionDisplayModePicker(selection: $project.subtitleStyle.displayMode)
                    }
                }
            } label: {
                Label("細かく調整", systemImage: "slider.horizontal.3")
            }
        } header: {
            Text("デザイン").vmSubtitleHeading()
        }
        .vmSubtitleRows()
    }

    // MARK: 操作列(自動作成 / 翻訳 / ファイル)

    /// 一覧の上に出す操作列。押したツールの設定が、この行のすぐ下に開く
    private var captionToolSection: some View {
        Section {
            // 幅の狭い画面(iPhone Duo など)では絵の下に名前を置き、それでも入らなければ縦に並べる
            // (前は「自動…」「ファ…」と切れていた)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    toolChips(stacked: false)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    toolChips(stacked: true)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) { toolChips(stacked: false) }
            }
            .padding(.vertical, 2)
            .id(SubtitleEditorView.toolRowID)
        }
        .vmSubtitleRows()
    }

    @ViewBuilder
    private func toolChips(stacked: Bool) -> some View {
        toolChip(.autoCaption, title: String(localized: "自動字幕"), systemImage: "waveform", stacked: stacked)
        toolChip(.translate, title: String(localized: "翻訳"), systemImage: "globe", stacked: stacked)
        toolChip(.file, title: String(localized: "ファイル"), systemImage: "doc.text", stacked: stacked)
    }

    private func toolChip(_ tool: CaptionTool, title: String, systemImage: String, stacked: Bool) -> some View {
        let row = stacked ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
        let isSelected = expandedTool == tool
        let isBusy = (tool == .translate && isTranslating) || (tool == .autoCaption && isTranscribing)
        return Button {
            withAnimation {
                expandedTool = isSelected ? nil : tool
            }
        } label: {
            row {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(VM.Font.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, VM.Space.s)
            .padding(.vertical, VM.Space.s)
            .background(isSelected ? VM.Palette.accentSoft : VM.Palette.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
            .foregroundStyle(isSelected ? VM.Palette.accent : VM.Palette.textPrimary)
        }
        .buttonStyle(.plain)
    }

    // MARK: 字幕一覧

    private var cueListSection: some View {
        // 再生中は毎秒何度も描き直すので、要確認の判定はここで 1 回だけ
        let issues = CaptionIssueCheck.issues(in: project.subtitles)
        return Section {
            Button {
                // 空で入れて編集を開く(何も書かずに戻ったら消す)。入れる前のキャプションを取っておく
                recordCueUndo()
                let cue = project.addSubtitle(at: player.currentTime, text: "")
                editingCueID = cue.id
            } label: {
                Label("字幕を手入力", systemImage: "plus.bubble")
            }
            .vmSubtitleRows()

            if project.subtitles.isEmpty {
                // キャプションがあるときは操作列の「ファイル」から読み込む
                Button {
                    isImporterPresented = true
                } label: {
                    Label("ファイルを読み込む", systemImage: "square.and.arrow.down")
                }
                .disabled(isTranscribing)
                .vmSubtitleRows()
            }

            if !project.subtitles.isEmpty { missedSpeechRows }

            if !project.subtitles.isEmpty {
                VM2WordingButton(cues: project.subtitles) { before, after in
                    guard project.subtitles == before, before != after, !isTranscribing, !isTranslating else { return false }
                    recordCueUndo()
                    project.subtitles = after
                    return true
                }.disabled(isTranscribing || isTranslating)
                .vmSubtitleRows()
            }

            if showsShiftTool && !project.subtitles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Stepper("タイミングを一括ずらす",
                            onIncrement: { shiftAllCues(by: 0.1) },
                            onDecrement: { shiftAllCues(by: -0.1) })
                    HStack {
                        Text(appliedShiftText)
                            .font(VM.Font.time)
                            .foregroundStyle(VM.Palette.textSecondary)
                        Spacer()
                        Button("閉じる") {
                            showsShiftTool = false
                            appliedShift = 0
                            // 次に開いてずらす分は「元に戻す」の別の 1 手にする
                            cueUndoGroup = nil
                        }
                        .font(VM.Font.caption)
                        .buttonStyle(.borderless)
                    }
                }
                .vmSubtitleRows()
            }

            if project.subtitles.isEmpty {
                Text("字幕はまだありません。")
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .vmSubtitleRows()
            } else {
                let highlightedID = highlightedCueID
                if showsIssuesOnly {
                    // 要確認だけ(切り替えたときの行を出し続ける。直している途中で行が消えないように)
                    let flagged = project.subtitles.filter { issuesOnlyIDs.contains($0.id) }
                    if flagged.isEmpty {
                        Text("要確認の字幕はありません。")
                            .font(VM.Font.body)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .vmSubtitleRows()
                    }
                    let joinable = Self.visibleMergeSources(in: project.subtitles, visibleIDs: issuesOnlyIDs)
                    if flagged.contains(where: { $0.id != project.subtitles.last?.id && !joinable.contains($0.id) }) {
                        Text("次の字幕が隠れているときは、すべて表示してからつなげてください。")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .vmSubtitleRows()
                    }
                    ForEach(flagged) { cue in
                        cueRow(cue, isCurrent: cue.id == highlightedID, issue: issues[cue.id],
                               canJoin: joinable.contains(cue.id))
                    }
                } else {
                    ForEach(project.subtitles) { cue in
                        cueRow(cue, isCurrent: cue.id == highlightedID, issue: issues[cue.id],
                               canJoin: project.subtitles.last?.id != cue.id)
                    }
                    .onDelete { offsets in
                        recordCueUndo()
                        project.subtitles.remove(atOffsets: offsets)
                    }
                }
            }
        } header: {
            HStack {
                Text("字幕一覧 \(project.subtitles.count)")
                    .vmSubtitleHeading()
                    .id(Self.listHeaderID)
                let issueCount = issues.count
                if issueCount > 0 {
                    Label {
                        Text(verbatim: "\(issueCount)")
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                    }
                    .foregroundStyle(VM.Palette.warning)
                        .accessibilityLabel(String(localized: "要確認 \(issueCount) 件"))
                }
                Spacer()
                if !project.subtitles.isEmpty {
                    Menu {
                        Button {
                            inlineEditing.toggle()
                        } label: {
                            Label("一覧でそのまま直す", systemImage: inlineEditing ? "checkmark" : "text.cursor")
                        }
                        Button {
                            showsIssuesOnly.toggle()
                            issuesOnlyIDs = showsIssuesOnly ? Set(issues.keys) : []
                        } label: {
                            Label("要確認だけ表示", systemImage: showsIssuesOnly ? "checkmark" : "exclamationmark.circle")
                        }
                        Divider()
                        Button {
                            appliedShift = 0
                            showsShiftTool = true
                            cueUndoGroup = nil
                        } label: {
                            Label("タイミングを一括ずらす", systemImage: "arrow.left.and.right")
                        }
                        Button(role: .destructive) {
                            isDeleteAllPresented = true
                        } label: {
                            Label("すべて削除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(VM.Font.body)
                            .frame(width: 44, height: 32)
                            .contentShape(Rectangle())
                    }
                    .textCase(nil)
                    .accessibilityLabel("一覧のその他の操作")
                }
            }
        }
    }

    private var appliedShiftText: String {
        let rounded = (appliedShift * 10).rounded() / 10
        if abs(rounded) < 0.05 {
            return String(localized: "±0.1 秒ずつ全字幕を前後に動かします")
        }
        let sign = rounded > 0 ? "+" : ""
        let amount = String(format: "%.1f", rounded)
        return String(localized: "合計 ") + sign + amount + String(localized: " 秒ずらしました")
    }

    /// 全字幕を delta 秒ずらす。先頭の字幕が 0 秒より前にならないよう delta を丸める
    private func shiftAllCues(by delta: Double) {
        guard !project.subtitles.isEmpty else { return }
        var effective = delta
        if delta < 0 {
            let minStart = project.subtitles.map { $0.start }.min() ?? 0
            effective = max(delta, -minStart)
        }
        guard abs(effective) > 0.0001 else { return }
        // 続けて押した分は 1 手にまとめる(0.1 秒ごとに積むと「元に戻す」の 30 手がすぐ埋まる)
        recordCueUndo(group: .shift)
        var cues = project.subtitles
        for i in cues.indices {
            let oldStart = cues[i].start
            let oldEnd = cues[i].end
            let newStart = max(0, oldStart + effective)
            let newEnd = max(newStart + 0.2, oldEnd + effective)
            cues[i].start = newStart
            cues[i].end = newEnd
            cues[i].words = SubtitleWordTiming.rescaled(cues[i].words,
                                                        oldStart: oldStart, oldEnd: oldEnd,
                                                        newStart: newStart, newEnd: newEnd)
        }
        project.subtitles = cues
        project.sortSubtitles()
        appliedShift += effective
    }

    // 絞り込み中は、実際の隣の行も見えている組だけを許可する。
    nonisolated static func visibleMergeSources(in cues: [SubtitleCue], visibleIDs: Set<UUID>) -> Set<UUID> {
        var allowed = Set<UUID>()
        for (a, b) in zip(cues, cues.dropFirst()) where visibleIDs.contains(a.id) && visibleIDs.contains(b.id) {
            allowed.insert(a.id)
        }
        return allowed
    }

    /// この行と次の行を 1 件にする(時刻は前の開始〜後の終了。単語タイミングは両方をつなぐ)
    private func mergeWithNext(cueID: UUID) {
        if showsIssuesOnly && !Self.visibleMergeSources(in: project.subtitles, visibleIDs: issuesOnlyIDs).contains(cueID) {
            return
        }
        guard let i = project.subtitles.firstIndex(where: { $0.id == cueID }),
              i + 1 < project.subtitles.count else { return }
        recordCueUndo()
        let a = project.subtitles[i]
        let b = project.subtitles[i + 1]
        var merged = a
        merged.inheritMergedAppearance(from: b)
        merged.end = max(a.end, b.end)
        merged.text = SubtitleEditorView.joined(a.text, b.text)
        let translatedA = a.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let translatedB = b.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        merged.translatedText = (translatedA.isEmpty && translatedB.isEmpty) ? nil : SubtitleEditorView.joined(translatedA, translatedB)
        merged.bilingual = a.bilingual || b.bilingual
        merged.doubtfulWords = a.doubtfulWords + b.doubtfulWords
        merged.issueDismissed = a.issueDismissed && b.issueDismissed
        if a.words.isEmpty && b.words.isEmpty {
            merged.words = []
        } else if !a.words.isEmpty && !b.words.isEmpty {
            merged.words = a.words + b.words
        } else {
            merged.words = SubtitleWordTiming.distribute(cue: merged)
        }
        project.subtitles[i] = merged
        project.subtitles.remove(at: i + 1)
    }

    /// 一覧の「分ける」で選んだ所で 2 件に分ける(前半は同じ id、後半は直後に入れる)
    private func applySplit(cueID: UUID, offset: Int, time: Double?) {
        guard let i = project.subtitles.firstIndex(where: { $0.id == cueID }),
              let parts = CaptionSplit.split(project.subtitles[i], at: offset, time: time) else { return }
        recordCueUndo()
        project.subtitles[i] = parts.head
        project.subtitles.insert(parts.tail, at: i + 1)
        project.sortSubtitles()
        EditorHaptics.success()
    }

    /// キャプションを変える操作の前のキャプションを取っておく(ナビゲーションバーの「元に戻す」で戻す)。
    /// group: 続けて行う同じ操作(同じ字幕への入力・一括ずらし)は、最初の 1 回だけ取っておく。
    /// captions: 取っておくキャプション(省くと今のもの。あとから「書き込む直前」を作って渡すときに使う)
    private func recordCueUndo(group: CueUndoGroup? = nil, captions: [SubtitleCue]? = nil) {
        if let group, group == cueUndoGroup { return }
        finishInlineLineEdit()
        cueUndoGroup = group
        let state = captions ?? project.subtitles
        // いちばん新しい分と同じなら積まない(同じものを 2 回戻すことになるため)
        guard cueUndoStack.last != state else { return }
        cueUndoStack.append(state)
        if cueUndoStack.count > 30 { cueUndoStack.removeFirst(cueUndoStack.count - 30) }
    }

    /// 取っておいた分が今のキャプションと同じなら捨てる(何も変えずに 1 件の編集から戻ったときなど。
    /// 残すと「元に戻す」を押しても何も変わらない)
    private func dropUnchangedCueUndo() {
        while let last = cueUndoStack.last, last == project.subtitles {
            cueUndoStack.removeLast()
        }
    }

    private func undoCueChange() {
        inlineLineEdit = nil
        cueUndoGroup = nil
        // 今と同じものは飛ばして、変わる所まで戻す(1 回押したら必ず何かが戻るように)
        while let previous = cueUndoStack.popLast() {
            if previous == project.subtitles { continue }
            project.subtitles = previous
            // 一括ずらしの合計は、戻したあとは合わなくなるので 0 から数え直す
            appliedShift = 0
            EditorHaptics.tap()
            return
        }
    }

    private func deleteCue(_ id: UUID) {
        recordCueUndo()
        project.subtitles.removeAll { $0.id == id }
    }

    /// 要確認の赤い印を消す
    private func dismissIssue(_ id: UUID) {
        guard let index = project.subtitles.firstIndex(where: { $0.id == id }) else { return }
        recordCueUndo()
        project.subtitles[index].issueDismissed = true
    }

    /// 行の下の「削除」「問題なし」「分ける」「次とつなげる」(前は「時刻や分割を直す」の画面と、横へのスワイプに隠れていて見つけにくかった。
    /// 削除と問題なしもスワイプだけだったので並べる。間違えたらナビゲーションバーの「元に戻す」)
    private func cueActions(_ cue: SubtitleCue, issue: CaptionIssue?, canJoin: Bool) -> some View {
        return HStack(spacing: VM.Space.m) {
            Button(role: .destructive) {
                EditorHaptics.tap()
                deleteCue(cue.id)
            } label: {
                Label("削除", systemImage: "trash")
            }
            .tint(VM.Palette.danger)
            Spacer(minLength: 0)
            if issue != nil {
                Button {
                    EditorHaptics.tap()
                    dismissIssue(cue.id)
                } label: {
                    Label("問題なし", systemImage: "checkmark.circle")
                }
                .tint(VM.Palette.success)
            }
            Button {
                splitRequest = CaptionSplitRequest(id: cue.id)
            } label: {
                Label("分ける", systemImage: "scissors")
            }
            .tint(VM.Palette.textPrimary)
            .disabled(cue.duration < CaptionSplit.minimumLength * 2 || cue.text.count < 2)
            if canJoin {
                Button {
                    EditorHaptics.tap()
                    mergeWithNext(cueID: cue.id)
                } label: {
                    Label("次とつなげる", systemImage: "arrow.down.to.line")
                }
                .tint(VM.Palette.textPrimary)
            }
        }
        .font(VM.Font.caption.weight(.semibold))
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    /// 2 つの文をつなぐ(英数字の境目だけ空白を入れる)
    private static func joined(_ lhs: String, _ rhs: String) -> String {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        let needsSpace = (a.last?.isASCII ?? false) || (b.first?.isASCII ?? false)
        return needsSpace ? a + " " + b : a + b
    }

    /// 1 件の編集画面を開く。その画面(文・訳文・時刻・分ける・削除)は自分では取っておけないので、開く前のキャプションを
    /// ここで取っておく(何も変えずに戻ったら editingCueID の onChange で捨てる)
    private func openCueEditor(_ id: UUID) {
        recordCueUndo()
        editingCueID = id
    }

    private func finishInlineLineEdit() {
        guard let edit = inlineLineEdit else { return }
        inlineLineEdit = nil
        guard remembersLineBreaks, let cue = project.subtitles.first(where: { $0.id == edit.id }),
              edit.matches(cue) else { return }
        VM2LineMemory.observe(edit.id, edit.before, edit.after)
    }

    /// その場で直す行の本文。打ち始めに 1 回だけ、直す前のキャプションを取っておく(1 文字ごとには積まない)
    private func inlineTextBinding(_ binding: Binding<SubtitleCue>, cueID: UUID) -> Binding<String> {
        Binding<String>(
            get: { binding.wrappedValue.text },
            set: { newValue in
                let cue = binding.wrappedValue
                guard cue.id == cueID, newValue != cue.text else { return }
                recordCueUndo(group: .typing(cueID))
                if remembersLineBreaks {
                    inlineLineEdit = VM2LineMemory.InlineEdit(previous: inlineLineEdit, cue: cue, after: newValue)
                }
                binding.wrappedValue = SubtitleWordTiming.retexted(cue, newText: newValue)
            }
        )
    }

    /// その場で直す行の訳文。本文と同じく、打ち始めに 1 回だけ取っておく
    private func inlineTranslationBinding(_ binding: Binding<SubtitleCue>, cueID: UUID) -> Binding<String> {
        Binding<String>(
            get: { binding.wrappedValue.translatedText ?? "" },
            set: { newValue in
                if newValue != (binding.wrappedValue.translatedText ?? "") {
                    recordCueUndo(group: .typing(cueID))
                }
                if newValue != (binding.wrappedValue.translatedText ?? "") {
                    binding.wrappedValue.cutTimed = false
                }
                binding.wrappedValue.translatedText = newValue
            }
        )
    }

    private func cueSurface(current: Bool, review: Bool) -> some View {
        let mark = current ? VM.Palette.accent : VM.Palette.warning
        return (current ? VM.Palette.surfaceRaised : VM.Palette.surface)
            .overlay(alignment: .leading) {
                if current || review { mark.frame(width: VM.Space.xs) }
            }
    }

    /// issue: 要確認の理由(警告色と「!」。CaptionIssues.swift)
    @ViewBuilder
    private func cueRow(_ cue: SubtitleCue, isCurrent: Bool, issue: CaptionIssue?, canJoin: Bool) -> some View {
        if inlineEditing, let binding = project.subtitleBinding(id: cue.id) {
            inlineCueRow(cue, binding: binding, isCurrent: isCurrent, issue: issue, canJoin: canJoin)
        } else {
            tapCueRow(cue, isCurrent: isCurrent, issue: issue, canJoin: canJoin)
        }
    }

    /// その場で直す行: 時刻(タップで再生位置へ)・注意書き・文の入力欄。要確認なら「問題なし」も
    private func inlineCueRow(_ cue: SubtitleCue, binding: Binding<SubtitleCue>, isCurrent: Bool, issue: CaptionIssue?, canJoin: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    player.seek(to: cue.start)
                } label: {
                    Label {
                        Text("\(subtitleTimeString(cue.start)) – \(subtitleTimeString(cue.end))")
                            .font(VM.Font.time)
                    } icon: {
                        Image(systemName: isCurrent ? "play.fill" : "play")
                            .font(VM.Font.caption)
                    }
                    .foregroundStyle(isCurrent ? VM.Palette.accent : VM.Palette.textSecondary)
                }
                .buttonStyle(.borderless)
                if let issue {
                    Text(issue.message)
                        .font(VM.Font.caption.weight(.semibold))
                        .foregroundStyle(VM.Palette.warning)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                if issue != nil {
                    Button {
                        dismissIssue(cue.id)
                    } label: {
                        Label("問題なし", systemImage: "checkmark.circle")
                            .labelStyle(.iconOnly)
                            .font(VM.Font.heading)
                            .foregroundStyle(VM.Palette.success)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("問題なし")
                }
                Button {
                    openCueEditor(cue.id)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(VM.Font.heading)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("時刻や分割を直す")
            }
            // 文を直したら単語ごとの時刻(カラオケ・ポップ・マーカー・タイプ)も合わせ直す(古いままだと直す前の言葉が出ていた)
            TextField("テキストを入力", text: inlineTextBinding(binding, cueID: cue.id), axis: .vertical)
                .lineLimit(1...4)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .textFieldStyle(.plain)
                .focused($focusedInlineField, equals: InlineCueField(cueID: cue.id, isTranslation: false))
                .vmSubtitleInput(active: focusedInlineField == InlineCueField(cueID: cue.id, isTranslation: false))
            if cue.translatedText != nil {
                TextField("訳文", text: inlineTranslationBinding(binding, cueID: cue.id), axis: .vertical)
                    .lineLimit(1...3)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .textFieldStyle(.plain)
                    .focused($focusedInlineField, equals: InlineCueField(cueID: cue.id, isTranslation: true))
                    .vmSubtitleInput(active: focusedInlineField == InlineCueField(cueID: cue.id, isTranslation: true))
            }
            cueActions(cue, issue: issue, canJoin: canJoin)
        }
        .padding(.vertical, 2)
        .listRowBackground(cueSurface(current: isCurrent, review: issue != nil))
        .listRowSeparatorTint(VM.Palette.hairline)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteCue(cue.id)
            } label: {
                Label("削除", systemImage: "trash")
            }
            if canJoin {
                Button {
                    mergeWithNext(cueID: cue.id)
                } label: {
                    Label("次とつなげる", systemImage: "arrow.triangle.merge")
                }
                .tint(VM.Palette.surfaceRaised)
            }
        }
    }

    /// いつもの行: タップで再生位置へ、鉛筆で 1 件の編集画面
    private func tapCueRow(_ cue: SubtitleCue, isCurrent: Bool, issue: CaptionIssue?, canJoin: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
            if issue != nil {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.warning)
                    .accessibilityLabel("要確認")
            }
            Button {
                player.seek(to: cue.start)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(subtitleTimeString(cue.start)) – \(subtitleTimeString(cue.end))")
                        .font(VM.Font.time)
                        .foregroundStyle(isCurrent ? VM.Palette.accent : VM.Palette.textSecondary)
                    if let issue {
                        Text(issue.message)
                            .font(VM.Font.caption.weight(.semibold))
                            .foregroundStyle(VM.Palette.warning)
                    }
                    Text(cue.text.isEmpty ? String(localized: "テキストなし") : cue.text)
                        .font(VM.Font.body)
                        .foregroundStyle(cue.text.isEmpty ? VM.Palette.textSecondary : VM.Palette.textPrimary)
                        .lineLimit(3)
                    if let translated = cue.translatedText, !translated.isEmpty {
                        Text(translated)
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Button {
                openCueEditor(cue.id)
            } label: {
                Image(systemName: "pencil.circle")
                    .font(VM.Font.heading)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("この字幕を編集")
        }
        cueActions(cue, issue: issue, canJoin: canJoin)
        }
        .padding(.vertical, 2)
        .listRowBackground(cueSurface(current: isCurrent, review: issue != nil))
        .listRowSeparatorTint(VM.Palette.hairline)
        // 確認して問題なければ、左にスワイプして印を消す
        .swipeActions(edge: .leading) {
            if issue != nil {
                Button {
                    dismissIssue(cue.id)
                } label: {
                    Label("問題なし", systemImage: "checkmark")
                }
                .tint(VM.Palette.success)
            }
        }
        // 独自のスワイプを付けると onDelete の削除が出なくなることがあるので、削除も並べておく
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteCue(cue.id)
            } label: {
                Label("削除", systemImage: "trash")
            }
            if canJoin {
                Button {
                    mergeWithNext(cueID: cue.id)
                } label: {
                    Label("次とつなげる", systemImage: "arrow.triangle.merge")
                }
                .tint(VM.Palette.surfaceRaised)
            }
        }
    }

    private func showAlert(title: String, message: String, action: AlertAction? = nil) {
        alertTitle = title
        alertAction = action
        alertMessage = message
    }
}

// MARK: - 再生時刻を読む小さな View(字幕の画面全体を再生のたびに作り直さないため)

/// 「0:05 / 1:20」の表示
private struct SubtitlePlayheadTimeText: View {
    let player: PlayerController

    var body: some View {
        Text("\(subtitleTimeString(player.currentTime)) / \(subtitleTimeString(player.duration))")
            .font(VM.Font.time)
            .foregroundStyle(VM.Palette.textSecondary)
    }
}

/// 再生位置にある字幕を見張り、変わったときだけ知らせる(見た目は無い)
private struct SubtitleCurrentCueTracker: View {
    let project: EditorProject
    let player: PlayerController
    @Binding var cueID: UUID?

    var body: some View {
        let t: Double = player.currentTime
        let current: UUID? = project.subtitles.first(where: { t >= $0.start && t < $0.end })?.id
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: current, initial: true) { _, new in
                if cueID != new { cueID = new }
            }
    }
}

// MARK: - 字幕1件の編集画面

struct SubtitleCueEditView: View {
    let project: EditorProject
    let player: PlayerController
    let cueID: UUID

    @Environment(\.dismiss) private var dismiss

    /// テキストの文字カーソル(「ここで分割」の位置)
    @State private var textSelection: TextSelection?
    /// 直前の文字カーソル(ボタンを押すとフォーカスが外れて選択が消えることがあるため取っておく)
    @State private var lastSelection: TextSelection?
    /// 「分ける」(言葉をタップして分ける所を選ぶ。CaptionSplitSheet)
    @State private var showsSplit = false

    private let minimumLength: Double = 0.2

    var body: some View {
        Group {
            if let binding = project.subtitleBinding(id: cueID) {
                editor(binding)
            } else {
                Text("この字幕は削除されました。")
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
        .navigationTitle("字幕を編集")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func editor(_ cue: Binding<SubtitleCue>) -> some View {
        Form {
            Section {
                TextField("テキストを入力", text: cue.text, selection: $textSelection, axis: .vertical)
                    .lineLimit(1...6)
                    .font(VM.Font.body)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .onChange(of: textSelection) { _, selection in
                        if let selection { lastSelection = selection }
                    }
                // 分ける: 言葉をタップして分ける所を選ぶ(前は文字カーソルの位置で切っていて、分かりにくかった)
                Button {
                    showsSplit = true
                } label: {
                    Label("2 つに分ける", systemImage: "scissors")
                }
                .disabled(cue.wrappedValue.duration < minimumLength * 2 || cue.wrappedValue.text.count < 2)
            } header: {
                Text("テキスト").vmSubtitleHeading()
            }
            .vmSubtitleRows()

            Section {
                TextField("訳文", text: Binding(
                    get: { cue.wrappedValue.translatedText ?? "" },
                    set: { newValue in
                        var c = cue.wrappedValue
                        if newValue != (c.translatedText ?? "") { c.cutTimed = false }
                        c.translatedText = newValue.isEmpty ? nil : newValue
                        cue.wrappedValue = c
                    }
                ), axis: .vertical)
                .lineLimit(1...6)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
            } header: {
                Text("翻訳").vmSubtitleHeading()
            }
            .vmSubtitleRows()

            // タイミング: 帯のつまみをドラッグで直す(前は +/- と「再生位置にする」で、分かりづらく操作しづらかった)
            Section {
                let neighbours = neighbourBounds(of: cue.wrappedValue)
                CaptionTimingBar(cue: cue.wrappedValue,
                                 previousEnd: neighbours.previousEnd,
                                 nextStart: neighbours.nextStart,
                                 totalDuration: player.duration,
                                 playheadTime: player.currentTime,
                                 onChange: { start, end in setRange(cue, start: start, end: end) },
                                 onPlay: {
                                     player.seek(to: cue.wrappedValue.start)
                                     player.play()
                                 },
                                 onScrub: { time, done in
                                     // つまみを動かしている間、その位置の映像と音を出す(動かす → 再生で確かめる、の往復を無くす)
                                     if done {
                                         player.endScrub(at: time)
                                     } else {
                                         if player.isPlaying { player.pause() }
                                         player.scrub(to: time)
                                     }
                                 })
            } header: {
                Text("タイミング").vmSubtitleHeading()
            }
            .vmSubtitleRows()

            Section {
                Button(role: .destructive) {
                    project.removeSubtitle(id: cueID)
                    dismiss()
                } label: {
                    Label("この字幕を削除", systemImage: "trash")
                }
                .tint(VM.Palette.danger)
            }
            .vmSubtitleRows()
        }
        .scrollContentBackground(.hidden)
        .vmScreenBackground()
        .sheet(isPresented: $showsSplit) {
            CaptionSplitSheet(cue: cue.wrappedValue, playheadTime: player.currentTime) { offset, time in
                guard let i = project.subtitles.firstIndex(where: { $0.id == cueID }),
                      let parts = CaptionSplit.split(project.subtitles[i], at: offset, time: time) else { return }
                project.subtitles[i] = parts.head
                project.subtitles.insert(parts.tail, at: i + 1)
                project.sortSubtitles()
                EditorHaptics.success()
            }
        }
        .onChange(of: cue.wrappedValue.text) { _, _ in
            // 文字を変えたら単語タイミングを付け直す(単語を使うテンプレートのとき、または元々付いていたとき)
            var c = cue.wrappedValue
            guard !c.words.isEmpty || c.resolvedStyle(project.subtitleStyle).template != .plain else { return }
            c.words = SubtitleWordTiming.distribute(cue: c)
            cue.wrappedValue = c
        }
    }

    // MARK: 分割

    /// 文字カーソルの位置(無ければ再生位置、それも範囲外なら真ん中)で 2 件に分ける。
    /// 前半は同じ id のまま(この画面で続けて直せる)、後半は新しいキャプションとして直後に入れる。
    /// 時刻は、再生位置で切ったときはその時刻、文字カーソルのときは文字数の割合
    private func splitCue(_ cue: Binding<SubtitleCue>) {
        let c = cue.wrappedValue
        let chars = Array(c.text)
        guard c.duration >= minimumLength * 2, chars.count >= 2 else { return }

        let splitIndex: Int
        var splitTime: Double?
        if let cursor = cursorOffset(in: c.text), cursor > 0, cursor < chars.count {
            splitIndex = cursor
        } else {
            let t = player.currentTime
            let fraction: Double
            if t > c.start + minimumLength, t < c.end - minimumLength {
                fraction = (t - c.start) / c.duration
                splitTime = t
            } else {
                fraction = 0.5
            }
            splitIndex = nearestBreak(in: chars, around: Int((fraction * Double(chars.count)).rounded()))
        }

        let first = String(chars[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let second = String(chars[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return }

        let weight = Double(first.count) / Double(first.count + second.count)
        var boundary = splitTime ?? (c.start + c.duration * weight)
        boundary = min(max(boundary, c.start + minimumLength), c.end - minimumLength)

        var head = c
        head.text = first
        head.end = boundary
        var tail = SubtitleCue(start: boundary, end: c.end, text: second)
        tail.bilingual = c.bilingual
        tail.copyAppearance(from: c)
        // 訳文も本文の文字数の比で 2 つに分ける(CaptionSplit.split と同じ。前は前半に全文が残り、後半は訳文が無くなっていた)
        if let translation = CaptionSplit.splitTranslation(c.translatedText, firstCount: first.count, secondCount: second.count) {
            head.translatedText = translation.head
            tail.translatedText = translation.tail
        }
        if !c.words.isEmpty {
            head.words = SubtitleWordTiming.distribute(text: first, start: head.start, end: head.end)
            tail.words = SubtitleWordTiming.distribute(text: second, start: tail.start, end: tail.end)
        }

        guard let i = project.subtitles.firstIndex(where: { $0.id == cueID }) else { return }
        project.subtitles[i] = head
        project.subtitles.insert(tail, at: i + 1)
        project.sortSubtitles()
        lastSelection = nil
    }

    /// 文字カーソルの位置(先頭からの文字数)。選択範囲があればその先頭。文の先頭・末尾や、文が変わって合わなくなっていれば nil
    private func cursorOffset(in text: String) -> Int? {
        guard let selection = lastSelection, case .selection(let range) = selection.indices else { return nil }
        let index = range.lowerBound
        guard index > text.startIndex, index < text.endIndex else { return nil }
        return text.distance(from: text.startIndex, to: index)
    }

    /// k の近く(±4 文字)に空白や句読点の直後があればそこで切る。無ければ k
    private func nearestBreak(in chars: [Character], around k: Int) -> Int {
        let count = chars.count
        let center = min(max(k, 1), count - 1)
        var best = center
        var bestDistance = Int.max
        for j in max(1, center - 4)...min(count - 1, center + 4) {
            let before = chars[j - 1]
            if before.isWhitespace || before.isPunctuation, abs(j - center) < bestDistance {
                best = j
                bestDistance = abs(j - center)
            }
        }
        return best
    }

    /// 前後のキャプションの終わり・始まり(重ならないようにするため)
    private func neighbourBounds(of c: SubtitleCue) -> (previousEnd: Double?, nextStart: Double?) {
        let others = project.subtitles.filter { $0.id != c.id }
        let previousEnd = others.filter { $0.start < c.start }.map { $0.end }.max()
        let nextStart = others.filter { $0.start >= c.start }.map { $0.start }.min()
        return (previousEnd, nextStart)
    }

    /// 始まりと終わりをまとめて変える(単語の時刻も合わせる)
    private func setRange(_ cue: Binding<SubtitleCue>, start: Double, end: Double) {
        var c = cue.wrappedValue
        let oldStart = c.start
        let oldEnd = c.end
        c.start = max(0, start)
        c.end = max(c.start + minimumLength, end)
        c.words = SubtitleWordTiming.rescaled(c.words, oldStart: oldStart, oldEnd: oldEnd,
                                              newStart: c.start, newEnd: c.end)
        cue.wrappedValue = c
        project.sortSubtitles()
    }

    private func setStart(_ cue: Binding<SubtitleCue>, _ value: Double) {
        var c = cue.wrappedValue
        let oldStart = c.start
        let oldEnd = c.end
        c.start = max(0, value)
        if c.end < c.start + minimumLength {
            c.end = c.start + minimumLength
        }
        c.words = SubtitleWordTiming.rescaled(c.words, oldStart: oldStart, oldEnd: oldEnd,
                                              newStart: c.start, newEnd: c.end)
        cue.wrappedValue = c
        project.sortSubtitles()
    }

    private func setEnd(_ cue: Binding<SubtitleCue>, _ value: Double) {
        var c = cue.wrappedValue
        let oldStart = c.start
        let oldEnd = c.end
        c.end = max(value, c.start + minimumLength)
        c.words = SubtitleWordTiming.rescaled(c.words, oldStart: oldStart, oldEnd: oldEnd,
                                              newStart: c.start, newEnd: c.end)
        cue.wrappedValue = c
        project.sortSubtitles()
    }
}

// MARK: - 単語タイミング

/// 字幕の単語タイミング(カラオケ風・単語ごとのテンプレート用)。
/// 音声認識から単語の時刻が取れないため、文字数に比例して cue の区間を分配する。
enum SubtitleWordTiming {
    /// cue の区間を、単語の文字数に比例して分配したタイミングを返す
    static func distribute(cue: SubtitleCue) -> [SubtitleWord] {
        distribute(text: cue.text, start: cue.start, end: cue.end)
    }

    static func distribute(text: String, start: Double, end: Double) -> [SubtitleWord] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, end > start else { return [] }
        let tokens = tokenize(trimmed)
        guard !tokens.isEmpty else { return [] }
        let weights = tokens.map { Double(max(1, $0.count)) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        let span = end - start
        var result: [SubtitleWord] = []
        result.reserveCapacity(tokens.count)
        var cursor = start
        for (i, token) in tokens.enumerated() {
            let wordEnd = (i == tokens.count - 1) ? end : min(end, cursor + span * weights[i] / total)
            result.append(SubtitleWord(text: token, start: cursor, end: wordEnd))
            cursor = wordEnd
        }
        return result
    }

    /// words が空の cue にだけタイミングを付ける
    static func fillingMissing(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        cues.map { cue in
            guard cue.words.isEmpty else { return cue }
            var c = cue
            c.words = distribute(cue: c)
            return c
        }
    }

    /// cue の開始・終了を変えたとき、単語の時刻を古い区間から新しい区間へ線形に写す
    static func rescaled(_ words: [SubtitleWord],
                         oldStart: Double, oldEnd: Double,
                         newStart: Double, newEnd: Double) -> [SubtitleWord] {
        guard !words.isEmpty else { return words }
        let oldSpan = oldEnd - oldStart
        let newSpan = newEnd - newStart
        guard oldSpan > 0.0001, newSpan > 0 else { return words }
        let scale = newSpan / oldSpan
        return words.map { word in
            SubtitleWord(text: word.text,
                         start: newStart + (word.start - oldStart) * scale,
                         end: newStart + (word.end - oldStart) * scale)
        }
    }

    /// 本文を直したときの字幕。単語ごとの時刻があれば新しい本文に合わせ直す(単語の数が同じなら時刻はそのまま、
    /// 違えば元の単語の区間に配り直す。SubtitlePolisher.rescaleWords)。単語の時刻が無ければ本文だけ変える
    static func retexted(_ cue: SubtitleCue, newText: String) -> SubtitleCue {
        var c = cue
        guard c.text != newText else { return c }
        c.text = newText
        guard !c.words.isEmpty else { return c }
        let language: TranscriptionLanguage = SubtitleRenderer.containsJapanese(newText) ? .japanese : .english
        c.words = SubtitlePolisher.rescaleWords(c.words, newText: newText, start: c.start, end: c.end, language: language)
        return c
    }

    /// NLTokenizer で単語に分ける。単語の後ろの句読点・記号は前の単語に付ける(日本語・英語とも)
    private static func tokenize(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            ranges.append(range)
            return true
        }

        var tokens: [String] = []
        for (i, range) in ranges.enumerated() {
            var token = ""
            if i == 0, range.lowerBound > text.startIndex {
                // 先頭の記号(「 など)は最初の単語に付ける
                let lead = text[text.startIndex..<range.lowerBound].filter { !$0.isWhitespace && !$0.isNewline }
                token += String(lead)
            }
            token += String(text[range])
            let gapEnd = (i + 1 < ranges.count) ? ranges[i + 1].lowerBound : text.endIndex
            if range.upperBound < gapEnd {
                let trail = text[range.upperBound..<gapEnd].filter { !$0.isWhitespace && !$0.isNewline }
                token += String(trail)
            }
            let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                tokens.append(cleaned)
            }
        }

        if tokens.isEmpty {
            // 分割できないときは空白区切り、それも無ければ全体を 1 語にする
            let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            return parts.isEmpty ? [text] : parts
        }
        return tokens
    }
}

// MARK: - フォントの選択肢

/// 字幕・サムネで共通のフォント選択肢。id が空文字ならシステムフォント
enum SubtitleFontCatalog {
    struct Option: Identifiable, Hashable {
        let id: String
        let label: String
    }

    static let builtIn: [Option] = [
        Option(id: "", label: String(localized: "ヒラギノ角ゴ W3")),
        Option(id: "HiraginoSans-W6", label: String(localized: "ヒラギノ角ゴ W6")),
        Option(id: "HiraMinProN-W3", label: String(localized: "ヒラギノ明朝 W3")),
        Option(id: "HiraMinProN-W6", label: String(localized: "ヒラギノ明朝 W6")),
        Option(id: "HiraMaruProN-W4", label: String(localized: "ヒラギノ丸ゴ W4")),
        Option(id: "Noteworthy-Bold", label: "Noteworthy"),
        Option(id: "BradleyHandITCTT-Bold", label: "Bradley Hand"),
        Option(id: "Chalkduster", label: "Chalkduster"),
        Option(id: "MarkerFelt-Wide", label: "Marker Felt"),
        Option(id: "AvenirNext-Bold", label: "Avenir Next Bold"),
        Option(id: "Futura-Bold", label: "Futura Bold")
    ]

    /// 組み込み + 「ファイル」から読み込んだフォント(MediaTools)+ 現在選ばれている名前(一覧に無ければ追加)
    static func options(including current: String?) -> [Option] {
        BundledFonts.registerAll()
        var result = builtIn + BundledFonts.all.map { Option(id: $0.name, label: $0.label) }
        var known = Set(result.map { $0.id })
        for name in MediaTools.storedFontNames() where !known.contains(name) {
            result.append(Option(id: name, label: GoogleFontsService.displayName(forPostScript: name) ?? name))
            known.insert(name)
        }
        if let current, !current.isEmpty, !known.contains(current) {
            result.append(Option(id: current, label: current))
        }
        return result
    }

    /// Picker 用のラベル(そのフォントで表示)
    static func label(for option: Option) -> some View {
        Group {
            if option.id.isEmpty {
                // 標準は字幕と同じヒラギノ角ゴ W3
                Text(option.label)
                    .font(.custom("HiraginoSans-W3", size: 17))
            } else {
                Text(option.label)
                    .font(.custom(option.id, size: 17))
            }
        }
    }
}

enum UX1CaptionFlow {
    static func resultTitle(count: Int, partial: Bool) -> String {
        guard partial else { return String(localized: "字幕ができました") }
        return count > 0 ? String(localized: "字幕を途中まで作りました") : String(localized: "文字起こしが途中で止まりました")
    }

    static func fraction(_ progress: Double, preparing: Bool, finishing: Bool) -> Double? {
        preparing || finishing ? nil : progress
    }

    static func previewHeight(length: CGFloat, portrait: Bool, editing: Bool) -> CGFloat {
        if editing { return min(110, (length * 0.32).rounded()) }
        return portrait ? max(220, (length * 0.4).rounded()) : 220
    }
}

/// 自動字幕を作る範囲
enum CaptionScope: Hashable {
    /// プロジェクト全体
    case all
    /// 選んだクリップだけ
    case clip
}

// 操作画面だけを装飾し、動画の字幕やデザイン見本には適用しない。
extension View {
    /// 字幕の画面の行(MissedSpeechRows でも使う)
    func vmSubtitleRows() -> some View {
        listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)
    }

    func vmSubtitleHeading() -> some View {
        font(VM.Font.heading)
            .foregroundStyle(VM.Palette.textPrimary)
    }

    func vmSubtitleInput(active: Bool) -> some View {
        let frame = RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous)
        return padding(.horizontal, VM.Space.s)
            .padding(.vertical, VM.Space.xs)
            .background(VM.Palette.background, in: frame)
            .overlay(frame.strokeBorder(active ? VM.Palette.accent : VM.Palette.hairline).allowsHitTesting(false))
    }
}
